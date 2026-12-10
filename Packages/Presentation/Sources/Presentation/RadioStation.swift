import Foundation
import Observation
import Core
import Sourcing

/// Семя радио (план 14): трек строкой (трек библиотеки — `RadioLibrary.candidate`) или исполнитель;
/// «Моя волна» (план 18) — несколько семян сразу.
public enum RadioSeed: Equatable, Sendable {
    case track(Candidate)
    case artist(ArtistPage)
    case wave(Wave)

    /// Название станции: «Радио по «Airbag»», «Радио исполнителя «Кино»», «Моя волна · Новое».
    public var title: String {
        switch self {
        case .track(let candidate): "Радио по «\(candidate.title)»"
        case .artist(let page): "Радио исполнителя «\(page.name)»"
        case .wave(let wave): wave.mode == .mix ? "Моя волна" : "Моя волна · \(wave.mode.title)"
        }
    }

    /// Капсула над обложкой «Сейчас играет»: «радио · по «Airbag»», «радио · Кино», «Моя волна».
    public var badge: String {
        switch self {
        case .track(let candidate): "радио · по «\(candidate.title)»"
        case .artist(let page): "радио · \(page.name)"
        case .wave: title
        }
    }
}

/// «Моя волна» (план 18): затравка — лайки и последние прослушивания (их собирает приложение). Волны семян
/// YouTube Music идут вперемешку, без повторов за сессию; «Любимое» вставляет свои треки через один; «Новое» не
/// предлагает того, что уже есть в библиотеке или в журнале.
public struct Wave: Equatable, Sendable {
    public enum Mode: String, Equatable, Sendable, CaseIterable, Identifiable {
        /// Лайки и недавнее вперемешку.
        case mix
        /// Семена — лайки, свои лайкнутые треки через один.
        case favorites
        /// Ничего из библиотеки и журнала.
        case fresh

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .mix: "Всё вместе"
            case .favorites: "Любимое"
            case .fresh: "Новое"
            }
        }

        /// Подпись на карточке и в «Настроить».
        public var subtitle: String {
            switch self {
            case .mix: "Подобрано по лайкам и недавнему"
            case .favorites: "Твои лайки и похожее на них"
            case .fresh: "Только то, чего нет в библиотеке и журнале"
            }
        }
    }

    public var mode: Mode
    /// Семена по порядку: от каждого — своя волна; открываются по `RadioStation.wavesAtOnce`.
    public var seeds: [Candidate]
    /// Свои треки через один с волной («Любимое»), по порядку.
    public var own: [Candidate]
    /// Не предлагать: id строк («<provider>:<id>») и песни (`Wave.song`).
    public var excludedIDs: Set<String>
    public var excludedSongs: Set<String>

    public init(mode: Mode, seeds: [Candidate], own: [Candidate] = [], excludedIDs: Set<String> = [],
                excludedSongs: Set<String> = []) {
        self.mode = mode
        self.seeds = seeds
        self.own = own
        self.excludedIDs = excludedIDs
        self.excludedSongs = excludedSongs
    }

    /// Ключ песни, как у памяти радио: нормализованное название и первый исполнитель.
    public static func song(title: String, artist: String?) -> String {
        let first = artist.flatMap { ArtistCredit.split($0).first } ?? ""
        return TitleMatching.normalized(title) + "\u{1F}" + TitleMatching.normalized(first)
    }
}

/// Что вышло у радио.
public enum RadioAnswer: Equatable, Sendable {
    /// Строки для очереди по порядку: без сыгранного и уже предложенного в эту сессию.
    case tracks([Candidate])
    /// Делать нечего: выключено, этот конец уже продолжали, ответ устарел.
    case nothing
    /// Не вышло; текст — тот же, что в `RadioStation.failure`.
    case failed(String)
}

/// Почему радио не пошло, если дело не в сети: причина со строчной буквы для «Радио …: <причина>».
public enum RadioError: Error, Equatable, Sendable {
    case notOnYouTube
    case noArtistRadio
    case nothingNew
    case noSeed
    /// «Моя волна»: ни лайков, ни прослушиваний.
    case noWaveSeed
    /// «Моя волна»: семена есть, но ни одно не нашлось на YouTube Music.
    case waveSeedsNotFound

