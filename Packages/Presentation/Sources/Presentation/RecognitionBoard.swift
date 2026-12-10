import Foundation
import Observation
import Core
import Library
import Recognizer

/// Что показать в шторке «Скачано с YouTube»: распознанные поля и кандидаты из каталогов.
public struct RecognitionProposal: Equatable, Sendable, Identifiable {
    public var trackID: String
    /// Заголовок видео как был; nil — трек ждал проверки с прошлого запуска, заголовка уже нет.
    public var original: String?
    /// Поля от TitleCleaner — они уже в библиотеке.
    public var cleaned: TitleCleaner.Result
    /// Длительность видео, с.
    public var seconds: Int?
    /// От лучшего к худшему (`Matcher.ranked`).
    public var candidates: [MetaCandidate]
    /// Предвыбранный — лучший.
    public var selected: MetaCandidate.ID?
    /// «Не нашлось: нет сети», «Не нашлось в каталогах», «Не сохранилось: …».
    public var note: String?

    public var id: String { trackID }

    /// ✓ у полей шторки: что совпало уверенно с этим кандидатом.
    public func verdict(for candidate: MetaCandidate) -> Matcher.Verdict {
        Matcher.score(title: cleaned.title, artist: cleaned.artist, seconds: seconds, against: candidate)
    }

    /// Лента обложек: кандидаты с обложкой, без повторов одной картинки, в порядке кандидатов.
    public var coverChoices: [MetaCandidate] { Self.coverChoices(candidates) }

    static func coverChoices(_ candidates: [MetaCandidate]) -> [MetaCandidate] {
        var seen = Set<URL>()
        return candidates.filter { $0.coverURL.map { seen.insert($0).inserted } ?? false }
    }
}

extension CoverSource {
    /// Подпись источника обложки в шторках.
    public var displayName: String {
        switch self {
        case .itunes: "iTunes"
        case .deezer: "Deezer"
        case .musicbrainz: "MusicBrainz"
        case .discogs: "Discogs"
        case .bandcamp: "Bandcamp"
        case .youtubeFrame: "Кадр видео"
        case .web: "Из интернета"
        case .photos: "Из Фото"
        case .file: "Из Файлов"
        case .archive: "Internet Archive"
        case .jamendo: "Jamendo"
        case .collage: "Коллаж миксапа"
        case .yandex: "Яндекс Музыка"
        case .soundcloud: "SoundCloud"
        }
    }
}

/// Ход «Подобрать обложки»: проверено, всего, заменено.
public struct UpgradeProgress: Equatable, Sendable {
    public var done: Int
    public var total: Int
    public var replaced: Int

    public init(done: Int, total: Int, replaced: Int) {
        self.done = done
        self.total = total
        self.replaced = replaced
    }
}

/// Итог «Подобрать обложки»: заменено; пропущено (не уверен, нет обложки, сбой) — из них без сети; остановлено ли.
public struct UpgradeReport: Equatable, Sendable {
    public var replaced: Int
    public var skipped: Int
    public var offline: Int
    public var stopped: Bool

    public init(replaced: Int, skipped: Int, offline: Int, stopped: Bool) {
        self.replaced = replaced
        self.skipped = skipped
        self.offline = offline
        self.stopped = stopped
    }

    /// «Заменено 12, не нашлось 3», «… (нет сети — 1)», «Остановлено. …».
    public var summary: String {
        if !stopped && replaced + skipped == 0 { return "Кадров из видео нет — менять нечего" }
        var text = "Заменено \(replaced), не нашлось \(skipped)"
        if offline > 0 { text += " (нет сети — \(offline))" }
        return stopped ? "Остановлено. " + text : text
    }
}

