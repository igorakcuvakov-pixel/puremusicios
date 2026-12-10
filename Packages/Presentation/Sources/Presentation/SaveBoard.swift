import Foundation
import Observation
import Downloader
import Sourcing

/// Что показать в строке трека про его сохранение.
public enum SaveStatus: Equatable, Sendable {
    /// В очереди, resolve, загрузка, упаковка.
    case active(DownloadState)
    case done
    /// «Остановлено» — по просьбе пользователя, не ошибка.
    case stopped
    /// Причина по-русски.
    case failed(String)

    public static let interruptedMessage = "Сохранение оборвалось без ответа — попробуй ещё раз"

    /// describe — причина сбоя по-русски; у тихого выбора источника — с именем того, что подвёл (план 06).
    public init(_ state: DownloadState, describe: (DownloadFailure) -> String = { $0.messageRU }) {
        switch state {
        case .done: self = .done
        case .failed(let failure): self = .failed(describe(failure))
        case .cancelled: self = .stopped
        default: self = .active(state)
        }
    }

    public var isActive: Bool {
        if case .active = self { true } else { false }
    }
}

/// Итог одного сохранения — для списков (план 16): ожидающий трек закрепляется или получает причину.
public enum SaveOutcome: Equatable, Sendable {
    case saved(trackID: String)
    /// nil — поток очереди кончился без итога («оборвалось»).
    case failed(DownloadFailure?)
    case stopped

    init?(_ state: DownloadState) {
        switch state {
        case .done(let trackID): self = .saved(trackID: trackID)
        case .failed(let failure): self = .failed(failure)
        case .cancelled: self = .stopped
        default: return nil
        }
    }
}

/// Состояние сохранения одного трека. Строка читает только свою запись: ход загрузки одного трека
/// (каждые 128 КБ) не перерисовывает остальные строки.
@MainActor @Observable
public final class SaveEntry: Identifiable {
    public let id: String
    public fileprivate(set) var status: SaveStatus?
    /// Номер попытки: остановка и повтор начинают новую, поздние состояния старой не пишутся.
    @ObservationIgnored fileprivate var attempt = 0

    init(id: String) {
        self.id = id
    }
}

/// Доска сохранений: ⤓ одного трека, «Скачать альбом» / «Скачать всё» группой, «Остановить» трек, группу, всё.
/// Потолок одновременных загрузок держит очередь (DownloadQueue), доска лишь ставит в неё по порядку и показывает ход.
@MainActor @Observable
public final class SaveBoard {
    /// Очередь загрузок, как её видит доска (в приложении — DownloadQueue, в тестах — подделка).
    public struct Downloads: Sendable {
        public var save: @Sendable (Candidate, String?) async -> AsyncStream<DownloadState>
        public var cancel: @Sendable (String) async -> Void
        public var cancelGroup: @Sendable (String) async -> Void
        public var cancelAll: @Sendable () async -> Void
        /// Причина сбоя трека по-русски (план 06: у тихого выбора — с именем источника, который подвёл).
        public var describe: @Sendable (Candidate, DownloadFailure) -> String
        /// «Скачать из другого источника…»: ровно этот кандидат (без тихого выбора и отката); второй — трек, чей звук
        /// заменить (nil — сохранить новым треком), третий — прежний ключ трека для псевдонимов. nil — не умеет.
        public var exact: (@Sendable (Candidate, String?, String?) async -> AsyncStream<DownloadState>)?

        public init(save: @escaping @Sendable (Candidate, String?) async -> AsyncStream<DownloadState>,
                    cancel: @escaping @Sendable (String) async -> Void,
                    cancelGroup: @escaping @Sendable (String) async -> Void,
                    cancelAll: @escaping @Sendable () async -> Void,
                    describe: @escaping @Sendable (Candidate, DownloadFailure) -> String = { $1.messageRU },
                    exact: (@Sendable (Candidate, String?, String?) async -> AsyncStream<DownloadState>)? = nil) {
            self.save = save
            self.cancel = cancel
            self.cancelGroup = cancelGroup
            self.cancelAll = cancelAll
            self.describe = describe
            self.exact = exact
        }

        public static func queue(_ queue: DownloadQueue) -> Downloads {
            Downloads(save: { await queue.save($0, group: $1) },
                      cancel: { await queue.cancel(candidateID: $0) },
                      cancelGroup: { await queue.cancel(group: $0) },
                      cancelAll: { await queue.cancelAll() })
        }

