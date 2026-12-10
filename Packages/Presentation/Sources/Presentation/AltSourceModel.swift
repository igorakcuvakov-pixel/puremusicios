import Foundation
import Observation
import Core
import Downloader
import Library
import Sourcing

/// Трек библиотеки, которому ищут другой источник: скачанный (звук заменяется) или ожидающий (качается выбранное).
public enum AltSubject: Equatable, Sendable, Identifiable {
    case saved(LibraryTrack)
    case pending(PendingTrack)

    /// Для листа: скачанный — по id трека, ожидающий — по ключу источника.
    public var id: String {
        switch self {
        case .saved(let track): track.id
        case .pending(let pending): "pending:" + pending.sourceKey
        }
    }

    /// id строки `track`.
    public var trackID: String? {
        switch self {
        case .saved(let track): track.id
        case .pending: nil
        }
    }

    public var title: String {
        switch self {
        case .saved(let track): track.title
        case .pending(let pending): pending.title
        }
    }

    public var artist: String? {
        switch self {
        case .saved(let track): track.artistName
        case .pending(let pending): pending.artistName
        }
    }

    /// Ключ текущего источника («yandex:123»).
    public var sourceKey: String {
        switch self {
        case .saved(let track): track.sourceKey
        case .pending(let pending): pending.sourceKey
        }
    }

    public var provider: Provider {
        switch self {
        case .saved(let track): track.provider
        case .pending(let pending): pending.provider
        }
    }

    /// Длительность, с; у ожидающего без длительности — nil.
    public var durationSeconds: Int? {
        switch self {
        case .saved(let track): Int((Double(track.durationMs) / 1_000).rounded())
        case .pending(let pending): pending.durationMs > 0 ? Int((Double(pending.durationMs) / 1_000).rounded()) : nil
        }
    }

    public var target: AltTarget {
        AltTarget(title: title, artist: artist, durationSeconds: durationSeconds, currentKey: sourceKey)
    }

    /// Строка, под видом которой качается выбранный кандидат: название, исполнитель, альбом и обложка — трека
    /// (их увидит строка «Загрузок» и, у ожидающего, новый трек); источник, id и длительность — кандидата.
    public var display: Candidate {
        switch self {
        case .saved(let track):
            Candidate(provider: track.provider, providerID: track.providerID, title: track.title,
                      artist: track.artistName, album: track.albumTitle, durationSeconds: durationSeconds,
                      thumbnailURL: nil, artists: track.artists)
        case .pending(let pending):
            pending.candidate
        }
    }
}

/// Лист «Скачать из другого источника…» (решение пользователя 2026-12-08: заменить цензурную версию из Яндекса):
/// поиск того же трека у всех источников (`AltSourceSearch`), строка «сейчас», ручной запрос, «Скачать этот».
/// Скачанный трек получает звук выбранного источника (`SaveBoard.saveExact` → `DownloadQueue.replace`): лайк,
/// плейлисты, журнал, текст, обложка и дата добавления остаются; не вышло — трек как был, причина по-русски.
/// Ожидающий — его загрузка останавливается, качается выбранное, и ожидающий закрепляется за ним (`settle`).
@MainActor @Observable
public final class AltSourceModel {
    public enum Phase: Equatable {
        case idle
        case searching
        case done
        case failed(String)
    }

    public let subject: AltSubject
    public let target: AltTarget
    /// Запрос поиска; по умолчанию — «исполнитель название» без пометок цензуры.
    public var query: String
    public private(set) var phase: Phase = .idle
    /// Строка текущего источника, если поиск её нашёл (её пометка цензуры).
    public private(set) var current: AltCandidate?
    public private(set) var rows: [AltCandidate] = []
    /// Кто не ответил: «SoundCloud не отвечает — проверь сеть».
    public private(set) var failures: [String] = []
    /// Кого не спрашивали: «Не искал: Jamendo — выключен в Настройках или без ключа/входа».
    public private(set) var skippedNote: String?
    /// Почему «Скачать этот» не начался (версия уже отдельным треком).
    public private(set) var refusal: String?
    /// Кандидат (ключ), который выбрали последним: его ход — `status(of:)`.
    public private(set) var chosenID: String?
    /// Итог выбранного, когда он пришёл: «Готово — теперь звук из SoundCloud» или причина сбоя.
    public private(set) var outcome: String?
    /// Итог — удача (зелёным) или сбой (красным).
    public private(set) var succeeded = false

