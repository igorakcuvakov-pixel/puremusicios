import Foundation
import Testing
import Core
import Library
import Packer
import Separation
@testable import Repacker

/// Исполнитель перепаковки на настоящем звуке (синус 3 с → Opus 128 CAF → Компакт), план 07, задача 3.
@Suite(.serialized, .cleansTemp)
struct RepackRunnerTests {
    let plenty: @Sendable () -> Int64 = { 100_000_000_000 }

    func jobs(_ store: LibraryStore, to step: QualityStep = .compact) throws -> [RepackJob] {
        RepackPlanner.plan(to: step, candidates: try store.repackCandidates()).jobs
    }

    func current(_ store: LibraryStore, _ trackID: String) throws -> TrackDetails {
        try #require(try store.trackDetails(id: trackID))
    }

    @Test func threeTracksGoToCompact() async throws {
        let store = try makeStore()
        let tracks = try (1...3).map { try addOpusTrack(store, name: "\($0)", frequency: 220 * Double($0)) }
        let before = try tracks.map { try current(store, $0.trackID) }
        let todo = try jobs(store)
        #expect(todo.count == 3)

        let progress = Box<[Int]>([])
        let report = await RepackRunner(store: store, freeBytes: plenty).run(todo) { handled, _ in
            progress.value.append(handled)
        }
        #expect(report.done == 3 && report.failed.isEmpty && !report.cancelled && report.remaining == 0)
        #expect(progress.value == [1, 2, 3])
        for (index, track) in tracks.enumerated() {
            let after = try current(store, track.trackID)
            #expect(after.kbps == 96 && after.codec == .opus && after.mode == .encode)
            #expect(after.sizeBytes < before[index].sizeBytes)
            #expect(after.gainDB == before[index].gainDB)                       // громкость трека не сдвинулась
            let seconds = try AudioDuration.seconds(of: store.paths.url(forRelativePath: after.fileRelativePath))
            #expect(abs(seconds - 3) <= 0.05)
        }
        let files = try musicFiles(store)
        #expect(files.count == 3)
        #expect(!files.contains { $0.contains(".tmp.") })
        #expect(!files.contains { $0.hasPrefix("v-") })                          // старые файлы удалены
        #expect(try jobs(store).isEmpty)                                         // повторный план пуст
        #expect(report.savedBytes == before.reduce(0) { $0 + $1.sizeBytes } - (try store.totalCurrentBytes()))
    }

