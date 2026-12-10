import Foundation
import Synchronization
import Testing
import Core
import Library
import Recognizer
@testable import Presentation

/// Подделка сети и библиотеки для доски распознаваний: журнал вызовов, ответы каталога по названию.
final class FakeRecognition: Sendable {
    struct Applied: Equatable, Sendable {
        var trackID: String
        var edit: MetadataEdit
        var coverSHA: String?
        var coverSource: CoverSource?
    }

    private struct State {
        var lookups: [String] = []
        var answers: [String: Lookup] = [:]
        var failingDownloads: [URL: Error] = [:]
        var applied: [Applied] = []
        var covers: [(CoverRecord, CoverScope)] = []
        var needsReview: [String] = []
        var reviewed: [String] = []
        var pending: [LibraryTrack] = []
        var frames: [VideoFrameCover] = []
        var gate: AsyncStream<Void>?
    }

    private let state = Mutex(State())
    private let gateContinuation: AsyncStream<Void>.Continuation?

    /// held — первый поиск ждёт `release()`.
    init(held: Bool = false) {
        if held {
            let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
            state.withLock { $0.gate = stream }
            gateContinuation = continuation
        } else {
            gateContinuation = nil
        }
    }

    func release() { gateContinuation?.finish() }

    func answer(_ title: String, _ lookup: Lookup) { state.withLock { $0.answers[title] = lookup } }
    func failDownload(_ url: URL, _ error: Error) { state.withLock { $0.failingDownloads[url] = error } }
    func setPending(_ tracks: [LibraryTrack]) { state.withLock { $0.pending = tracks } }
    func setFrames(_ frames: [VideoFrameCover]) { state.withLock { $0.frames = frames } }

    var lookups: [String] { state.withLock { $0.lookups } }
    var applied: [Applied] { state.withLock { $0.applied } }
    var covers: [(CoverRecord, CoverScope)] { state.withLock { $0.covers } }
    var needsReview: [String] { state.withLock { $0.needsReview } }
    var reviewed: [String] { state.withLock { $0.reviewed } }

    var dependencies: RecognitionBoard.Dependencies {
        RecognitionBoard.Dependencies(
            lookup: { [self] title, _, _ in
                let gate = state.withLock { s -> AsyncStream<Void>? in
                    s.lookups.append(title)
                    defer { s.gate = nil }
                    return s.gate
                }
                if let gate { for await _ in gate {} }
                return state.withLock { $0.answers[title] } ?? Lookup(candidates: [], failures: [:])
            },
            download: { [self] url in
                if let error = state.withLock({ $0.failingDownloads[url] }) { throw error }
                return Data(url.absoluteString.utf8)
            },
            ingest: { data, source in
                let sha = String(decoding: data, as: UTF8.self).split(separator: "/").last.map(String.init) ?? "?"
                return CoverRecord(sha256: sha, source: source, width: 1_200, height: 1_200, tintHex: "#000000")
            },
            apply: { [self] id, edit, cover in
                state.withLock {
                    $0.applied.append(Applied(trackID: id, edit: edit, coverSHA: cover?.sha256, coverSource: cover?.source))
                }
            },
            setCover: { [self] cover, scope in state.withLock { $0.covers.append((cover, scope)) } },
            needsReview: { [self] id in state.withLock { $0.needsReview.append(id) } },
            reviewed: { [self] id in state.withLock { $0.reviewed.append(id) } },
            pendingReview: { [self] in state.withLock { $0.pending } },
            videoFrames: { [self] in state.withLock { $0.frames } })
    }
}

extension MetaCandidate {
    static func kino(_ source: CoverSource = .itunes, seconds: Int? = 225, cover: String? = "art-itunes") -> MetaCandidate {
        MetaCandidate(source: source, title: "Звезда по имени Солнце", artist: "Кино", album: "Звезда по имени Солнце",
                      year: 1989, durationSeconds: seconds,
                      coverURL: cover.map { URL(string: "https://img.test/\($0)")! })
    }
}

