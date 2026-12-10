import AVFoundation
import Core
import Foundation
import Library
import Testing
@testable import Analysis
@testable import AnalysisStore

/// Анализ по требованию и фоновый догон на настоящей библиотеке во временной папке.
@Suite(.serialized, .cleansTemp)
struct AnalysisServiceTests {
    func makeStore() throws -> LibraryStore {
        try LibraryStore(paths: StoragePaths(root: TempFiles.url("an-lib")))
    }

    /// Клик-трек PCM 48 кГц в Music/<id>.tmp.caf и трек в библиотеке.
    @discardableResult
    func addClickTrack(_ store: LibraryStore, version: String, bpm: Double, seconds: Double = 12,
                       providerID: String) throws -> String {
        let url = FileNaming.temporaryURL(base: store.paths.musicDir.appending(path: version), ext: "caf")
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32,
                                   interleaved: false)
        let n = Int(seconds * 48_000)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n))!
        buffer.frameLength = AVAudioFrameCount(n)
        let data = buffer.floatChannelData![0]
        for i in 0..<n { data[i] = 0 }
        var t = 0.25
        var k = 0
        while t < seconds - 0.1 {
            let start = Int(t * 48_000)
            for i in 0..<1_000 where start + i < n {
                data[start + i] = Float((k % 4 == 0 ? 0.8 : 0.4) * exp(-Double(i) / 400) * sin(Double(i) * 0.2))
            }
            t += 60 / bpm
            k += 1
        }
        try file.write(from: buffer)
        let version = PackedVersion(id: version, temporaryURL: url, codec: .pcm, kbps: 1_536, mode: .passthrough,
                                    step: .transparent, sizeBytes: 1, loudnessLUFS: nil, peakDB: 0, gainDB: 0)
        let track = NewTrack(title: "Клики \(Int(bpm))", artistName: "Тест", albumTitle: nil, durationMs: Int(seconds * 1_000),
                             passport: Passport(provider: .fileImport, providerID: providerID,
                                                source: SourceInfo(codec: .pcm, container: .caf, kbps: 1_536,
                                                                   lossless: true, sampleRate: 48_000),
                                                fetchedAt: .now),
                             cover: nil)
        return try store.commitVersion(version, newTrack: track)
    }

    @Test func onDemandAnalysisIsComputedOnceAndStored() async throws {
        let store = try makeStore()
        let track = try addClickTrack(store, version: "v1", bpm: 120, providerID: "a")
        let service = AnalysisService(store: store)
        let first = try await service.analysis(fileVersionID: "v1", trackID: track)
        #expect(first.tempo.map { abs($0.bpm - 120) < 0.1 } == true)
        let stored = try #require(try store.trackAnalysis(fileVersionID: "v1"))
        #expect(stored == first)
        #expect(try store.analysis(fileVersionID: "v1")?.tempoBPM == first.tempo?.bpm)
    }

    @Test func backfillAnalysesEveryCurrentVersion() async throws {
        let store = try makeStore()
        try addClickTrack(store, version: "v1", bpm: 100, providerID: "a")
        try addClickTrack(store, version: "v2", bpm: 128, providerID: "b")
        let service = AnalysisService(store: store)
        let done = await service.backfill(pause: .zero)
        #expect(done == 2)
        #expect(try store.analysisBacklogCount() == 0)
        let bpms = try store.analysisSummaries().compactMap(\.tempoBPM).map { ($0 * 10).rounded() / 10 }.sorted()
        #expect(bpms == [100, 128])
    }

    @Test func cancelledBackfillResumesWhereItStopped() async throws {
        let store = try makeStore()
        for i in 0..<3 { try addClickTrack(store, version: "v\(i)", bpm: 120, providerID: "p\(i)") }
        let service = AnalysisService(store: store)
        let task = Task { await service.backfill(pause: .seconds(30)) }
        // Первая версия записана — отмена во время паузы.
        while try store.analysisBacklogCount() == 3 { try await Task.sleep(for: .milliseconds(20)) }
        task.cancel()
        let first = await task.value
        #expect(first == 1)
        #expect(try store.analysisBacklogCount() == 2)
        let rest = await service.backfill(pause: .zero)
        #expect(rest == 2)
        #expect(try store.analysisBacklogCount() == 0)
    }

    @Test func unreadableFileIsSkippedNotRetriedForever() async throws {
        let store = try makeStore()
        try addClickTrack(store, version: "good", bpm: 120, providerID: "a")
        try addClickTrack(store, version: "bad", bpm: 120, providerID: "b")
        let badPath = try #require(try store.fileVersionPath(id: "bad"))
        try Data("не звук".utf8).write(to: store.paths.url(forRelativePath: badPath))
        let done = await AnalysisService(store: store).backfill(pause: .zero)
        #expect(done == 1)
        #expect(try store.filesNeedingAnalysis(limit: 5).map(\.fileVersionID) == ["bad"])
    }
}