        /// Тихий выбор источника (план 06): ⤓ — из лучшего включённого источника с откатом, «Остановить» — без отката,
        /// причина сбоя — с именем источника, который подвёл.
        public static func router(_ router: SaveRouter) -> Downloads {
            Downloads(save: { await router.states($0, group: $1) },
                      cancel: { await router.cancel(candidateID: $0) },
                      cancelGroup: { await router.cancel(group: $0) },
                      cancelAll: { await router.cancelAll() },
                      describe: { candidate, failure in
                          failure.messageRU(provider: router.failedProvider(of: candidate.id) ?? candidate.provider)
                      },
                      exact: { await router.exact($0, replacing: $1, anchor: $2) })
        }
    }

    /// Ключи треков библиотеки ("<provider>:<id>" = Candidate.id): их не качаем, в строках — ✓.
    public var savedKeys: Set<String> = []
    /// Идущие сохранения в порядке постановки («Моё» → «Загрузки»). Меняется только при входе и выходе,
    /// не на каждом шаге хода.
    public private(set) var active: [Candidate] = []
    /// Итог каждого сохранения (ключ — `Candidate.id`), один раз на попытку: скачан, сбой, остановлен.
    /// Его слушают списки (план 16): ожидающий трек закрепляется или получает причину.
    @ObservationIgnored public var onFinish: (@MainActor (String, SaveOutcome) -> Void)?
    /// Трек сохранён (кандидат, id в библиотеке): после `commitVersion` начинается распознавание видео (план 04).
    @ObservationIgnored public var onSaved: (@MainActor (Candidate, String) -> Void)?

    /// Сохранения перекачки (копия, Яндекс): ключи `Candidate.id`, пока идёт попытка. Метаданные в них главнее
    /// того, что принесла загрузка, — распознавание видео (шторка, автоперезапись) их пропускает.
    @ObservationIgnored private var restored: Set<String> = []

    @ObservationIgnored private let downloads: Downloads
    @ObservationIgnored private var entries: [String: SaveEntry] = [:]
    /// Треки групп («Скачать альбом», «Скачать всё»): по ним «Остановить» группы и её ход.
    @ObservationIgnored private var groups: [String: Set<String>] = [:]

    public init(downloads: Downloads) {
        self.downloads = downloads
    }

    /// Это сохранение — перекачка из копии или Яндекса (ставит `DownloadJobs` до постановки в очередь).
    public func markRestored(_ candidate: Candidate) {
        restored.insert(candidate.id)
    }

    /// Нужно ли распознавание после сохранения (план 04): видео YouTube без альбома, не перекачка из копии/Яндекса.
    /// Песни YouTube Music уже чистые; перекачка принесла свои метаданные (`LibraryStore.settlePending`).
    public func wantsRecognition(_ candidate: Candidate) -> Bool {
        candidate.provider == .youtube && candidate.album == nil && !restored.contains(candidate.id)
    }

    /// Запись трека; одна и та же для id, создаётся при первом обращении.
    public func entry(for id: String) -> SaveEntry {
        if let entry = entries[id] { return entry }
        let entry = SaveEntry(id: id)
        entries[id] = entry
        return entry
    }

    public func status(of candidate: Candidate) -> SaveStatus? {
        entry(for: candidate.id).status
    }

    /// Скачан: уже в библиотеке или только что сохранён (библиотека догонит). Одно правило для всех экранов.
    public func isSaved(_ candidate: Candidate) -> Bool {
        savedKeys.contains(candidate.id) || status(of: candidate) == .done
    }

    public func isActive(_ candidate: Candidate) -> Bool {
        status(of: candidate)?.isActive == true
    }

    /// Идёт ли хоть один трек группы.
    public func isActive(group: String) -> Bool {
        (groups[group] ?? []).contains { entry(for: $0).status?.isActive == true }
    }

    /// ⤓ одного трека: в очереди он встанет перед треками групп. Повторное нажатие, пока идёт, ничего не делает.
    public func save(_ candidate: Candidate) {
        guard let attempt = begin(candidate) else { return }
        let downloads = self.downloads
        Task {
            let stream = await downloads.save(candidate, nil)
            await consume(stream, candidate, attempt: attempt)
        }
    }

