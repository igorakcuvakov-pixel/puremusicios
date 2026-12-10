import Foundation
import Observation
import Library
import Shazam
import Sourcing

/// «Распознать» в «Поиске»: микрофон → попытки 4/8/12 с (`ListeningRun`) → карточка песни → её строка YouTube Music
/// («Слушать», «Сохранить»). Узнанное пишется в «Распознанное» (схема v14). На время записи приложение ставит свою
/// музыку на паузу и переводит аудиосессию в запись (`begin`), после — возвращает как было (`end`): ровно один раз на
/// каждое «Распознать», что бы ни случилось — совпадение, ошибка, отмена.
@MainActor @Observable
public final class ShazamModel {
    public enum Phase: Equatable {
        case idle
        /// Микрофон слушает; `heardSeconds`, `attempt` — ход.
        case listening
        case result(Result)
        /// Причина по-русски («Не узнал — попробуй ближе к звуку», «Нет сети», …).
        case failed(String)
    }

    public struct Result: Equatable, Identifiable {
        public var song: RecognizedSong
        public var lookup: Lookup
        public var id: Int64 { song.id }
    }

    /// Строка YouTube Music для узнанной песни.
    public enum Lookup: Equatable {
        case searching
        case found(Candidate)
        /// Поиск ответил, но этой песни среди песен нет.
        case notFound
        case failed(String)
    }

    public struct Dependencies: Sendable {
        /// Разрешение на микрофон: спросить, если ещё не спрашивали. true — можно.
        public var permission: @Sendable () async -> Bool
        /// Пауза своей музыки и аудиосессия в запись.
        public var begin: @MainActor @Sendable () async throws -> Void
        /// Сессия и музыка — как были до `begin`.
        public var end: @MainActor @Sendable () async -> Void
        /// Запись: 16 кГц моно кусками, сама кончается на maxSeconds.
        public var capture: @Sendable (_ maxSeconds: Double) throws -> AsyncThrowingStream<[Int16], Error>
        public var stopCapture: @Sendable () -> Void
        /// Уровень входа 0…1 — для анимации (читается часто, без наблюдения).
        public var level: @Sendable () -> Float
        public var recognize: @Sendable (ShazamSignature) async throws -> ShazamOutcome
        /// Песни YouTube Music по запросу; nil — YouTube выключен в «Источниках».
        public var searchSongs: @Sendable (_ query: String) async throws -> [Candidate]?
        /// Обложка из открытых каталогов, если у сервиса распознавания её не было.
        public var findCover: @Sendable (_ title: String, _ artist: String) async -> URL?
        public var sign: @Sendable ([Int16]) async -> ShazamSignature

        public init(permission: @escaping @Sendable () async -> Bool,
                    begin: @escaping @MainActor @Sendable () async throws -> Void,
                    end: @escaping @MainActor @Sendable () async -> Void,
                    capture: @escaping @Sendable (Double) throws -> AsyncThrowingStream<[Int16], Error>,
                    stopCapture: @escaping @Sendable () -> Void,
                    level: @escaping @Sendable () -> Float,
                    recognize: @escaping @Sendable (ShazamSignature) async throws -> ShazamOutcome,
                    searchSongs: @escaping @Sendable (String) async throws -> [Candidate]?,
                    findCover: @escaping @Sendable (String, String) async -> URL?,
                    sign: @escaping @Sendable ([Int16]) async -> ShazamSignature = ListeningRun.signDetached) {
            self.permission = permission
            self.begin = begin
            self.end = end
            self.capture = capture
            self.stopCapture = stopCapture
            self.level = level
            self.recognize = recognize
            self.searchSongs = searchSongs
            self.findCover = findCover
            self.sign = sign
        }
    }

