import Analysis
import Testing
@testable import LiveCover

/// Синтетический анализ: доли с 0,25 с через 60/bpm, сильная доля — индекс phase, энергия 10 с: всего растёт
/// 0 → 240 (−60 → 0 dBFS), бас — постоянные 120 (−30 dBFS), середина 60, верх 0.
func syntheticAnalysis(bpm: Double = 120, count: Int = 16, phase: Int = 1, confidence: Double = 0.9,
                       fix: TrackAnalysis.TempoFix? = nil, energy: Bool = true) -> TrackAnalysis {
    let beats = (0..<count).map { 0.25 + Double($0) * 60 / bpm }
    let strength = (0..<count).map { UInt8($0 % 4 == phase % 4 ? 240 : 120) }
    var bytes: [UInt8] = []
    if energy {
        for frame in 0..<500 {
            bytes += [UInt8(frame * 240 / 499), 120, 60, 0]
        }
    }
    return TrackAnalysis(durationSeconds: 10, tempo: .init(bpm: bpm, confidence: confidence), meter: 4,
                         downbeatPhase: phase, downbeatConfidence: 0.5, key: nil, beats: beats,
                         beatStrength: strength, energy: bytes, userTempoFix: fix)
}

@Suite struct BeatTimelineTests {
    @Test func beatsDownbeatsAndStrengthComeFromTheGrid() throws {
        let timeline = try #require(BeatTimeline(syntheticAnalysis()))
        #expect(timeline.beats.count == 16)
        #expect(timeline.beats.first == 0.25)
        #expect(timeline.beats[1] == 0.75)
        #expect(timeline.isDownbeat.enumerated().filter(\.element).map(\.offset) == [1, 5, 9, 13])
        #expect(abs(timeline.strength[1] - 240 / 255) < 0.01)
        #expect(abs(timeline.strength[0] - 120 / 255) < 0.01)
    }

    @Test func userDoubleTempoAddsWeakOffbeats() throws {
        let timeline = try #require(BeatTimeline(syntheticAnalysis(fix: .double)))
        #expect(timeline.beats.count == 32)
        #expect(timeline.beats[1] == 0.5)
        // Вставленная доля между долями анализа — слабее любой настоящей.
        #expect(timeline.strength[1] < 0.4)
        #expect(abs(timeline.strength[2] - 240 / 255) < 0.01)
        // Сильные доли — как у сетки анализа: такт тот же (4 доли), фаза удвоена.
        #expect(timeline.isDownbeat.enumerated().filter(\.element).map(\.offset) == Array(stride(from: 2, to: 32, by: 4)))
    }

    @Test func uncertainTempoKeepsEnergyButDropsBeats() throws {
        let timeline = try #require(BeatTimeline(syntheticAnalysis(confidence: 0.2)))
        #expect(timeline.beats.isEmpty)
        #expect(!timeline.hasBeats)
        #expect(timeline.hasEnergy)
    }

    @Test func nothingUsefulIsNil() {
        #expect(BeatTimeline(syntheticAnalysis(confidence: 0.2, energy: false)) == nil)
        let silent = TrackAnalysis(durationSeconds: 10, tempo: nil, key: nil)
        #expect(BeatTimeline(silent) == nil)
    }

    @Test func energyAtTimeIsDecibels() throws {
        let timeline = try #require(BeatTimeline(syntheticAnalysis()))
        let start = try #require(timeline.energyDB(at: 0))
        let end = try #require(timeline.energyDB(at: 9.99))
        let middle = try #require(timeline.energyDB(at: 5))
        #expect(start == -60)
        #expect(abs(end) < 0.01)
        #expect(abs(middle - -30) < 0.5)
        let bands = try #require(timeline.bandsDB(at: 3))
        #expect(bands.bass == -30)
        #expect(bands.mid == -45)
        #expect(timeline.energyDB(at: 10.5) == nil)
        #expect(timeline.energyDB(at: -1) == nil)
        #expect(timeline.bandsDB(at: 10.5) == nil)
    }
}

@Suite struct AccentSchedulerTests {
    /// Шаги экрана 60 Гц от from до to; все доли по пути.
    static func run(_ scheduler: inout AccentScheduler, from: Double, to: Double) -> [Accent] {
        var accents: [Accent] = []
        var t = from
        while t <= to + 1e-9 {
            accents += scheduler.advance(to: t)
            t += 1.0 / 60
        }
        return accents
    }

    @Test func beatsFireOnceInsideTheWindow() throws {
        var scheduler = AccentScheduler(timeline: try #require(BeatTimeline(syntheticAnalysis())))
        let accents = Self.run(&scheduler, from: 0, to: 2.3)
        #expect(accents.map(\.time) == [0.25, 0.75, 1.25, 1.75, 2.25])
        #expect(accents.map(\.isDownbeat) == [false, true, false, false, false])
        #expect(accents[1].strength > accents[0].strength)
    }

    @Test func seekBackwardOrForwardDoesNotBurst() throws {
        var scheduler = AccentScheduler(timeline: try #require(BeatTimeline(syntheticAnalysis())))
        _ = Self.run(&scheduler, from: 0, to: 2.3)
        #expect(scheduler.advance(to: 1.0).isEmpty)                 // назад
        #expect(scheduler.advance(to: 1.3).map(\.time) == [1.25])
        #expect(scheduler.advance(to: 6.0).isEmpty)                 // вперёд скачком: 9 долей не залпом
        #expect(scheduler.advance(to: 6.3).map(\.time) == [6.25])
    }

    @Test func firstCallOnlyRemembersThePosition() throws {
        var scheduler = AccentScheduler(timeline: try #require(BeatTimeline(syntheticAnalysis())))
        #expect(scheduler.advance(to: 0.75).isEmpty)
        #expect(scheduler.advance(to: 0.76).isEmpty)
        #expect(scheduler.advance(to: 1.26).map(\.time) == [1.25])
    }

    @Test func flashesAtMostThreePerSecond() throws {
        var fast = AccentScheduler(timeline: try #require(BeatTimeline(syntheticAnalysis(bpm: 240, count: 35))))
        let accents = Self.run(&fast, from: 0, to: 9)
        #expect(accents.count == 35)
        let flashes = accents.filter(\.flashes).map(\.time)
        #expect(flashes.count >= 16)
        for (a, b) in zip(flashes, flashes.dropFirst()) { #expect(b - a >= 1.0 / 3 - 1e-9) }

        var slow = AccentScheduler(timeline: try #require(BeatTimeline(syntheticAnalysis(bpm: 120))))
        let slowAccents = Self.run(&slow, from: 0, to: 8)
        #expect(slowAccents.count == 16)
        #expect(slowAccents.allSatisfy { $0.flashes })
    }

    @Test func noBeatsNoAccents() throws {
        var scheduler = AccentScheduler(timeline: try #require(BeatTimeline(syntheticAnalysis(confidence: 0.1))))
        #expect(Self.run(&scheduler, from: 0, to: 5).isEmpty)
    }
}