@MainActor
struct RecognitionBoardTests {
    static let raw = "КИНО – Звезда по имени Солнце (Official Video) [HD 1080p]"
    static let title = "Звезда по имени Солнце"
    static let cleaned = MetadataEdit(title: title, artistName: "КИНО", albumTitle: nil, year: nil)
    static let kinoEdit = MetadataEdit(title: title, artistName: "Кино", albumTitle: title, year: 1989)

    static func recognizeKino(_ board: RecognitionBoard, id: String = "t1", seconds: Int? = 225) {
        board.recognize(trackID: id, rawTitle: raw, channel: "KINO official", seconds: seconds)
    }

    @Test func confidentMatchIsAppliedWithItsCover() async {
        let fake = FakeRecognition()
        fake.answer(Self.title, Lookup(candidates: [.kino()], failures: [:]))
        let board = RecognitionBoard(dependencies: fake.dependencies)
        Self.recognizeKino(board)
        await board.settled()
        #expect(fake.applied == [
            .init(trackID: "t1", edit: Self.cleaned),       // сразу — поля от TitleCleaner
            .init(trackID: "t1", edit: Self.kinoEdit, coverSHA: "art-itunes", coverSource: .itunes),
        ])
        #expect(board.proposal == nil && fake.needsReview.isEmpty)
        #expect(fake.lookups == [Self.title])
    }

    @Test func fourSecondsOffGoesToReviewWithCandidates() async throws {
        let fake = FakeRecognition()
        fake.answer(Self.title, Lookup(candidates: [.kino(.deezer, seconds: 229, cover: "dz"), .kino(seconds: 300)],
                                       failures: [:]))
        let board = RecognitionBoard(dependencies: fake.dependencies)
        Self.recognizeKino(board)
        await board.settled()
        #expect(fake.needsReview == ["t1"])
        #expect(fake.applied == [.init(trackID: "t1", edit: Self.cleaned)])
        let proposal = try #require(board.proposal)
        #expect(proposal.trackID == "t1" && proposal.candidates.count == 2 && proposal.note == nil)
        #expect(proposal.selected == MetaCandidate.kino(.deezer, seconds: 229, cover: "dz").id)
        #expect(proposal.cleaned == TitleCleaner.Result(artist: "КИНО", title: Self.title))
        #expect(proposal.original == Self.raw)
        let verdict = proposal.verdict(for: proposal.candidates[0])
        #expect(verdict.titleConfident && verdict.artistConfident && !verdict.isConfident)
    }

    @Test func allServicesDownIsANoteNotAReview() async throws {
        let fake = FakeRecognition()
        fake.answer(Self.title, Lookup(candidates: [], failures: [.itunes: "нет сети", .musicbrainz: "нет сети",
                                                                   .deezer: "нет сети"]))
        let board = RecognitionBoard(dependencies: fake.dependencies)
        Self.recognizeKino(board)
        await board.settled()
        let proposal = try #require(board.proposal)
        #expect(proposal.note == "Не нашлось: нет сети" && proposal.candidates.isEmpty)
        #expect(fake.needsReview.isEmpty)
        #expect(fake.applied == [.init(trackID: "t1", edit: Self.cleaned)])   // только TitleCleaner
    }

    @Test func nothingFoundIsAReviewWithAnHonestNote() async throws {
        let fake = FakeRecognition()
        fake.answer(Self.title, Lookup(candidates: [], failures: [.musicbrainz: "HTTP 503"]))
        let board = RecognitionBoard(dependencies: fake.dependencies)
        Self.recognizeKino(board)
        await board.settled()
        #expect(try #require(board.proposal).note == "Не нашлось в каталогах")
        #expect(fake.needsReview == ["t1"])
    }

    @Test func coverFailureStillAppliesFieldsAndSaysWhy() async {
        let fake = FakeRecognition()
        fake.answer(Self.title, Lookup(candidates: [.kino()], failures: [:]))
        fake.failDownload(URL(string: "https://img.test/art-itunes")!, LookupError.http(404))
        let board = RecognitionBoard(dependencies: fake.dependencies)
        var notices: [String] = []
        board.onNotice = { notices.append($0) }
        Self.recognizeKino(board)
        await board.settled()
        #expect(fake.applied.last == .init(trackID: "t1", edit: Self.kinoEdit))
        #expect(notices == ["«Звезда по имени Солнце»: обложка не скачалась — HTTP 404"])
        #expect(board.proposal == nil)
    }

    @Test func secondCallForTheSameTrackJoinsTheFirst() async {
        let fake = FakeRecognition(held: true)
        fake.answer(Self.title, Lookup(candidates: [.kino()], failures: [:]))
        let board = RecognitionBoard(dependencies: fake.dependencies)
        Self.recognizeKino(board)
        #expect(await eventually { fake.lookups.count == 1 })
        Self.recognizeKino(board)
        fake.release()
        await board.settled()
        #expect(fake.lookups.count == 1)
        #expect(fake.applied.count == 2)
    }

    @Test func nextRecognitionWaitsWhileTheSheetIsOpen() async throws {
        let fake = FakeRecognition()
        fake.answer(Self.title, Lookup(candidates: [.kino(seconds: 300)], failures: [:]))
        fake.answer("Группа крови", Lookup(candidates: [.kino(seconds: 300)], failures: [:]))
        let board = RecognitionBoard(dependencies: fake.dependencies)
        Self.recognizeKino(board)
        board.recognize(trackID: "t2", rawTitle: "Кино - Группа крови", channel: nil, seconds: 285)
        await board.settled()
        #expect(board.proposal?.trackID == "t1")
        #expect(fake.lookups == [Self.title])          // второе ждёт, пока шторка открыта

        await board.dismiss()
        #expect(fake.reviewed == ["t1"])
        await board.settled()
        #expect(board.proposal?.trackID == "t2")
        #expect(fake.lookups == [Self.title, "Группа крови"])
    }

    @Test func acceptAppliesEditedFieldsWithTheChosenCover() async throws {
        let fake = FakeRecognition()
        let dz = MetaCandidate.kino(.deezer, seconds: 229, cover: "dz")
        fake.answer(Self.title, Lookup(candidates: [dz], failures: [:]))
        let board = RecognitionBoard(dependencies: fake.dependencies)
        Self.recognizeKino(board)
        await board.settled()
        #expect(board.proposal != nil)
        let edit = MetadataEdit(title: "Звезда по имени Солнце (ремастер)", artistName: "Кино", albumTitle: "Звезда", year: 1988)
        await board.accept(edit, coverFrom: dz)
        #expect(fake.applied.last == .init(trackID: "t1", edit: edit, coverSHA: "dz", coverSource: .deezer))
        #expect(board.proposal == nil && !board.isApplying)
    }

    /// M5: «Готово» в шторке — явный выбор пользователя (`choose`: правка руками снимается); автоматическое
    /// применение — как прежде (`apply`: под правкой).
    @Test func acceptIsTheUsersChoiceAutomaticApplyIsNot() async throws {
        let fake = FakeRecognition()
        let chosen = Mutex<[String]>([])
        var deps = fake.dependencies
        deps.choose = { id, edit, _ in chosen.withLock { $0.append("\(id): \(edit.title)") } }
        let dz = MetaCandidate.kino(.deezer, seconds: 229, cover: "dz")
        fake.answer(Self.title, Lookup(candidates: [dz], failures: [:]))
        let board = RecognitionBoard(dependencies: deps)
        Self.recognizeKino(board)
        await board.settled()
        #expect(fake.applied == [.init(trackID: "t1", edit: Self.cleaned)])     // TitleCleaner — автоматически
        await board.accept(Self.kinoEdit, coverFrom: dz)
        #expect(chosen.withLock { $0 } == ["t1: \(Self.title)"])
        #expect(fake.applied.count == 1 && board.proposal == nil)
    }

    @Test func acceptWithAFailedCoverKeepsTheFields() async throws {
        let fake = FakeRecognition()
        let dz = MetaCandidate.kino(.deezer, seconds: 229, cover: "dz")
        fake.answer(Self.title, Lookup(candidates: [dz], failures: [:]))
        fake.failDownload(dz.coverURL!, URLError(.notConnectedToInternet))
        let board = RecognitionBoard(dependencies: fake.dependencies)
        var notices: [String] = []
        board.onNotice = { notices.append($0) }
        Self.recognizeKino(board)
        await board.settled()
        await board.accept(Self.kinoEdit, coverFrom: dz)
        #expect(fake.applied.last == .init(trackID: "t1", edit: Self.kinoEdit))
        #expect(notices == ["«Звезда по имени Солнце»: обложка не скачалась — нет сети"])
    }

    @Test func titleCleanerFieldsAreWrittenOnlyWhenTheyChange() async {
        let fake = FakeRecognition()
        let board = RecognitionBoard(dependencies: fake.dependencies)
        board.recognize(trackID: "k", rawTitle: "Kerala", channel: "Bonobo - Topic", seconds: 240)
        await board.settled()
        await board.dismiss()
        board.recognize(trackID: "s", rawTitle: "Song", channel: "Channel", seconds: 240)
        await board.settled()
        #expect(fake.applied == [.init(trackID: "k", edit: MetadataEdit(title: "Kerala", artistName: "Bonobo",
                                                                         albumTitle: nil, year: nil))])
        #expect(fake.lookups == ["Kerala", "Song"])
    }

    @Test func resumeOpensSheetsForWaitingTracksOneByOne() async throws {
        let fake = FakeRecognition()
        fake.answer("Звезда по имени Солнце", Lookup(candidates: [.kino(seconds: 300)], failures: [:]))
        fake.answer("Группа крови", Lookup(candidates: [.kino(seconds: 300)], failures: [:]))
        fake.setPending([
            .sample(id: "a", title: "Звезда по имени Солнце", artist: "КИНО", ms: 225_400),
            .sample(id: "b", title: "Группа крови", artist: "Кино", ms: 285_000),
        ])
        let board = RecognitionBoard(dependencies: fake.dependencies)
        await board.resume()
        await board.resume()                 // повторный вход — без дублей
        await board.settled()
        let first = try #require(board.proposal)
        #expect(first.trackID == "a" && first.seconds == 225)
        #expect(first.cleaned == TitleCleaner.Result(artist: "КИНО", title: "Звезда по имени Солнце"))
        #expect(first.original == nil)       // заголовок видео уже не известен — шторка его не выдумывает
        #expect(fake.applied.isEmpty)        // поля уже в библиотеке — не переписываем
        await board.dismiss()
        await board.settled()
        #expect(board.proposal?.trackID == "b")
        #expect(fake.lookups == ["Звезда по имени Солнце", "Группа крови"])
    }
}