    public private(set) var phase: Phase = .idle
    /// Сколько секунд звука набрано (0…12).
    public private(set) var heardSeconds: Double = 0
    /// Номер идущей попытки (0 — ещё не спрашивали).
    public private(set) var attempt = 0
    /// Последняя ошибка — нет разрешения на микрофон: экран предлагает «Открыть Настройки».
    public private(set) var micDenied = false
    /// «Распознанное», свежее сверху.
    public private(set) var history: [RecognizedSong] = []
    /// Почему «Распознанное» не читается или не пишется.
    public private(set) var historyError: String?
    /// Лист «Распознанное» открыт (из «Поиска»): карточка из него закрывается обратно в список.
    public var showsHistory = false

    public let schedule: AttemptSchedule
    @ObservationIgnored let dependencies: Dependencies
    @ObservationIgnored let store: LibraryStore
    @ObservationIgnored private var session: Task<Void, Never>?
    /// Номер текущего «Распознать»: итог прошлого (отменённого) не трогает экран нового.
    @ObservationIgnored private var sessionID = 0
    @ObservationIgnored private var lookupTask: Task<Void, Never>?
    @ObservationIgnored private var coverTask: Task<Void, Never>?

    public init(store: LibraryStore, dependencies: Dependencies, schedule: AttemptSchedule = .standard) {
        self.store = store
        self.dependencies = dependencies
        self.schedule = schedule
    }

    /// Уровень входа сейчас (0…1).
    public var level: Float { dependencies.level() }

    /// Идёт запись или ещё возвращается звук после неё.
    public var isBusy: Bool { session != nil }

    // MARK: - Распознать

    /// Начать слушать. Уже слушает — ничего. Прошлое «Распознать» ещё возвращает звук (только что отменили) — новое
    /// начнётся сразу после него.
    public func start() {
        if phase == .listening, session != nil { return }
        phase = .listening
        heardSeconds = 0
        attempt = 0
        micDenied = false
        let dependencies = self.dependencies
        let schedule = self.schedule
        let previous = session
        sessionID += 1
        let id = sessionID
        session = Task { [weak self] in
            await previous?.value
            let outcome: Swift.Result<ShazamMatch, Error>
            if Task.isCancelled {
                outcome = .failure(CancellationError())
            } else if await dependencies.permission() {
                // `end` — только если `begin` вызывали (даже если он упал на полдороге: вернёт, что успел тронуть).
                var began = false
                do {
                    try Task.checkCancellation()
                    began = true
                    try await dependencies.begin()
                    let chunks = try dependencies.capture(schedule.maxSeconds)
                    let run = ListeningRun(schedule: schedule, sign: dependencies.sign, recognize: dependencies.recognize)
                    outcome = .success(try await run.run(chunks) { event in
                        Task { @MainActor in self?.note(event, session: id) }
                    })
                } catch {
                    outcome = .failure(error)
                }
                if began {
                    dependencies.stopCapture()
                    await dependencies.end()
                }
            } else {
                outcome = .failure(ShazamError.micDenied)
            }
            await self?.finish(outcome, session: id)
        }
    }

    /// «Отмена»: запись стоп, звук возвращается, лист закрывается сразу.
    public func cancel() {
        session?.cancel()
        if phase == .listening { phase = .idle }
    }

    /// Закрыть карточку или ошибку. Поиск строки и обложки доживают: найденное запишется в «Распознанное».
    public func dismiss() {
        if phase == .listening {
            cancel()
            return
        }
        phase = .idle
    }

    /// Дождаться конца записи и возврата звука (тесты; повторный старт ждёт сам).
    public func settle() async {
        await session?.value
    }

    private func note(_ event: ListeningRun.Event, session id: Int) {
        guard id == sessionID, phase == .listening else { return }
        switch event {
        case .captured(let seconds): heardSeconds = seconds
        case .attempt(let n, _): attempt = n
        case .missed: break
        }
    }

    private func finish(_ outcome: Swift.Result<ShazamMatch, Error>, session id: Int) async {
        guard id == sessionID else { return }
        defer { if id == sessionID { session = nil } }
        switch outcome {
        case .success(let match):
            guard phase == .listening else { return }               // отменили, пока шёл последний ответ
            let song = await record(match)
            guard id == sessionID, phase == .listening else { return }
            present(song)
        case .failure(let error):
            guard phase == .listening else { return }
            if error is CancellationError {
                phase = .idle
                return
            }
            let reason = (error as? ShazamError) ?? .micFailed("\(error)")
            micDenied = reason == .micDenied
            phase = .failed(reason.message)
        }
    }

