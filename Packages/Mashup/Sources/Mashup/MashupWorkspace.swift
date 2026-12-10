import Analysis
import AnalysisStore
import Foundation
import Library
import Separation

/// Флаг отмены для синхронной работы на своей очереди.
public final class MashupCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    public init() {}

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    public func cancel() {
        lock.lock()
        value = true
        lock.unlock()
    }
}

/// Источники звука клипов и их подготовка: файл версии из библиотеки или стемы из кэша разделения
/// (Opus 128 в CAF или старые float32 — читаются одинаково) →
/// `ClipRenderer` → план сведения. Синхронные методы — не с главного потока; `plan(_:)` уводит работу
/// на свою очередь и отменяется вместе с задачей.
public final class MashupWorkspace: Sendable {
    public let store: LibraryStore
    public let renderer: ClipRenderer
    /// Кэш стемов (`Caches/Stems`): разделение запускает экран, сюда — только чтение готового.
    public let stemCache: (@Sendable (String) -> Stems?)?
    /// Стемы версии пошли в клип: отметка для LRU кэша стемов.
    public let stemUsed: (@Sendable (String) -> Void)?
    static let queue = DispatchQueue(label: "plastinka.mashup.work", qos: .userInitiated)

    public init(store: LibraryStore, renderer: ClipRenderer = ClipRenderer(),
                stemCache: (@Sendable (String) -> Stems?)? = nil, stemUsed: (@Sendable (String) -> Void)? = nil) {
        self.store = store
        self.renderer = renderer
        self.stemCache = stemCache
        self.stemUsed = stemUsed
    }

