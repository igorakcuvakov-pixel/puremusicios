import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import Core
@testable import Recognizer

/// Разовый проход «квадратные обложки»: кадры 16:9 — в квадрат, квадраты не трогаются, повтор ничего не меняет,
/// прерванный продолжается, сбой оставляет оригинал.
@Suite(.cleansTemp, .serialized)
struct CoverSquaringTests {
    static func makeSquaring() throws -> CoverSquaring {
        let paths = StoragePaths(root: TempFiles.url("squaring"))
        try paths.createDirectories()
        return CoverSquaring(covers: CoverStore(paths: paths))
    }

    static func sha(_ n: Int) -> String { String(format: "%064x", n) }

    /// Обложка, как её записал CoverStore до квадратов: полная (≤ 1200) и миниатюра (≤ 200) той же формы.
    static func writeOld(_ squaring: CoverSquaring, _ sha: String, _ image: CGImage) throws {
        let paths = squaring.covers.paths
        try CoverStore.writeHEIC(SquareCover.fitted(image, maxPixels: 1_200), to: paths.coverURL(sha256: sha), quality: 0.8)
        try CoverStore.writeHEIC(SquareCover.fitted(image, maxPixels: 200), to: paths.coverThumbURL(sha256: sha), quality: 0.7)
    }

    /// Кадр 1200×675: обложка 675 по центру (оранжевая), поля почти чёрные.
    static func frame() throws -> CGImage {
        try CoverStoreSquareTests.image(1_200, 675) { x, _ in
            (262..<937).contains(x) ? CoverStoreSquareTests.art : CoverStoreSquareTests.bar
        }
    }

    static func square() throws -> CGImage {
        try CoverStoreSquareTests.image(600, 600) { x, y in (UInt8(x % 200 + 40), UInt8(y % 200 + 40), 120) }
    }

    static func size(_ url: URL) throws -> (Int, Int) {
        let image = try #require(CoverSquaring.decode(url))
        return (image.width, image.height)
    }

    static func bytes(_ squaring: CoverSquaring, _ sha: String) throws -> [Data] {
        let paths = squaring.covers.paths
        return [try Data(contentsOf: paths.coverURL(sha256: sha)), try Data(contentsOf: paths.coverThumbURL(sha256: sha))]
    }

    final class Batches: Sendable {
        let value = Mutex<[[CoverSquaring.Rewritten]]>([])
        var all: [[CoverSquaring.Rewritten]] { value.withLock { $0 } }
        func add(_ batch: [CoverSquaring.Rewritten]) { value.withLock { $0.append(batch) } }
    }

    /// Кадр — в квадрат 675 без полей (и миниатюра 200×200), квадрат — байт в байт как был; цвет — от квадрата.
    @Test func frameBecomesSquareAndSquareStaysByteIdentical() async throws {
        let squaring = try Self.makeSquaring()
        let paths = squaring.covers.paths
        try Self.writeOld(squaring, Self.sha(1), try Self.frame())
        try Self.writeOld(squaring, Self.sha(2), try Self.square())
        let squareBefore = try Self.bytes(squaring, Self.sha(2))
        #expect(squaring.pending() == [Self.sha(1), Self.sha(2)])

        let batches = Batches()
        let summary = await squaring.run { batches.add($0) }
        #expect(summary == CoverSquaring.Summary(checked: 2, rewritten: 1, failed: 0))
        let full = try #require(CoverSquaring.decode(paths.coverURL(sha256: Self.sha(1))))
        #expect(abs(full.width - 675) <= 2 && full.width == full.height)
        #expect(try CoverStoreSquareTests.edgesAreArt(full))
        #expect(try Self.size(paths.coverThumbURL(sha256: Self.sha(1))) == (200, 200))
        #expect(try Self.bytes(squaring, Self.sha(2)) == squareBefore)
        let rewritten = try #require(batches.all.first?.first)
        #expect(rewritten.sha256 == Self.sha(1))
        let rgb = try #require(UInt32(rewritten.tintHex.dropFirst(), radix: 16))
        #expect(rgb >> 16 >= 200)   // оранжевый, а не потемневший от полей
        let files = try FileManager.default.contentsOfDirectory(atPath: paths.coversDir.path(percentEncoded: false))
        #expect(files.allSatisfy { !FileNaming.isTemporary($0) })
    }

    /// Повтор: журнал говорит «проверено» — проход пуст; без журнала — всё проверяется заново, но ничего не меняется.
    @Test func secondRunChangesNothing() async throws {
        let squaring = try Self.makeSquaring()
        try Self.writeOld(squaring, Self.sha(1), try Self.frame())
        try Self.writeOld(squaring, Self.sha(2), try Self.square())
        _ = await squaring.run { _ in }
        let after = [try Self.bytes(squaring, Self.sha(1)), try Self.bytes(squaring, Self.sha(2))]
        #expect(squaring.pending().isEmpty)
        #expect(await squaring.run { _ in Issue.record("второй проход ничего не переписывает") } == .init())
        try FileManager.default.removeItem(at: squaring.progressURL)
        let again = await squaring.run { _ in Issue.record("квадраты не переписываются") }
        #expect(again == CoverSquaring.Summary(checked: 2, rewritten: 0, failed: 0))
        #expect([try Self.bytes(squaring, Self.sha(1)), try Self.bytes(squaring, Self.sha(2))] == after)
    }