    public var reason: String {
        switch self {
        case .notOnYouTube: "этого трека нет на YouTube Music"
        case .noArtistRadio: "у исполнителя нет радио на YouTube Music"
        case .nothingNew: "YouTube Music не предложил ничего нового"
        case .noSeed: "последние треки не нашлись на YouTube Music"
        case .noWaveSeed: "не от чего оттолкнуться — поставь ♥ или послушай что-нибудь"
        case .waveSeedsNotFound: "лайкнутые и недавние треки не нашлись на YouTube Music"
        }
    }
}

/// Память сессии: что звучало или уже предложено. Повтор — тот же id строки или та же песня (нормализованное
/// название и первый исполнитель): ремастер и другое видео той же песни — тоже повтор.
struct RadioMemory {
    private var ids: Set<String> = []
    private var songs: Set<String> = []

    init(ids: Set<String> = [], songs: Set<String> = []) {
        self.ids = ids
        self.songs = songs
    }

    static func song(_ candidate: Candidate) -> String {
        Wave.song(title: candidate.title, artist: candidate.artists.first?.name ?? candidate.artist)
    }

    mutating func insert(_ candidate: Candidate) {
        ids.insert(candidate.id)
        songs.insert(Self.song(candidate))
    }

    func contains(_ candidate: Candidate) -> Bool {
        ids.contains(candidate.id) || songs.contains(Self.song(candidate))
    }
}

/// Радио (план 14): станция от трека или исполнителя и «Продолжать похожим», когда очередь кончается. Решает только,
/// ЧТО играть дальше — строки волны YouTube Music без повторов за сессию; очередь, библиотеку и ссылки ведёт
/// приложение (`AppModel+Radio`). Сбой — честная причина в `failure`, без подстановок.
@MainActor @Observable
public final class RadioStation {
    public enum Mode: Equatable, Sendable {
        /// Обычная очередь: кончится — «Продолжать похожим» (если включено) по последним сыгранным.
        case queue
        /// Включена станция: кончается очередь — следующая порция той же волны.
        case station(title: String)
    }

    public private(set) var mode: Mode = .queue
    /// Семя включённой станции (капсула «радио · по «…»», карточка «Моей волны»); nil — станции нет.
    public private(set) var seed: RadioSeed?
    /// Какая станция сейчас включается (спиннер на её кнопке); nil — ничего не включается.
    public private(set) var starting: RadioSeed?
    /// Волна грузится (старт или добор).
    public private(set) var isLoading = false
    /// «Радио не включилось: …», «Радио остановилось: …», «Продолжить похожим не вышло: …»; nil — всё хорошо.
    public private(set) var failure: String?

    /// Сколько последних сыгранных — семена «Продолжать похожим».
    public static let seedCount = 3
    /// Сколько следующих страниц станции за один добор (у них много повторов).
    static let maxPages = 3
    /// «Моя волна»: сколько семян превращать в волны за раз (старт и добор, когда страницы кончились).
    public static let wavesAtOnce = 3

    @ObservationIgnored private let source: any RadioSource
    @ObservationIgnored private let continueSimilar: @MainActor () -> Bool
    @ObservationIgnored private let youtubeEnabled: @MainActor () -> Bool
    @ObservationIgnored private let batchSize: Int
    @ObservationIgnored private var memory = RadioMemory()
    /// Последние сыгранные, новые в конце; не больше `seedCount`.
    @ObservationIgnored private var recent: [Candidate] = []
    /// Строки станции, ещё не отданные (страница длиннее порции).
    @ObservationIgnored private var pool: [Candidate] = []
    /// Продолжения страниц: у станции трека или исполнителя — одно, у волны — по одному на волну (по кругу).
    @ObservationIgnored private var continuations: [String] = []
    /// «Моя волна»: семена, ещё не ставшие волнами; свои треки через один; чего не предлагать.
    @ObservationIgnored private var waveSeeds: [Candidate] = []
    @ObservationIgnored private var own: [Candidate] = []
    @ObservationIgnored private var excluded = RadioMemory()
    /// Для какого конца очереди уже добирали: один конец — одна добыча.
    @ObservationIgnored private var refilledFor: String?
    /// Новый старт и `leave` делают недоделанный ответ ненужным.
    @ObservationIgnored private var generation = 0

