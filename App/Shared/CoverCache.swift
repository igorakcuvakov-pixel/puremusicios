import Foundation
import Observation
import UIKit
import Core
import Player
import Presentation

/// Откуда взять обложку: файл из Covers/ или картинка по сети (обложка потока, миниатюра в поиске).
enum Artwork: Hashable, Sendable {
    case library(sha256: String)
    case remote(URL)
    /// Своя обложка плейлиста; ревизия файла меняется со сменой картинки.
    case playlist(id: String, revision: Int)
}

extension Artwork {
    /// Обложка того, что играет: файл библиотеки, картинка потока или ничего.
    init?(_ artwork: NowPlayingArtwork) {
        switch artwork {
        case .library(let sha256): self = .library(sha256: sha256)
        case .remote(let url): self = .remote(url)
        case .none: return nil
        }
    }
}

/// Обложки для экранов. Чтение файла, загрузка и декодирование — вне главного потока (декод — по одному на очереди
/// `CoverDecoding`, не на пуле Swift Concurrency: в Симуляторе одновременные декоды HEIC вешали весь пул), сразу в нужный размер
/// (миниатюра 200 px, сетка 600 px, полная 1200 px); готовые картинки лежат в `ImageMemory` по ключу
/// «источник + размер», объём — по байтам (80 МБ).
///
/// Вид читает картинку синхронно (`image`), а не хранит её в своём @State. В iOS 26.0 виды внутри
/// `tabViewBottomAccessory` пересоздаются при обновлениях TabView и теряют @State, а результат их `.task`
/// до экрана не доходит. Поэтому источник правды — этот кэш, а обложку текущего трека AppModel грузит сам
/// и закрепляет (`pin`): её не вытесняют ни лимит, ни нехватка памяти, ни уход в фон.
/// Вытесненную картинку вид перезапрашивает: `evictions` входит в его `.task(id:)`.
@MainActor
final class CoverCache {
    enum Variant: String, Sendable, CaseIterable {
        case thumbnail = "200"
        /// Сетка «Альбомы», карусели исполнителя: файл 1200 px, уменьшенный при декоде, — чётко на 3x и вчетверо
        /// легче полной.
        case medium = "600"
        case full = "1200"

        var maxPixels: Int {
            switch self {
            case .thumbnail: 200
            case .medium: 600
            case .full: 1_200
            }
        }
    }

    static let memoryLimit = 80 * 1_024 * 1_024
    private let memory = ImageMemory<UIImage>(totalCostLimit: CoverCache.memoryLimit)
    /// Цвет обложки («Сцена обложки», редизайн A): по ключу миниатюры, один раз на обложку (цвет — 24 байта,
    /// не вытесняется).
    private let tints = CoverTints()
    private var tintsLoading: Set<String> = []
    private let paths: StoragePaths
    /// Обложки потоков и миниатюры поиска: без cookie; кэш в памяти + на диске в `Caches/RemoteCovers` (120 МБ),
    /// чтобы обложки «Истории поиска», «Плейлиста дня» и артистов не качались заново после перезапуска.
    private let session: URLSession

    init(paths: StoragePaths) {
        self.paths = paths
        let config = URLSessionConfiguration.default
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.urlCache = URLCache(
            memoryCapacity: 16 * 1_024 * 1_024,
            diskCapacity: 120 * 1_024 * 1_024,
            directory: paths.caches.appending(path: "RemoteCovers", directoryHint: .isDirectory)
        )
        config.timeoutIntervalForRequest = 20
        session = URLSession(configuration: config)
    }

    /// Готовая картинка или nil, если её ещё нет в кэше. Ничего не грузит.
    func image(_ artwork: Artwork, variant: Variant) -> UIImage? {
        memory.image(Self.key(artwork, variant))
    }

    /// Сколько раз эту картинку вытесняли — для `.task(id:)` вида.
    func evictions(_ artwork: Artwork, variant: Variant) -> Int {
        memory.evictions(Self.key(artwork, variant))
    }

    /// Загрузить и положить в кэш, если её там нет. Нет файла, сеть или битая картинка — nil (вид покажет ноту).
    @discardableResult
    func load(_ artwork: Artwork, variant: Variant) async -> UIImage? {
        let maxPixels = variant.maxPixels
        switch artwork {
        case .library(let sha256):
            // Миниатюра — свой файл 200 px; сетка и полная — из файла 1200 px.
            let url = variant == .thumbnail ? paths.coverThumbURL(sha256: sha256) : paths.coverURL(sha256: sha256)
            return await memory.load(Self.key(artwork, variant)) {
                guard !Task.isCancelled else { return nil }
                return await CoverDecoding.run {
                    guard !Task.isCancelled else { return nil }
                    return Self.decode(url: url, maxPixels: maxPixels)
                }
            }
        case .playlist(let id, _):
            let url = paths.playlistCoverURL(id: id)
            return await memory.load(Self.key(artwork, variant)) {
                guard !Task.isCancelled else { return nil }
                return await CoverDecoding.run {
                    guard !Task.isCancelled else { return nil }
                    return Self.decode(url: url, maxPixels: maxPixels)
                }
            }
        case .remote(let url):
            let session = self.session
            return await memory.load(Self.key(artwork, variant)) {
                guard !Task.isCancelled else { return nil }
                return await Self.fetch(url, session: session, maxPixels: maxPixels)
            }
        }
    }