    /// Файл версии источника клипа.
    public func sourceFileURL(_ clip: MashupClip) throws -> URL {
        let path: String?
        do {
            path = try store.fileVersionPath(id: clip.sourceFileVersionID)
        } catch {
            throw MashupError.unreadableSource(title: clip.sourceTitle, detail: error.localizedDescription)
        }
        guard let path else { throw MashupError.sourceMissing(title: clip.sourceTitle) }
        let url = store.paths.url(forRelativePath: path)
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
            throw MashupError.sourceMissing(title: clip.sourceTitle)
        }
        return url
    }

    /// Файлы, которые суммируются в клипе: весь трек или выбранные стемы.
    public func sources(for clip: MashupClip) throws -> [URL] {
        try sources(for: clip, key: ClipAudioKey(clip: clip)).urls
    }

    /// Файлы клипа и их гейны: весь трек, выбранные стемы или (стемовый пресет) стемы с гейнами вокала и музыки.
    /// Стемов нет — честная ошибка «сначала разделите трек», а не весь трек вместо минуса.
    func sources(for clip: MashupClip, key: ClipAudioKey) throws -> (urls: [URL], gains: [Float]?) {
        guard let names = key.stemNames, !names.isEmpty else { return ([try sourceFileURL(clip)], nil) }
        _ = try sourceFileURL(clip)   // источник удалён — честнее сказать это, чем «нет стемов»
        guard let stems = stemCache?(clip.sourceFileVersionID) else {
            throw MashupError.stemsNotReady(title: clip.sourceTitle)
        }
        stemUsed?(clip.sourceFileVersionID)
        let picked = names.compactMap(Stem.init(rawValue:))
        let gains = key.stemMix.map { mix in picked.map { Float(mix.gain($0.rawValue)) } }
        return (picked.map { stems.url(for: $0) }, gains)
    }

    /// Подготовить слышимые клипы разложенного проекта и собрать план сведения. Синхронный.
    /// `progress(готово, всего)` — по клипам.
    public func makePlan(_ project: MashupProject, styles: MashupStyles = .none,
                         cancel: MashupCancelFlag = MashupCancelFlag(),
                         progress: (Int, Int) -> Void = { _, _ in }) throws -> MixPlan {
        let soloed = project.lanes.contains(where: \.solo)
        let audible = project.lanes.filter { !$0.mute && (!soloed || $0.solo) }
            .flatMap { lane in lane.clips.map { Prep(clip: $0, lane: lane.id, styles: styles) } }
        let prepared = try prepare(audible, cancel: cancel, progress: progress)
        var plan = MixPlan.make(project, clips: prepared.mapValues { ($0.url, $0.frames) })
        plan.grid = styles.grid
        return plan
    }

    /// Живое превью: клипы всех дорожек (и без звука — включить их можно на ходу) → план `live`.
    public func makeLivePlan(_ project: MashupProject, styles: MashupStyles = .none,
                             cancel: MashupCancelFlag = MashupCancelFlag(),
                             progress: (Int, Int) -> Void = { _, _ in }) throws -> LivePlan {
        let all = project.lanes.flatMap { lane in lane.clips.map { Prep(clip: $0, lane: lane.id, styles: styles) } }
        let prepared = try prepare(all, cancel: cancel, progress: progress)
        var plan = MixPlan.make(project, clips: prepared.mapValues { ($0.url, $0.frames) }, live: true)
        plan.grid = styles.grid
        return LivePlan(plan: plan, clips: prepared)
    }

    /// Сетка стиля клипа по анализу источника (Chopped & Screwed на клипе или дорожке): сильные доли → кадры
    /// подготовленного клипа (с начала обрезки и со скоростью клипа). Стилю сетка не нужна — nil; нужна, а анализа
    /// нет — честная ошибка, а не клип без рубки.
    func clipGrid(_ clip: MashupClip, style: StyleSetting?) throws -> StyleGrid? {
        guard let style, style.preset.needsGrid else { return nil }
        guard let analysis = try? store.trackAnalysis(fileVersionID: clip.sourceFileVersionID), let grid = analysis.grid,
              grid.downbeats.count >= 2 else {
            throw MashupError.styleNeedsGrid(title: clip.sourceTitle, style: style.preset.title)
        }
        return StyleGrid.track(downbeatSeconds: grid.downbeats, meter: grid.meter, startSeconds: clip.inSeconds,
                               rate: clip.rate)
    }

    /// Клип к подготовке: «запекаемый» стиль и стемовый пресет.
    struct Prep {
        var clip: MashupClip
        var style: StyleSetting?
        var stemStyle: StyleSetting?

        init(clip: MashupClip, lane: String, styles: MashupStyles) {
            self.clip = clip
            style = styles.clipStyle(clip.id, lane: lane)
            stemStyle = styles.stemStyle(clip.id, lane: lane)
        }
    }

    private func prepare(_ clips: [Prep], cancel: MashupCancelFlag,
                         progress: (Int, Int) -> Void) throws -> [String: PreparedClip] {
        guard !clips.isEmpty else { throw MashupError.emptyProject }
        var prepared: [String: PreparedClip] = [:]
        var keep: Set<String> = []
        progress(0, clips.count)
        for (i, prep) in clips.enumerated() {
            if cancel.isCancelled { throw MashupError.cancelled }
            let clip = prep.clip
            let key = ClipAudioKey(clip: clip, style: prep.style, grid: try clipGrid(clip, style: prep.style),
                                   stemStyle: prep.stemStyle)
            let url: URL
            if let cached = renderer.cachedURL(key) {
                url = cached
            } else {
                let (urls, gains) = try sources(for: clip, key: key)
                url = try renderer.render(key, sources: urls, gains: gains, title: clip.sourceTitle,
                                          isCancelled: { cancel.isCancelled })
            }
            keep.insert(key.cacheFileName)
            prepared[clip.id] = PreparedClip(key: key, url: url, frames: key.outputFrames)
            progress(i + 1, clips.count)
        }
        renderer.trimCache(keeping: keep)
        return prepared
    }

    /// `makeLivePlan` на своей очереди; отмена задачи останавливает подготовку между клипами.
    public func livePlan(_ project: MashupProject, styles: MashupStyles = .none,
                         progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async throws -> LivePlan {
        let cancel = MashupCancelFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Self.queue.async {
                    continuation.resume(with: Result {
                        try self.makeLivePlan(project, styles: styles, cancel: cancel, progress: progress)
                    })
                }
            }
        } onCancel: {
            cancel.cancel()
        }
    }

    /// То же на своей очереди; отмена задачи останавливает подготовку между кусками.
    public func plan(_ project: MashupProject, styles: MashupStyles = .none,
                     progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async throws -> MixPlan {
        let cancel = MashupCancelFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Self.queue.async {
                    continuation.resume(with: Result {
                        try self.makePlan(project, styles: styles, cancel: cancel, progress: progress)
                    })
                }
            }
        } onCancel: {
            cancel.cancel()
        }
    }
}

/// Подготовленный клип: из чего он (ключ кэша) и где лежит.
public struct PreparedClip: Equatable, Sendable {
    public var key: ClipAudioKey
    public var url: URL
    public var frames: Int
}

/// План живого превью и подготовленные клипы: правка, которая не меняет звук клипов (гейн, фейды, вид
/// перехода, громкость и mute/solo дорожек), собирается из них заново без подготовки.
public struct LivePlan: Equatable, Sendable {
    public var plan: MixPlan
    public var clips: [String: PreparedClip]

    /// План правки из уже подготовленных клипов; nil — какой-то клип звучит иначе (обрезка, темп, тон, стемы)
    /// или новый: нужна подготовка.
    public func reusing(_ project: MashupProject, styles: MashupStyles = .none) -> LivePlan? {
        for lane in project.lanes {
            for clip in lane.clips {
                // сетка рубки — из анализа при подготовке: та же правка клипа — та же сетка
                let key = ClipAudioKey(clip: clip, style: styles.clipStyle(clip.id, lane: lane.id),
                                       grid: clips[clip.id]?.key.grid, stemStyle: styles.stemStyle(clip.id, lane: lane.id))
                if clips[clip.id]?.key != key { return nil }
            }
        }
        let used = Set(project.lanes.flatMap(\.clips).map(\.id))
        let kept = clips.filter { used.contains($0.key) }
        var plan = MixPlan.make(project, clips: kept.mapValues { ($0.url, $0.frames) }, live: true)
        plan.grid = styles.grid
        return LivePlan(plan: plan, clips: kept)
    }
}