    @ObservationIgnored private let board: SaveBoard
    @ObservationIgnored private let searchWith: @Sendable (String, AltTarget) async throws -> AltResults
    @ObservationIgnored private let existing: @Sendable (Candidate) async -> String?
    @ObservationIgnored private let stopPending: @MainActor (PendingTrack) -> Void
    @ObservationIgnored private let settle: @Sendable (PendingTrack, String) async -> String?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    /// search — `AltSourceSearch.search`; existing — id трека библиотеки с ключом кандидата (nil — нет такого);
    /// stopPending — остановить загрузку ожидающего; settle — закрепить ожидающий за скачанным треком (nil — вышло,
    /// иначе причина по-русски).
    public init(subject: AltSubject, board: SaveBoard,
                search: @escaping @Sendable (String, AltTarget) async throws -> AltResults,
                existing: @escaping @Sendable (Candidate) async -> String?,
                stopPending: @escaping @MainActor (PendingTrack) -> Void = { _ in },
                settle: @escaping @Sendable (PendingTrack, String) async -> String? = { _, _ in nil }) {
        self.subject = subject
        self.target = subject.target
        self.query = subject.target.query
        self.board = board
        self.searchWith = search
        self.existing = existing
        self.stopPending = stopPending
        self.settle = settle
    }

    // MARK: - Поиск

    /// Искать по `query`; прошлый поиск гасится, его поздний ответ не пишется.
    public func search() {
        searchTask?.cancel()
        generation += 1
        let generation = self.generation
        let query = self.query
        let target = self.target
        let searchWith = self.searchWith
        phase = .searching
        searchTask = Task {
            do {
                let results = try await searchWith(query, target)
                guard generation == self.generation, !Task.isCancelled else { return }
                current = results.current
                rows = results.rows
                failures = results.failures.map(Self.failureLine)
                skippedNote = results.skipped.isEmpty ? nil
                    : "Не искал: \(results.skipped.map(\.displayName).joined(separator: ", ")) — выключено в Настройках, "
                        + "нет ключа или входа"
                phase = .done
            } catch {
                guard generation == self.generation, !(error is CancellationError) else { return }
                rows = []
                current = nil
                phase = .failed(ErrorText.describe(error, failed: "Поиск не вышел"))
            }
        }
    }

    /// Ждать текущий поиск (тесты).
    public func waitForSearch() async {
        await searchTask?.value
    }

    /// Причина по-русски с именем источника: тексты источников его уже называют («SoundCloud не отвечает — проверь
    /// сеть», «YouTube не отвечает…»), остальным («Нет сети») оно дописывается спереди.
    nonisolated static func failureLine(_ failure: AltSourceFailure) -> String {
        let text = ErrorText.stream(failure.error)
        let name = failure.provider.displayName
        let named = text.contains(name) || (failure.provider == .youtube && text.contains("YouTube"))
            || (failure.provider == .yandex && text.contains("Яндекс"))
        return named ? text : "\(name): \(text)"
    }

    // MARK: - Скачать этот

    /// Идёт ли скачивание выбранного: остальные «Скачать этот» ждут.
    public var isBusy: Bool {
        guard let chosenID else { return false }
        return board.entry(for: chosenID).status?.isActive == true
    }

    /// Ход строки: в очереди, качается, упаковывается, готово, сбой, остановлено; nil — не выбирали.
    public func status(of row: AltCandidate) -> SaveStatus? {
        board.entry(for: row.id).status
    }

    /// Можно ли «Скачать этот»: файл у источника есть, это не текущий источник, ничего другого не качается.
    public func canDownload(_ row: AltCandidate) -> Bool {
        row.canSave && !row.isCurrent && !isBusy && status(of: row)?.isActive != true
    }