/// Распознавание сохранённых видео (план 04): после `commitVersion` трек получает поля от TitleCleaner, потом
/// кандидатов из iTunes, MusicBrainz и Deezer. Уверенное совпадение (§4.5) применяется само, с обложкой;
/// сомнительное — `needs_review` и шторка с кандидатами. Очередь одна: следующее распознавание ждёт, пока шторка
/// закрыта (три сохранённых видео подряд не откроют три шторки). Сеть и библиотека — через закрытия.
@MainActor @Observable
public final class RecognitionBoard {
    public struct Dependencies: Sendable {
        /// Кандидаты: название, артист (nil — неизвестен), длительность видео.
        public var lookup: @Sendable (String, String?, Int?) async -> Lookup
        /// Картинка по ссылке; сбой — с причиной (HTTP 404, нет сети).
        public var download: @Sendable (URL) async throws -> Data
        /// CoverStore.ingest вне главного потока.
        public var ingest: @Sendable (Data, CoverSource) async throws -> CoverRecord
        public var apply: @Sendable (String, MetadataEdit, CoverRecord?) async throws -> Void
        /// «Готово» в шторке — явный выбор пользователя: правка руками («Информация» → «Изменить») снимается, поля —
        /// выбранные. nil — как `apply`.
        public var choose: (@Sendable (String, MetadataEdit, CoverRecord?) async throws -> Void)?
        public var setCover: @Sendable (CoverRecord, CoverScope) async throws -> Void
        public var needsReview: @Sendable (String) async throws -> Void
        /// «Оставить как есть»: статус `ok`.
        public var reviewed: @Sendable (String) async throws -> Void
        /// Треки `needs_review`, старые первыми.
        public var pendingReview: @Sendable () async throws -> [LibraryTrack]
        /// Треки с кадром видео вместо обложки (задача 6).
        public var videoFrames: @Sendable () async throws -> [VideoFrameCover]

        public init(lookup: @escaping @Sendable (String, String?, Int?) async -> Lookup,
                    download: @escaping @Sendable (URL) async throws -> Data,
                    ingest: @escaping @Sendable (Data, CoverSource) async throws -> CoverRecord,
                    apply: @escaping @Sendable (String, MetadataEdit, CoverRecord?) async throws -> Void,
                    setCover: @escaping @Sendable (CoverRecord, CoverScope) async throws -> Void,
                    needsReview: @escaping @Sendable (String) async throws -> Void,
                    reviewed: @escaping @Sendable (String) async throws -> Void,
                    pendingReview: @escaping @Sendable () async throws -> [LibraryTrack],
                    videoFrames: @escaping @Sendable () async throws -> [VideoFrameCover],
                    choose: (@Sendable (String, MetadataEdit, CoverRecord?) async throws -> Void)? = nil) {
            self.lookup = lookup
            self.choose = choose
            self.download = download
            self.ingest = ingest
            self.apply = apply
            self.setCover = setCover
            self.needsReview = needsReview
            self.reviewed = reviewed
            self.pendingReview = pendingReview
            self.videoFrames = videoFrames
        }
    }

    /// Открытая шторка «Скачано с YouTube»; nil — закрыта.
    public private(set) var proposal: RecognitionProposal?
    /// «Готово» в шторке: качается обложка и пишутся поля.
    public private(set) var isApplying = false
    /// Тост для того, что случилось без шторки («обложка не скачалась»).
    @ObservationIgnored public var onNotice: (@MainActor (String) -> Void)?
    /// «Подобрать обложки» идёт.
    public private(set) var isUpgrading = false
    public private(set) var upgradeProgress: UpgradeProgress?
    /// Итог последнего прогона.
    public private(set) var upgradeReport: UpgradeReport?
    /// Прогон не начался: библиотека не читается.
    public private(set) var upgradeError: String?
    @ObservationIgnored private var upgradeCancelled = false

    /// Одно распознавание. `rename` — записать поля от TitleCleaner (новое сохранение); у ждущих проверки они уже там.
    struct Job: Sendable {
        var trackID: String
        var original: String?
        var cleaned: TitleCleaner.Result
        /// Что писать артистом, пока каталоги не ответили: от TitleCleaner, иначе канал (как сохранила очередь).
        var storedArtist: String?
        var seconds: Int?
        var rename: Bool
    }

    @ObservationIgnored let deps: Dependencies
    @ObservationIgnored private var queue: [Job] = []
    @ObservationIgnored private var current: String?
    @ObservationIgnored private var pump: Task<Void, Never>?

    public init(dependencies: Dependencies) {
        deps = dependencies
    }