extension LibraryTrack {
    static func sample(id: String, title: String, artist: String?, ms: Int, album: String? = nil,
                       albumID: String? = nil) -> LibraryTrack {
        LibraryTrack(id: id, title: title, artistName: artist, albumTitle: album, durationMs: ms, gainDB: 0,
                     createdAt: "2026-12-06T10:00:00Z", provider: .youtube, providerID: id, fileRelativePath: "Music/\(id).caf",
                     codec: .opus, kbps: 137, sizeBytes: 1, coverSHA256: nil, coverTintHex: nil, albumID: albumID)
    }
}

struct CoverSourceNameTests {
    @Test func namesForTheSheet() {
        #expect(CoverSource.itunes.displayName == "iTunes")
        #expect(CoverSource.deezer.displayName == "Deezer")
        #expect(CoverSource.musicbrainz.displayName == "MusicBrainz")
        #expect(CoverSource.youtubeFrame.displayName == "Кадр видео")
        #expect(CoverSource.web.displayName == "Из интернета")
        #expect(CoverSource.photos.displayName == "Из Фото")
        #expect(CoverSource.file.displayName == "Из Файлов")
    }

    @Test func distinctCoversOfCandidatesKeepOrder() {
        let a = MetaCandidate.kino(.itunes, cover: "x")
        let b = MetaCandidate.kino(.deezer, cover: "x")
        let c = MetaCandidate.kino(.musicbrainz, cover: "y")
        let d = MetaCandidate.kino(.deezer, cover: nil)
        #expect(RecognitionProposal.coverChoices([a, b, c, d]).map(\.source) == [.itunes, .musicbrainz])
    }
}