    /// Группа (альбом, «Скачать всё»): все сразу «в очереди», в очередь — по порядку. Скачанные и уже идущие
    /// не ставятся (идущие становятся частью группы: «Остановить» группы остановит и их); упавшие и остановленные —
    /// ставятся заново.
    public func saveAll(_ candidates: [Candidate], group: String) {
        var queued: [(Candidate, Int)] = []
        for candidate in candidates where !isSaved(candidate) {
            groups[group, default: []].insert(candidate.id)
            if let attempt = begin(candidate) { queued.append((candidate, attempt)) }
        }
        guard !queued.isEmpty else { return }
        let downloads = self.downloads
        Task {
            for (candidate, attempt) in queued {
                // Остановили, пока очередь ещё ставилась, — не ставим.
                guard entry(for: candidate.id).attempt == attempt else { continue }
                let stream = await downloads.save(candidate, group)
                if entry(for: candidate.id).attempt != attempt { await downloads.cancel(candidate.id) }
                Task { await consume(stream, candidate, attempt: attempt) }
            }
        }
    }

    /// «Скачать из другого источника…»: ровно этот кандидат — без тихого выбора источника и отката. `trackID` — трек,
    /// чей звук он заменяет; nil — сохранить новым треком (ожидающий). Ход — в «Загрузках», как у ⤓, «Остановить» —
    /// тем же `stop`. Распознавание и «Итоги» его не берут (`onSaved` не зовётся): метаданные остаются у трека.
    /// `then` — итог попытки (скачано, сбой, оборвалось), когда бы он ни пришёл — и после закрытия листа; остановку
    /// пользователем он не получает. Уже идёт — ничего.
    public func saveExact(_ candidate: Candidate, replacing trackID: String?, anchor: String?,
                          then: (@MainActor (SaveOutcome) -> Void)? = nil) {
        guard let exact = downloads.exact else {
            let entry = entry(for: candidate.id)
            guard entry.status?.isActive != true else { return }
            entry.attempt += 1
            entry.status = .failed("Эта очередь не умеет качать из выбранного источника")
            then?(.failed(nil))
            return
        }
        guard let attempt = begin(candidate) else { return }
        Task {
            let stream = await exact(candidate, trackID, anchor)
            await consume(stream, candidate, attempt: attempt, notifySaved: false, then: then)
        }
    }

    /// «Остановить» трек: сразу «Остановлено», очередь гасит загрузку (временные файлы — её забота).
    public func stop(_ candidate: Candidate) {
        guard markStopped(candidate.id) else { return }
        let downloads = self.downloads
        Task { await downloads.cancel(candidate.id) }
    }

    /// «Остановить» группу: идущие и ждущие треки группы; уже скачанные остаются.
    public func stop(group: String) {
        let stopped = (groups[group] ?? []).filter { markStopped($0) }
        let downloads = self.downloads
        Task {
            await downloads.cancelGroup(group)
            // Треки, начатые не этой группой (одиночный ⤓ раньше), очередь знает под их ключом.
            for id in stopped { await downloads.cancel(id) }
        }
    }

    public func stopAll() {
        for candidate in active { markStopped(candidate.id) }
        let downloads = self.downloads
        Task { await downloads.cancelAll() }
    }

    /// Трек удалён из библиотеки: прошлое «готово» больше не правда.
    public func forget(_ id: String) {
        let entry = entry(for: id)
        entry.attempt += 1
        entry.status = nil
        active.removeAll { $0.id == id }
    }

    // MARK: - Внутреннее

    /// Новая попытка: «в очереди», в список идущих. Уже идёт — nil.
    private func begin(_ candidate: Candidate) -> Int? {
        let entry = entry(for: candidate.id)
        guard entry.status?.isActive != true else { return nil }
        entry.attempt += 1
        entry.status = .active(.queued)
        active.append(candidate)
        return entry.attempt
    }

    @discardableResult
    private func markStopped(_ id: String) -> Bool {
        let entry = entry(for: id)
        guard entry.status?.isActive == true else { return false }
        entry.attempt += 1
        entry.status = .stopped
        restored.remove(id)
        active.removeAll { $0.id == id }
        onFinish?(id, .stopped)
        return true
    }

    /// Состояния очереди → строка; поток кончился без итога — «оборвалось», строка не «качается» вечно.
    /// notifySaved — звать ли `onSaved` (распознавание, «Итоги»); then — итог попытки тому, кто её начал.
    private func consume(_ stream: AsyncStream<DownloadState>, _ candidate: Candidate, attempt: Int,
                         notifySaved: Bool = true, then: (@MainActor (SaveOutcome) -> Void)? = nil) async {
        let entry = entry(for: candidate.id)
        var last: DownloadState = .queued
        for await state in stream {
            guard entry.attempt == attempt else { return }
            last = state
            apply(SaveStatus(state) { downloads.describe(candidate, $0) }, to: entry)
            if let outcome = SaveOutcome(state) {
                onFinish?(candidate.id, outcome)
                then?(outcome)
            }
            if notifySaved, case .done(let trackID) = state { onSaved?(candidate, trackID) }
        }
        if entry.attempt == attempt { restored.remove(candidate.id) }
        guard entry.attempt == attempt, last.isActive else { return }
        apply(.failed(SaveStatus.interruptedMessage), to: entry)
        onFinish?(candidate.id, .failed(nil))
        then?(.failed(nil))
    }