    /// Доминирующий цвет обложки или nil, если его ещё не считали. Ничего не грузит; вид перерисуется, когда цвет ляжет.
    func tint(_ artwork: Artwork) -> CoverPalette.RGB? {
        tints.values[Self.key(artwork, .thumbnail)]
    }

    /// Посчитать цвет обложки, если его нет: миниатюра (из кэша или загрузкой) → `CoverPalette.dominant` вне главного
    /// потока. Нет картинки — цвета нет (сцена возьмёт цвет макета).
    func loadTint(_ artwork: Artwork) async {
        let key = Self.key(artwork, .thumbnail)
        guard tints.values[key] == nil, tintsLoading.insert(key).inserted else { return }
        defer { tintsLoading.remove(key) }
        guard let image = await load(artwork, variant: .thumbnail) else { return }
        let color = await Task.detached(priority: .utility) { image.cgImage.flatMap(CoverPalette.dominant) }.value
        if let color { tints.values[key] = color }
    }

    /// Сцена обложки: оттенки фона, плашек и подписей; обложки нет или цвет ещё не готов — цвет макета.
    func scene(_ artwork: Artwork?) -> CoverPalette.Scene {
        CoverPalette.scene(artwork.flatMap(tint) ?? CoverPalette.fallback)
    }

    /// Файлы этих обложек переписаны на диске (разовый проход «квадратные обложки»): картинки в памяти перечитываются
    /// и подменяются на месте (строки, мини-плеер, «Сейчас играет» сразу показывают квадрат, без ноты в промежутке),
    /// посчитанный цвет сцены — заново. Чего в памяти нет, то прочтётся новым при первом показе.
    func coversRewritten(_ sha256s: Set<String>) async {
        for sha256 in sha256s.sorted() {
            let artwork = Artwork.library(sha256: sha256)
            for variant in Variant.allCases {
                let url = variant == .thumbnail ? paths.coverThumbURL(sha256: sha256) : paths.coverURL(sha256: sha256)
                let maxPixels = variant.maxPixels
                await memory.reload(Self.key(artwork, variant)) {
                    await CoverDecoding.run { Self.decode(url: url, maxPixels: maxPixels) }
                }
            }
            let key = Self.key(artwork, .thumbnail)
            guard tints.values[key] != nil, let image = memory.image(key) else { continue }
            let color = await Task.detached(priority: .utility) { image.cgImage.flatMap(CoverPalette.dominant) }.value
            if let color { tints.values[key] = color }
        }
    }

    /// Обложка того, что играет (обе величины), держится, пока не заиграет другое. nil — ничего не держать.
    func pin(_ artwork: Artwork?) {
        memory.pin(artwork.map { [Self.key($0, .thumbnail), Self.key($0, .full)] } ?? [])
    }

    /// Свой ключ на каждый размер — и для файлов (200, 600 и 1200 px), и для картинок по сети.
    nonisolated static func key(_ artwork: Artwork, _ variant: Variant) -> String {
        switch artwork {
        case .library(let sha256): "\(sha256)_\(variant.rawValue)"
        case .remote(let url): "\(url.absoluteString)#\(variant.rawValue)"
        case .playlist(let id, let revision): "playlist-\(id)-\(revision)_\(variant.rawValue)"
        }
    }

    nonisolated static func decode(url: URL, maxPixels: Int) -> ImageMemory<UIImage>.Loaded? {
        guard let image = ImageDownsampler.cgImage(url: url, maxPixels: maxPixels) else { return nil }
        return (UIImage(cgImage: image), ImageDownsampler.cost(image))
    }

    nonisolated static func fetch(_ url: URL, session: URLSession, maxPixels: Int) async -> ImageMemory<UIImage>.Loaded? {
        do {
            let (data, response) = try await session.data(from: url)
            guard !Task.isCancelled else { return nil }
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
            return await CoverDecoding.run {
                guard !Task.isCancelled else { return nil }
                return ImageDownsampler.cgImage(data: data, maxPixels: maxPixels).map { (UIImage(cgImage: $0), ImageDownsampler.cost($0)) }
            }
        } catch {
            return nil
        }
    }
}

/// Цвета обложек: наблюдаемый словарь (новый цвет перерисует сцену).
@MainActor @Observable
final class CoverTints {
    var values: [String: CoverPalette.RGB] = [:]
}
