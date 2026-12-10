import AVFoundation
import Foundation
import Library
import Testing
@testable import Mashup

/// Сведение: позиции, огибающие, переходы с равной мощностью, mute/solo, лимитер, куски = целое.
@Suite(.serialized, .cleansTemp)
struct MixerTests {
    /// Постоянный сигнал 0,5 (стерео) длиной `seconds` — удобно мерить гейны.
    func dc(_ value: Float = 0.5, seconds: Double) throws -> (url: URL, frames: Int) {
        let format = ClipRenderer.format
        let n = Int(seconds * 48_000)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n))!
        buffer.frameLength = AVAudioFrameCount(n)
        for c in 0..<2 { for i in 0..<n { buffer.floatChannelData![c][i] = value } }
        let url = TempFiles.url("dc", suffix: ".caf")
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32,
                                   interleaved: false)
        try file.write(from: buffer)
        file.close()
        return (url, n)
    }

    func clip(_ id: String, seconds: Double, at: Double = 0, transition: MashupClip.Transition = .cut,
              beats: Double = 0, gain: Double = 0) -> MashupClip {
        MashupClip(id: id, sourceTrackID: id, sourceFileVersionID: id, sourceTitle: id, sourceArtist: nil, inSeconds: 0,
                   outSeconds: seconds, atBeat: at, gainDB: gain, sourceBPM: 120, transition: transition,
                   transitionBeats: beats)
    }

    func mix(_ plan: MixPlan, chunk: Int = 4_096) throws -> [Float] {
        let session = MixSession(plan: plan, chunk: chunk)
        let buffer = AVAudioPCMBuffer(pcmFormat: ClipRenderer.format, frameCapacity: AVAudioFrameCount(chunk))!
        var out: [Float] = []
        while try session.render(into: buffer) > 0 {
            out += UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
        }
        return out
    }

    /// Цепочка 120 BPM: A 4 с, B 4 с, кроссфейд 4 доли (2 с). Сумма мощностей в окне = 1 (равная мощность),
    /// начало — с анти-щелчка, длина = 6 с.
    @Test func crossfadeIsEqualPowerAndChainLengthIsRight() throws {
        let a = try dc(seconds: 4), b = try dc(seconds: 4)
        var project = MashupProject(title: "T", bpm: 120)
        project.lanes = [MashupLane(kind: .chain, name: "Ц", clips: [
            clip("a", seconds: 4), clip("b", seconds: 4, transition: .crossfade, beats: 4),
        ])]
        let laid = MashupTimeline.layout(project)
        let plan = MixPlan.make(laid, clips: ["a": a, "b": b])
        #expect(plan.totalFrames == 6 * 48_000)
        #expect(plan.items[1].start == 2 * 48_000)
        #expect(plan.items[0].transitionOutFrames == 96_000 && plan.items[1].transitionIn == .crossfade)
        let session = MixSession(plan: plan)
        for local in stride(from: 0, to: 96_000, by: 4_801) {
            let gin = session.envelope(plan.items[1], local: local)
            let gout = session.envelope(plan.items[0], local: 96_000 + local)
            guard local > 960 else { continue }   // анти-щелчок входящего
            #expect(abs(gin * gin + gout * gout - 1) < 1e-4)
        }
        let out = try mix(plan)
        #expect(out.count == 288_000)
        #expect(out[0] == 0)
        #expect(abs(out[48_000] - 0.5) < 1e-6)
    }

    @Test func cutHasNoOverlapAndEdgesAreRamped() throws {
        let a = try dc(seconds: 2), b = try dc(seconds: 2)
        var project = MashupProject(title: "T", bpm: 120)
        project.lanes = [MashupLane(kind: .chain, name: "Ц", clips: [
            clip("a", seconds: 2), clip("b", seconds: 2, transition: .cut, beats: 8),
        ])]
        let plan = MixPlan.make(MashupTimeline.layout(project), clips: ["a": a, "b": b])
        #expect(plan.totalFrames == 192_000)
        let out = try mix(plan)
        // стык на 2 с: уходящий гаснет за 20 мс, входящий нарастает за 20 мс
        #expect(out[96_000] == 0)
        #expect(abs(out[96_000 - 480] - 0.25) < 0.01)
        #expect(abs(out[96_000 + 480] - 0.25) < 0.01)
        #expect(abs(out[96_000 + 2_000] - 0.5) < 1e-6)
    }

    @Test func muteSoloAndGainsShapeThePlan() throws {
        let a = try dc(seconds: 1), b = try dc(seconds: 1)
        var project = MashupProject(title: "T", bpm: 120, masterGainDB: 0)
        project.lanes = [
            MashupLane(kind: .layer, name: "1", gainDB: -6, clips: [clip("a", seconds: 1, gain: -6)]),
            MashupLane(kind: .layer, name: "2", clips: [clip("b", seconds: 1, at: 4)]),
        ]
        var plan = MixPlan.make(project, clips: ["a": a, "b": b])
        #expect(plan.items.count == 2)
        #expect(abs(plan.items[0].gain - Float(pow(10, -12.0 / 20))) < 1e-6)
        #expect(plan.items[1].start == 96_000)
        project.lanes[1].solo = true
        plan = MixPlan.make(project, clips: ["a": a, "b": b])
        #expect(plan.items.map(\.clipID) == ["b"])
        project.lanes[1].solo = false
        project.lanes[0].mute = true
        plan = MixPlan.make(project, clips: ["a": a, "b": b])
        #expect(plan.items.map(\.clipID) == ["b"])
    }

    /// Три слоя по 0,5 = 1,5 → лимитер держит потолок −1 dBFS.
    @Test func limiterHoldsTheCeiling() throws {
        let a = try dc(seconds: 1), b = try dc(seconds: 1), c = try dc(seconds: 1)
        var project = MashupProject(title: "T", bpm: 120)
        project.lanes = ["a", "b", "c"].map { MashupLane(kind: .layer, name: $0, clips: [clip($0, seconds: 1)]) }
        let out = try mix(MixPlan.make(project, clips: ["a": a, "b": b, "c": c]))
        let ceiling = Float(pow(10, -1.0 / 20))
        #expect(out.allSatisfy { abs($0) <= ceiling + 1e-6 })
        #expect(abs(out[24_000] - ceiling) < 1e-4)
    }

    /// Превью кусками по 4096 и рендер другими кусками дают один и тот же звук (и с фильтром).
    @Test func chunkingDoesNotChangeTheMix() throws {
        let a = try dc(seconds: 3), b = try dc(seconds: 3)
        var project = MashupProject(title: "T", bpm: 120)
        project.lanes = [MashupLane(kind: .chain, name: "Ц", clips: [
            clip("a", seconds: 3), clip("b", seconds: 3, transition: .filter, beats: 4),
        ])]
        let plan = MixPlan.make(MashupTimeline.layout(project), clips: ["a": a, "b": b])
        let one = try mix(plan, chunk: 4_096)
        let two = try mix(plan, chunk: 1_000)
        #expect(one.count == two.count)
        #expect(zip(one, two).allSatisfy { abs($0 - $1) < 1e-6 })
        // ФВЧ на входящем гасит постоянный сигнал: в окне тише, чем при простом кроссфейде
        // (уходящий под ФНЧ постоянный сигнал пропускает — его вклад тот же)
        project.lanes[0].clips[1].transition = .crossfade
        let plain = try mix(MixPlan.make(MashupTimeline.layout(project), clips: ["a": a, "b": b]))
        let probe = plan.items[1].start + 24_000
        #expect(plain[probe] - one[probe] > 0.15)
    }

    @Test func startingMidwayMatchesTheTail() throws {
        let a = try dc(seconds: 2)
        var project = MashupProject(title: "T", bpm: 120)
        project.lanes = [MashupLane(kind: .layer, name: "1", clips: [clip("a", seconds: 2, at: 1)])]
        let plan = MixPlan.make(project, clips: ["a": a])
        let whole = try mix(plan)
        let session = MixSession(plan: plan, startFrame: 50_000)
        let buffer = AVAudioPCMBuffer(pcmFormat: ClipRenderer.format, frameCapacity: 4_096)!
        _ = try session.render(into: buffer)
        #expect(abs(buffer.floatChannelData![0][0] - whole[50_000]) < 1e-6)
    }
}