    @Test func stemsFollowTheNewVersionAfterARepack() async throws {
        let store = try makeStore()
        let track = try addOpusTrack(store, name: "1")
        let stems = TempFiles.url("stems")
        let old = stems.appending(path: track.versionID, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: old.appending(path: "manifest.json"))
        let report = await RepackRunner(store: store, freeBytes: plenty, stemsDirectory: stems)
            .run(try jobs(store), snapshotFirst: false)
        #expect(report.done == 1)
        let newID = try #require(try store.currentFileVersion(trackID: track.trackID)).id
        #expect(newID != track.versionID)
        #expect(!FileManager.default.fileExists(atPath: old.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(
            atPath: stems.appending(path: "\(newID)/manifest.json").path(percentEncoded: false)))
    }

    @Test func cancelAfterFirstLeavesTheRestAndResumes() async throws {
        let store = try makeStore()
        let tracks = try (1...3).map { try addOpusTrack(store, name: "\($0)") }
        let todo = try jobs(store)
        let handle = Box<Task<RepackRunner.Report, Never>?>(nil)
        let calls = Box(0)
        let runner = RepackRunner(store: store, freeBytes: plenty, pack: { raw, source, step, base in
            let packed = try Packer().pack(raw: raw, source: source, step: step, outputBase: base)
            calls.value += 1
            if calls.value == 1 { handle.value?.cancel() }
            return packed
        })
        let gate = Box(false)
        let task = Task {
            while !gate.value { await Task.yield() }
            return await runner.run(todo, snapshotFirst: false)
        }
        handle.value = task
        gate.value = true
        let report = await task.value
        #expect(report.cancelled && report.done == 1 && report.remaining == 2)
        let kbps = try tracks.map { try current(store, $0.trackID).kbps }
        #expect(kbps.sorted() == [96, 128, 128])
        #expect(!(try musicFiles(store)).contains { $0.contains(".tmp.") })
        #expect(try store.repackCandidates().count == 3)                          // ни одной потерянной версии

        let resumed = await RepackRunner(store: store, freeBytes: plenty).run(try jobs(store), snapshotFirst: false)
        #expect(resumed.total == 2 && resumed.done == 2)
        #expect(try tracks.map { try current(store, $0.trackID).kbps } == [96, 96, 96])
    }

    @Test func failureOnSecondIsReportedAndTheThirdContinues() async throws {
        let store = try makeStore()
        _ = try (1...3).map { try addOpusTrack(store, name: "\($0)") }
        let todo = try jobs(store)
        let broken = todo[1]
        let runner = RepackRunner(store: store, freeBytes: plenty, pack: { raw, source, step, base in
            if raw.lastPathComponent.hasPrefix(broken.versionID) { throw PackError.verificationFailed(expected: 3, actual: 2) }
            return try Packer().pack(raw: raw, source: source, step: step, outputBase: base)
        })
        let report = await runner.run(todo, snapshotFirst: false)
        #expect(report.done == 2)
        #expect(report.failed == [RepackRunner.Failure(trackID: broken.trackID,
                                                       reason: "После перекодирования не сошлась длительность — оставлен прежний файл")])
        let still = try current(store, broken.trackID)
        #expect(still.kbps == 128)
        #expect(FileManager.default.fileExists(atPath: store.paths.url(forRelativePath: still.fileRelativePath)
            .path(percentEncoded: false)))
    }

    @Test func protectedTracksWaitForTheEnd() async throws {
        let store = try makeStore()
        let tracks = try (1...3).map { try addOpusTrack(store, name: "\($0)") }
        let playing = tracks[0].trackID
        let order = Box<[String]>([])
        let runner = RepackRunner(store: store, protectedTrackIDs: { [playing] }, freeBytes: plenty,
                                  pack: { raw, source, step, base in
            order.value.append(raw.lastPathComponent)
            return try Packer().pack(raw: raw, source: source, step: step, outputBase: base)
        })
        let report = await runner.run(try jobs(store), snapshotFirst: false)
        #expect(report.done == 2 && report.deferred == 1)
        #expect(try current(store, playing).kbps == 128)
        #expect(!order.value.contains("\(tracks[0].versionID).caf"))

        // ушёл из очереди — следующий прогон его берёт
        let second = await RepackRunner(store: store, freeBytes: plenty).run(try jobs(store), snapshotFirst: false)
        #expect(second.done == 1)
        #expect(try current(store, playing).kbps == 96)
    }

    @Test func notEnoughSpaceTouchesNothing() async throws {
        let store = try makeStore()
        let track = try addOpusTrack(store, name: "1")
        let todo = try jobs(store)
        let report = await RepackRunner(store: store, freeBytes: { 500_000_000 }).run(todo, snapshotFirst: false)
        let needed = QualityLadder.minFreeBytes + 2 * todo[0].estimatedBytes - 500_000_000
        #expect(report.stopReason == .noSpace(neededBytes: needed))
        #expect(report.done == 0 && report.remaining == 1)
        #expect(try current(store, track.trackID).kbps == 128)
        #expect(RepackRunner.StopReason.noSpace(neededBytes: 29_200_000).messageRU
            == "Не хватает места на iPhone. Нужно ещё ≈ 30 МБ")
    }

    @Test func oneSnapshotBeforeTheRun() async throws {
        let store = try makeStore()
        _ = try (1...3).map { try addOpusTrack(store, name: "\($0)") }
        let report = await RepackRunner(store: store, freeBytes: plenty).run(try jobs(store))
        #expect(report.done == 3)
        #expect(backupFiles(store).filter { $0.hasSuffix("-before-repack.sqlite") }.count == 1)
    }

    @Test func vanishedTrackIsSkipped() async throws {
        let store = try makeStore()
        let gone = try addOpusTrack(store, name: "1")
        _ = try addOpusTrack(store, name: "2")
        let todo = try jobs(store)
        try store.deleteTrack(id: gone.trackID)
        let report = await RepackRunner(store: store, freeBytes: plenty).run(todo, snapshotFirst: false)
        #expect(report.done == 1 && report.failed.isEmpty && report.skipped == 1 && report.remaining == 0)
        #expect(!(try musicFiles(store)).contains { $0.contains(".tmp.") })
    }

    @Test func replacedMeanwhileIsSkippedWithoutFailure() async throws {
        let store = try makeStore()
        _ = try addOpusTrack(store, name: "1")
        let todo = try jobs(store)
        _ = await RepackRunner(store: store, freeBytes: plenty).run(todo, snapshotFirst: false)
        // тот же устаревший план второй раз: версия уже другая, файл старой — удалён
        let again = await RepackRunner(store: store, freeBytes: plenty).run(todo, snapshotFirst: false)
        #expect(again.done == 0 && again.failed.isEmpty && again.skipped == 1)
    }
}