    /// Прерванный проход (отмена после первой пачки) продолжается с места: проверенные не берутся снова.
    @Test func interruptedRunResumes() async throws {
        let squaring = try Self.makeSquaring()
        for n in 1...5 { try Self.writeOld(squaring, Self.sha(n), try Self.frame()) }
        let first = await Task {
            await squaring.run(batch: 2) { _ in withUnsafeCurrentTask { $0?.cancel() } }
        }.value
        #expect(first == CoverSquaring.Summary(checked: 2, rewritten: 2, failed: 0))
        #expect(squaring.pending() == [Self.sha(3), Self.sha(4), Self.sha(5)])
        #expect(squaring.checked() == [Self.sha(1), Self.sha(2)])
        let batches = Batches()
        let rest = await squaring.run(batch: 2) { batches.add($0) }
        #expect(rest == CoverSquaring.Summary(checked: 3, rewritten: 3, failed: 0))
        #expect(batches.all.flatMap { $0.map(\.sha256) } == [Self.sha(3), Self.sha(4), Self.sha(5)])
        #expect(squaring.pending().isEmpty)
    }

    /// Оборвалось между полной и миниатюрой: полная уже квадрат — дописывается только миниатюра.
    @Test func halfDoneCoverGetsItsThumb() throws {
        let squaring = try Self.makeSquaring()
        let paths = squaring.covers.paths
        try Self.writeOld(squaring, Self.sha(1), try Self.frame())
        try CoverStore.writeHEIC(SquareCover.squared(try Self.frame()), to: paths.coverURL(sha256: Self.sha(1)), quality: 0.8)
        let full = try Data(contentsOf: paths.coverURL(sha256: Self.sha(1)))
        #expect(try squaring.square(Self.sha(1)) != nil)
        #expect(try Data(contentsOf: paths.coverURL(sha256: Self.sha(1))) == full)
        #expect(try Self.size(paths.coverThumbURL(sha256: Self.sha(1))) == (200, 200))
    }

    /// Битый файл: оригинал на месте, обложка не отмечена (следующий запуск попробует снова), остальные идут дальше.
    @Test func unreadableCoverIsKeptAndRetried() async throws {
        let squaring = try Self.makeSquaring()
        let paths = squaring.covers.paths
        let broken = Data("не картинка".utf8)
        try broken.write(to: paths.coverURL(sha256: Self.sha(1)))
        try broken.write(to: paths.coverThumbURL(sha256: Self.sha(1)))
        try Self.writeOld(squaring, Self.sha(2), try Self.frame())
        let summary = await squaring.run { _ in }
        #expect(summary == CoverSquaring.Summary(checked: 2, rewritten: 1, failed: 1))
        #expect(try Data(contentsOf: paths.coverURL(sha256: Self.sha(1))) == broken)
        #expect(squaring.pending() == [Self.sha(1)])
    }

    /// Запись не удалась (папка только для чтения): кадр остаётся как был, ни временных файлов, ни отметки.
    @Test func failedWriteKeepsTheOriginal() async throws {
        let squaring = try Self.makeSquaring()
        let paths = squaring.covers.paths
        try Self.writeOld(squaring, Self.sha(1), try Self.frame())
        let before = try Self.bytes(squaring, Self.sha(1))
        let dir = paths.coversDir.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir) }
        let summary = await squaring.run { _ in Issue.record("ничего не переписано") }
        #expect(summary == CoverSquaring.Summary(checked: 1, rewritten: 0, failed: 1))
        #expect(try Self.bytes(squaring, Self.sha(1)) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir).sorted()
                == ["\(Self.sha(1)).heic", "\(Self.sha(1))_t.heic"])
        #expect(squaring.pending() == [Self.sha(1)])
    }

    /// Обложку удалили, пока шёл проход: ничего не создаём заново.
    @Test func deletedCoverIsNotRecreated() throws {
        let squaring = try Self.makeSquaring()
        let paths = squaring.covers.paths
        #expect(try squaring.square(Self.sha(9)) == nil)
        #expect(!FileManager.default.fileExists(atPath: paths.coverThumbURL(sha256: Self.sha(9)).path(percentEncoded: false)))
        #expect(throws: CoverError.self) {
            try CoverStore.writeHEIC(try Self.square(), to: paths.coverURL(sha256: Self.sha(9)), quality: 0.8,
                                     replaceOnly: true)
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: paths.coversDir.path(percentEncoded: false))
        #expect(files.isEmpty)
    }

    /// Журнал терпит обрывки строк и мусор; в списке — только `<sha256>.heic` (не миниатюры, не плейлисты, не .tmp).
    @Test func progressAndListingAreStrict() throws {
        let squaring = try Self.makeSquaring()
        let paths = squaring.covers.paths
        for name in ["\(Self.sha(1)).heic", "\(Self.sha(1))_t.heic", "playlist-p1.jpg", "\(Self.sha(2)).tmp.heic",
                     "\(Self.sha(3)).heic", "ABC.heic"] {
            try Data([0]).write(to: paths.coversDir.appending(path: name))
        }
        try Data("\(Self.sha(3))\nобрывок\n\(Self.sha(4).prefix(20))".utf8).write(to: squaring.progressURL)
        #expect(squaring.checked() == [Self.sha(3)])
        #expect(squaring.pending() == [Self.sha(1)])
    }

    /// Сколько идёт проход (для отчёта): 40 обложек, половина — кадры.
    @Test func timing() async throws {
        let squaring = try Self.makeSquaring()
        let (frame, square) = (try Self.frame(), try Self.square())
        for n in 1...40 { try Self.writeOld(squaring, Self.sha(n), n.isMultiple(of: 2) ? frame : square) }
        let clock = ContinuousClock()
        let started = clock.now
        let summary = await squaring.run { _ in }
        let elapsed = clock.now - started
        #expect(summary.rewritten == 20)
        print("square-covers timing: 40 covers (20 frames) in \(elapsed)")
    }
}