    /// - continueSimilar: «Продолжать похожим» в «Настройках» (станцию не касается);
    /// - youtubeEnabled: YouTube Music включён в «Источниках»; выключен — честная причина, без сети.
    public init(source: any RadioSource, continueSimilar: @escaping @MainActor () -> Bool,
                youtubeEnabled: @escaping @MainActor () -> Bool = { true }, batchSize: Int = 20) {
        self.source = source
        self.continueSimilar = continueSimilar
        self.youtubeEnabled = youtubeEnabled
        self.batchSize = batchSize
    }

    /// Заиграл трек (из очереди, библиотеки, волны или прослушки): больше не предлагать его в эту сессию; он же —
    /// свежее семя «Продолжать похожим».
    public func played(_ candidate: Candidate) {
        memory.insert(candidate)
        recent.removeAll { $0.id == candidate.id }
        recent.append(candidate)
        if recent.count > Self.seedCount { recent.removeFirst(recent.count - Self.seedCount) }
    }

    /// Включить станцию: первая страница волны. Трек-семя играет первым у приложения — в ответе его нет; у исполнителя
    /// первая строка волны тоже играет. Не вышло — прежний режим и прежняя станция остаются.
    public func start(_ seed: RadioSeed) async -> RadioAnswer {
        generation += 1
        let token = generation
        isLoading = true
        starting = seed
        failure = nil
        defer {
            if token == generation {
                isLoading = false
                starting = nil
            }
        }
        do {
            guard youtubeEnabled() else { throw SourceAccessError.disabled(.youtube) }
            if case .wave(let wave) = seed { return try await startWave(wave, title: seed.title, token: token) }
            let page: RadioPage
            switch seed {
            case .track(let candidate):
                guard let anchor = try await source.findTrack(like: candidate) else { throw RadioError.notOnYouTube }
                guard token == generation else { return .nothing }
                memory.insert(candidate)
                memory.insert(anchor)
                page = try await source.radio(.video(anchor.providerID))
            case .artist(let artist):
                if let playlist = artist.radioPlaylistID {
                    page = try await source.radio(.playlist(playlist))
                } else if let top = artist.topTracks.first(where: { $0.provider == .youtube }) {
                    page = try await source.radio(.video(top.providerID))
                } else {
                    throw RadioError.noArtistRadio
                }
            case .wave:
                return .nothing                                    // выше
            }
            guard token == generation else { return .nothing }
            var rows = page.tracks
            // Исключения и свои треки — только у волны; не вышло — прежняя станция (может, волна) остаётся.
            let previous = (excluded, own)
            (excluded, own) = (RadioMemory(), [])
            let batch = take(from: &rows, limit: batchSize)
            guard !batch.isEmpty else {
                (excluded, own) = previous
                throw RadioError.nothingNew
            }
            mode = .station(title: seed.title)
            self.seed = seed
            pool = rows
            continuations = page.continuation.map { [$0] } ?? []
            waveSeeds = []
            refilledFor = nil
            return .tracks(batch)
        } catch {
            guard token == generation else { return .nothing }
            return fail("Радио не включилось", error)
        }
    }