    /// Сохранено видео: почистить заголовок, найти кандидатов. Тот же трек уже в работе — ничего (присоединяется).
    public func recognize(trackID: String, rawTitle: String, channel: String?, seconds: Int?) {
        guard !isKnown(trackID) else { return }
        let cleaned = TitleCleaner.clean(rawTitle, channel: channel)
        let stored = cleaned.artist ?? channel
        let changed = cleaned.title != rawTitle || stored != channel
        queue.append(Job(trackID: trackID, original: rawTitle, cleaned: cleaned, storedArtist: stored, seconds: seconds,
                         rename: changed))
        startPump()
    }

    /// Вход в приложение: треки, оставшиеся `needs_review` (шторку закрыли вместе с приложением), — снова в очередь.
    public func resume() async {
        guard let waiting = try? await deps.pendingReview() else { return }
        for track in waiting where !isKnown(track.id) {
            queue.append(Job(trackID: track.id, original: nil,
                             cleaned: TitleCleaner.Result(artist: track.artistName, title: track.title),
                             storedArtist: track.artistName, seconds: Self.seconds(ms: track.durationMs), rename: false))
        }
        startPump()
    }

    /// «Готово» в шторке: поля как в шторке (могли поправить руками) и обложка выбранного кандидата.
    /// Обложка не скачалась — поля всё равно пишутся, причина — тостом. Поля не записались — шторка остаётся с причиной.
    public func accept(_ edit: MetadataEdit, coverFrom candidate: MetaCandidate?) async {
        guard let proposal, !isApplying else { return }
        isApplying = true
        let (cover, coverFailure) = await fetchCover(candidate)
        do {
            try await (deps.choose ?? deps.apply)(proposal.trackID, edit, cover)
            self.proposal = nil
            if let coverFailure { onNotice?("«\(edit.title)»: обложка не скачалась — \(coverFailure)") }
        } catch {
            self.proposal?.note = "Не сохранилось: \(ErrorText.reason(error))"
        }
        isApplying = false
        if self.proposal == nil { startPump() }
    }

    /// «Оставить как есть»: поля от TitleCleaner остаются, трек больше не ждёт проверки.
    public func dismiss() async {
        guard let proposal, !isApplying else { return }
        self.proposal = nil
        try? await deps.reviewed(proposal.trackID)
        startPump()
    }

    /// Дождаться, пока очередь встанет: пуста или ждёт закрытия шторки.
    public func settled() async {
        while let running = pump {
            await running.value
            if pump == running { break }
        }
    }

    // MARK: - Подобрать обложки

    /// Кадры видео (не квадрат, `youtube_frame`) меняются на обложки — только при уверенном совпадении (§4.5),
    /// поля трека не трогаются. Альбом с кадром — один раз на альбом. «Остановить» — между треками.
    @discardableResult
    public func upgradeVideoFrameCovers() async -> UpgradeReport {
        guard !isUpgrading else { return upgradeReport ?? UpgradeReport(replaced: 0, skipped: 0, offline: 0, stopped: false) }
        isUpgrading = true
        upgradeCancelled = false
        upgradeError = nil
        defer { isUpgrading = false }
        let frames: [VideoFrameCover]
        do {
            frames = try await deps.videoFrames()
        } catch {
            upgradeError = ErrorText.describe(error, failed: "Библиотека не читается")
            upgradeReport = nil
            return UpgradeReport(replaced: 0, skipped: 0, offline: 0, stopped: false)
        }
        var seen = Set<CoverScope>()
        let work = frames.filter { seen.insert($0.scope).inserted }
        var report = UpgradeReport(replaced: 0, skipped: 0, offline: 0, stopped: false)
        upgradeProgress = UpgradeProgress(done: 0, total: work.count, replaced: 0)
        upgradeReport = nil
        for (index, item) in work.enumerated() {
            if upgradeCancelled {
                report.stopped = true
                break
            }
            switch await upgrade(item) {
            case .replaced: report.replaced += 1
            case .skipped: report.skipped += 1
            case .offline:
                report.skipped += 1
                report.offline += 1
            }
            upgradeProgress = UpgradeProgress(done: index + 1, total: work.count, replaced: report.replaced)
        }
        upgradeReport = report
        return report
    }

    /// «Остановить»: текущий трек доделывается, следующие — нет.
    public func cancelUpgrade() {
        guard isUpgrading else { return }
        upgradeCancelled = true
    }