    /// В «Распознанное»; база не записала — карточка всё равно показывается (id 0), причина — в historyError.
    private func record(_ match: ShazamMatch) async -> RecognizedSong {
        let new = NewRecognizedSong(title: match.title, artist: match.artist, album: match.album,
                                    coverURL: match.coverURL, isrc: match.isrc, appleMusicURL: match.appleMusicURL,
                                    shazamKey: match.key)
        let store = self.store
        do {
            let song = try await Task.detached(priority: .userInitiated) { try store.addRecognized(new) }.value
            historyError = nil
            return song
        } catch {
            historyError = ErrorText.describe(error, failed: "Не записалось в «Распознанное»")
            return RecognizedSong(id: 0, recognizedAt: .now, title: new.title, artist: new.artist, album: new.album,
                                  coverURL: new.coverURL, isrc: new.isrc, appleMusicURL: new.appleMusicURL,
                                  shazamKey: new.shazamKey)
        }
    }

    // MARK: - Карточка

    /// Карточка песни из «Распознанного» (пока микрофон слушает — нет): строка YouTube Music ищется заново,
    /// обложка — в открытых каталогах, если её нет.
    public func show(_ song: RecognizedSong) {
        guard phase != .listening else { return }
        present(song)
    }

    private func present(_ song: RecognizedSong) {
        phase = .result(Result(song: song, lookup: .searching))
        lookUp(song)
        if song.coverURL == nil { findCover(for: song) }
    }

    private func lookUp(_ song: RecognizedSong) {
        lookupTask?.cancel()
        let dependencies = self.dependencies
        let store = self.store
        lookupTask = Task { [weak self] in
            let lookup: Lookup
            do {
                let query = [song.artist, song.title].filter { !$0.isEmpty }.joined(separator: " ")
                if let songs = try await dependencies.searchSongs(query) {
                    lookup = Self.bestTrack(title: song.title, artist: song.artist, among: songs)
                        .map(Lookup.found) ?? .notFound
                } else {
                    lookup = .failed("YouTube Music выключен в «Источниках»")
                }
            } catch is CancellationError {
                return
            } catch {
                lookup = .failed(ErrorText.describe(error, failed: "Не нашёл на YouTube Music"))
            }
            guard !Task.isCancelled else { return }
            if let self, case .result(var result) = self.phase, result.id == song.id {
                result.lookup = lookup
                self.phase = .result(result)
            }
            let itemID: String? = if case .found(let candidate) = lookup { candidate.id } else { nil }
            guard song.id != 0, itemID != song.itemID else { return }
            if case .failed = lookup { return }                         // сеть — не повод стирать найденное раньше
            try? await Task.detached(priority: .utility) { try store.setRecognizedItem(id: song.id, itemID: itemID) }.value
        }
    }

    private func findCover(for song: RecognizedSong) {
        coverTask?.cancel()
        let dependencies = self.dependencies
        let store = self.store
        coverTask = Task { [weak self] in
            guard let url = await dependencies.findCover(song.title, song.artist), !Task.isCancelled else { return }
            if let self, case .result(var result) = self.phase, result.id == song.id {
                result.song.coverURL = url
                self.phase = .result(result)
            }
            guard song.id != 0 else { return }
            try? await Task.detached(priority: .utility) { try store.setRecognizedCover(id: song.id, url: url) }.value
        }
    }

    // MARK: - «Распознанное»

    /// Подписка на историю: сбой — причина, повтор через RetryingObservation.
    public func observeHistory() async {
        let store = self.store
        await RetryingObservation.run({ store.observeRecognized() },
                                      onValue: { [weak self] songs in self?.history = songs },
                                      onError: { [weak self] error in
                                          self?.historyError = error.map {
                                              ErrorText.describe($0, failed: "«Распознанное» не читается")
                                          }
                                      })
    }