    /// Конец очереди зазвучал (`PlayerEngine.lastEntryKey`): следующая порция. Станция — её волна (переключатель не
    /// важен); иначе — «Продолжать похожим» по последним сыгранным, если включено. Один конец — одна добыча.
    public func refill(after endKey: String) async -> RadioAnswer {
        guard endKey != refilledFor, !isLoading else { return .nothing }
        let station: Bool
        switch mode {
        case .station:
            station = true
        case .queue:
            // Выключено или ещё ничего не заиграло (семян нет): ждать, конец не отмечать.
            guard continueSimilar(), !recent.isEmpty else { return .nothing }
            station = false
        }
        refilledFor = endKey
        let token = generation
        isLoading = true
        defer { if token == generation { isLoading = false } }
        do {
            guard youtubeEnabled() else { throw SourceAccessError.disabled(.youtube) }
            let batch = station ? try await nextFromStation(token: token) : try await similarToRecent(token: token)
            guard token == generation else { return .nothing }
            guard !batch.isEmpty else { throw RadioError.nothingNew }
            failure = nil
            return .tracks(batch)
        } catch {
            guard token == generation else { return .nothing }
            guard station else { return fail("Продолжить похожим не вышло", error) }
            // Станция кончилась: очередь доиграет; этот конец «Продолжать похожим» не подхватит (refilledFor).
            endStation()
            return fail("Радио остановилось", error)
        }
    }

    /// Пользователь сам выбрал, что играть: станция кончилась, причина забыта, недоделанный ответ брошен.
    /// Память сессии и семена остаются.
    public func leave() {
        generation += 1
        endStation()
        refilledFor = nil
        failure = nil
        isLoading = false
        starting = nil
    }

    /// Этот конец очереди не продолжать: «Выключить радио» — «Продолжать похожим» не должен включить его снова.
    public func hold(endKey: String) {
        refilledFor = endKey
    }

    // MARK: - Внутри

    private func endStation() {
        mode = .queue
        seed = nil
        pool = []
        continuations = []
        waveSeeds = []
        own = []
        excluded = RadioMemory()
    }

    /// «Моя волна»: первые волны семян вперемешку (+ свои через один). Не вышло — прежняя станция остаётся.
    private func startWave(_ wave: Wave, title: String, token: Int) async throws -> RadioAnswer {
        guard !wave.seeds.isEmpty || !wave.own.isEmpty else { throw RadioError.noWaveSeed }
        var seeds = wave.seeds
        let pages = try await openWaves(&seeds, token: token)
        guard token == generation else { return .nothing }
        guard !pages.isEmpty || !wave.own.isEmpty else { throw RadioError.waveSeedsNotFound }
        // Состояние станции меняется только при удаче: сбой оставляет прежнюю.
        let previous = (excluded, own)
        excluded = RadioMemory(ids: wave.excludedIDs, songs: wave.excludedSongs)
        own = wave.own
        var rows = Self.interleave(pages.map(\.tracks))
        let batch = mixOwn(take(from: &rows, limit: waveRowLimit))
        guard !batch.isEmpty else {
            (excluded, own) = previous
            throw RadioError.nothingNew
        }
        mode = .station(title: title)
        seed = .wave(wave)
        pool = rows
        continuations = pages.compactMap(\.continuation)
        waveSeeds = seeds
        refilledFor = nil
        return .tracks(batch)
    }

    /// Следующие семена → волны (не больше `wavesAtOnce`; попыток — вдвое больше: свои записи на YouTube не найдутся).
    /// Первая строка волны трека — само семя: оно не предлагается.
    private func openWaves(_ seeds: inout [Candidate], token: Int) async throws -> [RadioPage] {
        var pages: [RadioPage] = []
        var attempts = 0
        while pages.count < Self.wavesAtOnce, attempts < Self.wavesAtOnce * 2, !seeds.isEmpty {
            attempts += 1
            let seed = seeds.removeFirst()
            guard let anchor = try await source.findTrack(like: seed) else { continue }
            guard token == generation else { throw CancellationError() }
            var page = try await source.radio(.video(anchor.providerID))
            guard token == generation else { throw CancellationError() }
            page.tracks.removeAll { $0.id == anchor.id || $0.id == seed.id }
            pages.append(page)
        }
        return pages
    }

    /// Сколько строк волны в порции: со своими треками через один — половина.
    private var waveRowLimit: Int { own.isEmpty ? batchSize : max(1, batchSize / 2) }