    /// «Скачать этот»: проверка, что версия не лежит отдельным треком, — и в очередь «Загрузок».
    public func download(_ row: AltCandidate) async {
        guard canDownload(row) else { return }
        refusal = nil
        outcome = nil
        succeeded = false
        let candidate = SourcePicker.saving(row.offer, as: subject.display).candidate
        if let other = await existing(candidate), other != subject.trackID {
            refusal = "Эта версия уже есть в библиотеке отдельным треком — удали её или выбери другую"
            return
        }
        chosenID = candidate.id
        let name = candidate.provider.displayName
        switch subject {
        case .saved(let track):
            board.saveExact(candidate, replacing: track.id, anchor: nil) { [weak self] result in
                self?.finished(result, provider: name)
            }
        case .pending(let pending):
            stopPending(pending)
            let settle = self.settle
            board.saveExact(candidate, replacing: nil, anchor: pending.sourceKey) { [weak self] result in
                guard case .saved(let trackID) = result else {
                    self?.finished(result, provider: name)
                    return
                }
                Task { @MainActor [weak self] in
                    if let problem = await settle(pending, trackID) {
                        self?.succeeded = false
                        self?.outcome = problem
                    } else {
                        self?.finished(result, provider: name)
                    }
                }
            }
        }
    }

    /// «Остановить» выбранного.
    public func stop(_ row: AltCandidate) {
        board.stop(row.candidate)
    }

    private func finished(_ result: SaveOutcome, provider: String) {
        switch result {
        case .saved:
            succeeded = true
            outcome = "Готово — теперь звук из источника «\(provider)»"
        case .failed:
            succeeded = false
            outcome = chosenID.flatMap { board.entry(for: $0).status }.flatMap {
                if case .failed(let reason) = $0 { "Не вышло, трек как был: \(reason)" } else { nil }
            } ?? "Не вышло, трек как был: \(SaveStatus.interruptedMessage)"
        case .stopped: outcome = nil
        }
    }

    // MARK: - Подписи

    /// «+0:03», «−0:12», «±0:00».
    public nonisolated static func deltaText(_ seconds: Int) -> String {
        let sign = seconds > 0 ? "+" : seconds < 0 ? "−" : "±"
        let value = abs(seconds)
        return "\(sign)\(value / 60):\(String(format: "%02d", value % 60))"
    }

    /// «YouTube Music · Opus ≈ 137 · 3:33 (+0:03)»; качество неизвестно — без него, нельзя скачать — «только слушать».
    public nonisolated static func details(_ row: AltCandidate) -> String {
        var parts = [row.offer.provider.displayName]
        if let quality = row.offer.saveQuality {
            parts.append(quality.label)
        } else {
            parts.append("только слушать")
        }
        if let seconds = row.candidate.durationSeconds {
            parts.append(Formatting.duration(seconds) + (row.durationDelta.map { " (\(deltaText($0)))" } ?? ""))
        }
        return parts.joined(separator: " · ")
    }

    /// Исполнитель строки; у SoundCloud без исполнителя — кто залил.
    public nonisolated static func artist(_ row: AltCandidate) -> String {
        row.candidate.artist ?? row.offer.uploader ?? "Неизвестный исполнитель"
    }

    /// Строка «Сейчас»: «Яндекс Музыка · Opus 160 · 3:30»; ожидающий — «… · ещё не скачан · …».
    public var currentDetails: String {
        var parts = [subject.provider.displayName]
        switch subject {
        case .saved(let track): parts.append("\(Formatting.codecName(track.codec)) \(track.kbps)")
        case .pending: parts.append("ещё не скачан")
        }
        if let seconds = subject.durationSeconds {
            parts.append(Formatting.duration(seconds))
        }
        return parts.joined(separator: " · ")
    }

    /// Пометка «сейчас»: найденная строка текущего источника, иначе — по названию трека.
    public var currentBadge: CensorBadge? {
        current?.badge ?? CensorMarks.badge(title: subject.title, mark: nil)
    }
}