    public func delete(_ song: RecognizedSong) {
        history.removeAll { $0.id == song.id }
        let store = self.store
        Task {
            do {
                try await Task.detached(priority: .userInitiated) { try store.deleteRecognized(id: song.id) }.value
            } catch {
                historyError = ErrorText.describe(error, failed: "Не удалилось")
            }
        }
    }

    // MARK: - Строка YouTube Music

    /// Песня из выдачи YouTube Music для узнанной: то же название (без пометок «feat.», «Remaster», «Radio Edit») и
    /// общий исполнитель. Нет точного — название, которое начинается с нужного (или наоборот), с тем же исполнителем.
    /// При равенстве — порядок выдачи. Никто не подошёл — nil: лучше «не нашёл», чем чужая песня.
    public nonisolated static func bestTrack(title: String, artist: String, among songs: [Candidate]) -> Candidate? {
        let wanted = normalizedTitle(title)
        let names = artistNames(artist)
        guard !wanted.isEmpty, !names.isEmpty else { return nil }
        let sameArtist = songs.filter { song in
            let theirs = artistNames(song.artist ?? "").union(song.artists.flatMap { artistNames($0.name) })
            return !theirs.isDisjoint(with: names)
        }
        if let exact = sameArtist.first(where: { normalizedTitle($0.title) == wanted }) { return exact }
        return sameArtist.first { song in
            let theirs = normalizedTitle(song.title)
            return !theirs.isEmpty && (theirs.hasPrefix(wanted + " ") || wanted.hasPrefix(theirs + " "))
        }
    }

    /// Та же песня (обложка из каталогов): название без пометок совпадает или одно начинается с другого, и есть общий
    /// исполнитель.
    public nonisolated static func isSameSong(title: String, artist: String, as other: String, by otherArtist: String) -> Bool {
        let wanted = normalizedTitle(title)
        let theirs = normalizedTitle(other)
        guard !wanted.isEmpty, !theirs.isEmpty, !artistNames(artist).isDisjoint(with: artistNames(otherArtist)) else {
            return false
        }
        return wanted == theirs || theirs.hasPrefix(wanted + " ") || wanted.hasPrefix(theirs + " ")
    }

    /// Нижний регистр, ё → е; скобки с пометками записи, а не другой версии (feat./ft./with, remaster, radio edit,
    /// explicit, from …) и хвост « - … Remaster» убираются; знаки — пробелы.
    nonisolated static func normalizedTitle(_ title: String) -> String {
        var text = title.lowercased().replacingOccurrences(of: "ё", with: "е")
        text = text.replacing(
            #/\s*[\(\[][^\)\]]*\b(feat|ft|featuring|with|remaster|remastered|ремастер|radio edit|explicit|clean|from|из)\b[^\)\]]*[\)\]]/#,
            with: "")
        text = text.replacing(#/\s+[-–—]\s+[^-–—]*(remaster|ремастер|radio edit).*$/#, with: "")
        text = text.replacing(#/\s+(feat|ft)\.?\s.*$/#, with: "")
        return text.split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    /// Имена исполнителей: строка целиком и по разделителям («A & B», «A, B», «A feat. B», «A x B», «A и B»).
    nonisolated static func artistNames(_ artist: String) -> Set<String> {
        var parts = [artist.lowercased().replacingOccurrences(of: "ё", with: "е")]
        for separator in [" & ", ", ", " и ", " and ", " feat. ", " feat ", " ft. ", " x ", " with ", " vs. ", " / "] {
            parts = parts.flatMap { $0.components(separatedBy: separator) }
        }
        let whole = artist.lowercased().replacingOccurrences(of: "ё", with: "е")
        return Set((parts + [whole]).map { $0.split { !$0.isLetter && !$0.isNumber }.joined(separator: " ") }
            .filter { !$0.isEmpty })
    }
}