    /// Свои треки через один со строками волны: свой, строка, свой… Строки кончились — свои до конца порции.
    /// Свой, уже звучавший в эту сессию, пропускается.
    private func mixOwn(_ rows: [Candidate]) -> [Candidate] {
        guard !own.isEmpty else { return rows }
        var result: [Candidate] = []
        var rest = rows[...]
        while result.count < batchSize, !own.isEmpty || !rest.isEmpty {
            if let mine = nextOwn() { result.append(mine) }
            if let row = rest.popFirst(), result.count < batchSize { result.append(row) }
            if own.isEmpty, rest.isEmpty { break }
        }
        return result
    }

    private func nextOwn() -> Candidate? {
        while !own.isEmpty {
            let mine = own.removeFirst()
            guard !memory.contains(mine) else { continue }
            memory.insert(mine)
            return mine
        }
        return nil
    }

    /// Станция: порция из остатка страницы; остаток выбран — следующие страницы (волны — по кругу), у волны —
    /// новые семена; не больше `maxPages` запросов за добор.
    private func nextFromStation(token: Int) async throws -> [Candidate] {
        let limit = waveRowLimit
        var rows = take(from: &pool, limit: limit)
        var pages = 0
        while rows.isEmpty, pages < Self.maxPages, !continuations.isEmpty || !waveSeeds.isEmpty {
            pages += 1
            if !continuations.isEmpty {
                let next = continuations.removeFirst()
                let page = try await source.radioMore(next)
                guard token == generation else { throw CancellationError() }
                pool += page.tracks
                if let more = page.continuation { continuations.append(more) }
            } else {
                var seeds = waveSeeds
                let opened = try await openWaves(&seeds, token: token)
                waveSeeds = seeds
                pool += Self.interleave(opened.map(\.tracks))
                continuations += opened.compactMap(\.continuation)
            }
            rows = take(from: &pool, limit: limit)
        }
        return mixOwn(rows)
    }

    /// «Продолжать похожим»: волны последних сыгранных (новые первыми) по очереди — 1-я строка каждой, потом 2-я…
    /// Семя не с YouTube — тот же трек на YouTube Music; ни одно не нашлось — `noSeed`.
    private func similarToRecent(token: Int) async throws -> [Candidate] {
        var waves: [[Candidate]] = []
        for seed in recent.reversed() {
            guard let anchor = try await source.findTrack(like: seed) else { continue }
            guard token == generation else { throw CancellationError() }
            memory.insert(anchor)
            waves.append(try await source.radio(.video(anchor.providerID)).tracks)
            guard token == generation else { throw CancellationError() }
        }
        guard !waves.isEmpty else { throw RadioError.noSeed }
        var rows = Self.interleave(waves)
        return take(from: &rows, limit: batchSize)
    }

    /// Первые limit строк, которых не было в эту сессию (и не исключённых волной); взятые запоминаются и уходят из rows.
    private func take(from rows: inout [Candidate], limit: Int) -> [Candidate] {
        var batch: [Candidate] = []
        while !rows.isEmpty, batch.count < limit {
            let row = rows.removeFirst()
            guard !memory.contains(row), !excluded.contains(row) else { continue }
            memory.insert(row)
            batch.append(row)
        }
        return batch
    }

    private func fail(_ action: String, _ error: any Error) -> RadioAnswer {
        let reason = (error as? RadioError)?.reason ?? ErrorText.networkReason(error) ?? ErrorText.reason(error)
        let text = "\(action): \(Self.lowercasingFirst(reason))"
        failure = text
        return .failed(text)
    }

    /// Волны по очереди: первая строка каждой, потом вторая…
    static func interleave(_ waves: [[Candidate]]) -> [Candidate] {
        var result: [Candidate] = []
        let longest = waves.map(\.count).max() ?? 0
        for i in 0..<longest {
            for wave in waves where i < wave.count { result.append(wave[i]) }
        }
        return result
    }

    /// «Нет сети» → «нет сети»: причина идёт после двоеточия. Латиница («YouTube…») — имя, как есть.
    static func lowercasingFirst(_ text: String) -> String {
        let capitals: ClosedRange<Character> = "А"..."Я"
        guard let first = text.first, first == "Ё" || capitals.contains(first) else { return text }
        return first.lowercased() + text.dropFirst()
    }
}