    private enum UpgradeOutcome { case replaced, skipped, offline }

    private func upgrade(_ item: VideoFrameCover) async -> UpgradeOutcome {
        let track = item.track
        // старые видео хранят заголовок и канал как были; распознанные — уже чистые поля
        let cleaned = TitleCleaner.clean(track.title, channel: track.artistName)
        let artist = cleaned.artist ?? track.artistName
        let seconds = Self.seconds(ms: track.durationMs)
        let found = await deps.lookup(cleaned.title, artist, seconds)
        if found.failureNote != nil { return .offline }
        guard let best = Matcher.best(of: found.candidates, title: cleaned.title, artist: artist, seconds: seconds),
              best.verdict.isConfident else { return .skipped }
        let (cover, _) = await fetchCover(best.candidate)
        guard let cover else { return .skipped }
        do {
            try await deps.setCover(cover, item.scope)
            return .replaced
        } catch {
            return .skipped
        }
    }

    // MARK: - Очередь

    private func isKnown(_ trackID: String) -> Bool {
        current == trackID || proposal?.trackID == trackID || queue.contains { $0.trackID == trackID }
    }

    private func startPump() {
        guard pump == nil, proposal == nil, !queue.isEmpty else { return }
        pump = Task { [weak self] in
            while let self, self.proposal == nil, !self.queue.isEmpty {
                let job = self.queue.removeFirst()
                self.current = job.trackID
                await self.process(job)
                self.current = nil
            }
            self?.pump = nil
        }
    }

    private func process(_ job: Job) async {
        if job.rename {
            let edit = MetadataEdit(title: job.cleaned.title, artistName: job.storedArtist, albumTitle: nil, year: nil)
            do { try await deps.apply(job.trackID, edit, nil) } catch { return }   // трек удалили, пока искали
        }
        let found = await deps.lookup(job.cleaned.title, job.cleaned.artist, job.seconds)
        if let note = found.failureNote {
            // сеть, а не данные: трек не помечаем — шторка лишь честно говорит, что не нашлось
            proposal = RecognitionProposal(trackID: job.trackID, original: job.original, cleaned: job.cleaned,
                                           seconds: job.seconds, candidates: [], selected: nil, note: note)
            return
        }
        let ranked = Matcher.ranked(found.candidates, title: job.cleaned.title, artist: job.cleaned.artist,
                                    seconds: job.seconds)
        if let best = ranked.first,
           Matcher.score(title: job.cleaned.title, artist: job.cleaned.artist, seconds: job.seconds, against: best).isConfident {
            let (cover, coverFailure) = await fetchCover(best)
            let edit = Self.edit(from: best)
            do { try await deps.apply(job.trackID, edit, cover) } catch { return }
            if let coverFailure { onNotice?("«\(edit.title)»: обложка не скачалась — \(coverFailure)") }
            return
        }
        try? await deps.needsReview(job.trackID)
        proposal = RecognitionProposal(trackID: job.trackID, original: job.original, cleaned: job.cleaned,
                                       seconds: job.seconds, candidates: ranked, selected: ranked.first?.id,
                                       note: ranked.isEmpty ? "Не нашлось в каталогах" : nil)
    }

    // MARK: - Помощники

    /// Обложка кандидата: скачать и положить в CoverStore. Нет ссылки — (nil, nil); сбой — (nil, причина).
    func fetchCover(_ candidate: MetaCandidate?) async -> (CoverRecord?, String?) {
        guard let candidate, let url = candidate.coverURL else { return (nil, nil) }
        do {
            let data = try await deps.download(url)
            return (try await deps.ingest(data, candidate.source), nil)
        } catch {
            return (nil, Self.coverFailure(error))
        }
    }

    nonisolated static func coverFailure(_ error: Error) -> String {
        switch error {
        case CoverError.unreadable: "картинка не читается"
        case CoverError.writeFailed(let reason): reason
        default: MetadataLookup.describe(error)
        }
    }

    nonisolated static func edit(from candidate: MetaCandidate) -> MetadataEdit {
        MetadataEdit(title: candidate.title, artistName: candidate.artist, albumTitle: candidate.album,
                     year: candidate.year)
    }

    nonisolated static func seconds(ms: Int) -> Int { (ms + 500) / 1_000 }
}