    private func apply(_ status: SaveStatus, to entry: SaveEntry) {
        entry.status = status
        if !status.isActive { active.removeAll { $0.id == entry.id } }
    }
}

/// Слушать без сохранения: поток добывается 5–7 с; побеждает последнее нажатие, прошлое отменяется.
/// Ссылка из кэша, которая не заиграла (403 после смены IP, срок вышел), забывается и добывается заново — один раз.
@MainActor @Observable
public final class Listening {
    /// Строка, для которой сейчас добывается поток: спиннер на ней, «Загружаю…» в мини-плеере.
    public private(set) var pending: Candidate?
    /// Кандидат, который включён потоком: из него «Сохранить» на «Сейчас играет».
    public private(set) var current: Candidate?
    /// Почему не включился поток — по строкам; следующее нажатие убирает старые причины.
    public private(set) var errors: [String: String] = [:]

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let resolve: @Sendable (Candidate) async throws -> PlayableStream
    @ObservationIgnored private let forget: @Sendable (Candidate) -> Void
    @ObservationIgnored private let play: @MainActor (Candidate, PlayableStream) async -> Bool
    @ObservationIgnored private let stored: @MainActor (Candidate) -> (@MainActor () async -> Bool)?

    /// - resolve: добыть ссылку потока (может прийти из кэша — `PlayableStream.fromCache`);
    /// - forget: забыть ссылку кандидата в кэше;
    /// - play: включить поток; `true` — заиграл, `false` — плеер не смог;
    /// - stored: план 19 — файл строки целиком в хранилище байтов: как включить его оттуда (без resolve, без сети);
    ///   nil — целиком не лежит или играть его нечем, строка идёт обычным путём.
    public init(resolve: @escaping @Sendable (Candidate) async throws -> PlayableStream,
                forget: @escaping @Sendable (Candidate) -> Void = { _ in },
                play: @escaping @MainActor (Candidate, PlayableStream) async -> Bool,
                stored: @escaping @MainActor (Candidate) -> (@MainActor () async -> Bool)? = { _ in nil }) {
        self.resolve = resolve
        self.forget = forget
        self.play = play
        self.stored = stored
    }

    public func error(for candidate: Candidate) -> String? {
        errors[candidate.id]
    }

    /// Нажатие на строку: добыть поток и включить. Второе нажатие на ту же строку, пока добывается, ничего не делает.
    public func listen(_ candidate: Candidate) {
        if pending?.id == candidate.id { return }
        cancel()
        errors = [:]
        pending = candidate
        let resolve = self.resolve
        let forget = self.forget
        let playStored = stored(candidate)
        task = Task {
            do {
                // План 19: файл строки целиком в хранилище (дослушан, скачан радио наперёд) — играет оттуда, офлайн
                // тоже. Не заиграл (запись битая) — обычный путь: resolve, а без сети — честная причина.
                if let playStored {
                    current = candidate
                    let played = await playStored()
                    try Task.checkCancellation()
                    if played {
                        pending = nil
                        return
                    }
                }
                let stream = try await resolve(candidate)
                try Task.checkCancellation()
                current = candidate
                pending = nil
                guard await !play(candidate, stream), stream.fromCache else { return }
                forget(candidate)
                let fresh = try await resolve(candidate)
                try Task.checkCancellation()
                _ = await play(candidate, fresh)
            } catch {
                // Отмена — это выбор другой строки или трека библиотеки, а не ошибка.
                guard !Task.isCancelled, !SearchModel.isCancellation(error) else { return }
                pending = nil
                errors[candidate.id] = Self.describe(error)
            }
        }
    }

    /// Новый текст в поиске — новые строки: прежние причины «не включился» больше не про сейчас.
    public func clearErrors() {
        if !errors.isEmpty { errors = [:] }
    }

    /// Выбрали трек библиотеки или другое: недобытый поток не должен перебить выбор.
    public func cancel() {
        task?.cancel()
        task = nil
        pending = nil
    }

    /// Те же слова, что у сохранения (сеть/VPN, защита YouTube, нет дорожки).
    public nonisolated static func describe(_ error: Error) -> String {
        ErrorText.stream(error)
    }
}
