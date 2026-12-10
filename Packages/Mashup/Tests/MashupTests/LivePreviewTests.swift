import AVFoundation
import Foundation
import Library
import Testing
@testable import Mashup

/// Живое превью: план по дорожкам, громкости дорожек, правки на ходу без перезапуска, граф с плеером
/// на дорожку (офлайн, тот же граф, что в превью).
@Suite(.serialized, .cleansTemp)
struct LivePreviewTests {
    let mixer = MixerTests()

    func twoLanes() -> MashupProject {
        var project = MashupProject(title: "T", bpm: 120)
        project.lanes = [
            MashupLane(id: "L1", kind: .layer, name: "1", gainDB: -6,
                       clips: [mixer.clip("a", seconds: 2, gain: -3)]),
            MashupLane(id: "L2", kind: .layer, name: "2", clips: [mixer.clip("b", seconds: 2, at: 1)]),
        ]
        return project
    }

    func render(_ session: MixSession, chunks: Int) throws -> [Float] {
        let buffer = AVAudioPCMBuffer(pcmFormat: ClipRenderer.format, frameCapacity: 4_096)!
        var out: [Float] = []
        for _ in 0..<chunks {
            guard try session.render(into: buffer) > 0 else { break }
            out += UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
        }
        return out
    }

    @Test func livePlanKeepsMutedLanesAndLeavesLaneGainToThePlayer() throws {
        let a = try mixer.dc(0.2, seconds: 2), b = try mixer.dc(0.2, seconds: 2)
        var project = twoLanes()
        project.lanes[1].mute = true
        let plan = MixPlan.make(project, clips: ["a": a, "b": b], live: true)
        #expect(plan.items.map(\.clipID) == ["a", "b"] && plan.laneIDs == ["L1", "L2"])
        #expect(abs(plan.items[0].gain - Float(pow(10, -3.0 / 20))) < 1e-6)   // без −6 дорожки
        #expect(plan.lane("L2").items.map(\.clipID) == ["b"] && plan.lane("L2").totalFrames == plan.totalFrames)
        let volumes = MixPlan.laneVolumes(project)
        #expect(abs(volumes["L1"]! - Float(pow(10, -6.0 / 20))) < 1e-6 && volumes["L2"] == 0)
        project.lanes[1].mute = false
        project.lanes[1].solo = true
        #expect(MixPlan.laneVolumes(project) == ["L1": 0, "L2": 1])
    }

    /// Сумма дорожек × громкости плееров = сведение рендера (ниже потолка лимитера): превью = файл до лимитера.
    @Test func laneSumMatchesTheFileMixBelowTheLimiter() throws {
        let a = try mixer.dc(0.2, seconds: 2), b = try mixer.dc(0.2, seconds: 2)
        let project = twoLanes()
        let file = try mixer.mix(MixPlan.make(project, clips: ["a": a, "b": b]))
        let live = MixPlan.make(project, clips: ["a": a, "b": b], live: true)
        let volumes = MixPlan.laneVolumes(project)
        var sum = [Float](repeating: 0, count: live.totalFrames)
        for id in live.laneIDs {
            let lane = try render(MixSession(plan: live.lane(id), limited: false), chunks: 1_000)
            #expect(lane.count == live.totalFrames)
            for i in lane.indices { sum[i] += lane[i] * volumes[id]! }
        }
        #expect(file.count == sum.count)
        #expect(zip(file, sum).allSatisfy { abs($0 - $1) < 1e-6 })
    }

    /// Гейн клипа меняется на ходу: следующий кусок уже с ним, позиция не сбрасывается.
    @Test func clipGainEditAppliesToTheNextBufferWithoutRestart() throws {
        let a = try mixer.dc(0.2, seconds: 2), b = try mixer.dc(0.2, seconds: 2)
        var project = twoLanes()
        let clips = ["a": a, "b": b]
        let session = MixSession(plan: MixPlan.make(project, clips: clips, live: true).lane("L1"), limited: false)
        let before = try render(session, chunks: 2)
        #expect(abs(before[6_000] - 0.2 * Float(pow(10, -3.0 / 20))) < 1e-5)

        project.lanes[0].clips[0].gainDB = -9
        project.lanes[0].clips[0].fadeOutBeats = 1
        #expect(session.update(MixPlan.make(project, clips: clips, live: true).lane("L1")))
        #expect(session.position == 8_192)
        let after = try render(session, chunks: 1)
        #expect(abs(after[100] - 0.2 * Float(pow(10, -9.0 / 20))) < 1e-5)

        // Структура (клип сдвинут) — не на ходу.
        project.lanes[0].clips[0].atBeat = 2
        #expect(!session.update(MixPlan.make(project, clips: clips, live: true).lane("L1")))
    }

    @Test func reusingPreparedClipsOnlyForSoundPreservingEdits() throws {
        let a = try mixer.dc(0.2, seconds: 2), b = try mixer.dc(0.2, seconds: 2)
        let project = MashupTimeline.layout(twoLanes())
        let prepared = Dictionary(uniqueKeysWithValues: project.lanes.flatMap(\.clips).map { clip in
            (clip.id, PreparedClip(key: ClipAudioKey(clip: clip), url: clip.id == "a" ? a.url : b.url,
                                   frames: clip.id == "a" ? a.frames : b.frames))
        })
        let live = LivePlan(plan: MixPlan.make(project, clips: prepared.mapValues { ($0.url, $0.frames) }, live: true),
                            clips: prepared)

        var edited = project
        edited.lanes[0].gainDB = -12
        edited.lanes[1].mute = true
        edited.lanes[0].clips[0].gainDB = 3
        edited.lanes[0].clips[0].fadeInBeats = 2
        let reused = try #require(live.reusing(edited))
        #expect(reused.plan.hasSameShape(as: live.plan))

        var trimmed = project
        trimmed.lanes[0].clips[0].outSeconds = 1.5
        #expect(live.reusing(trimmed) == nil)
        var pitched = project
        pitched.lanes[1].clips[0].pitchSemitones = 2
        #expect(live.reusing(pitched) == nil)
        var stems = project
        stems.lanes[1].clips[0].stems = ["vocals"]
        #expect(live.reusing(stems) == nil)
        var removed = project
        removed.lanes[1].clips = []
        let fewer = try #require(live.reusing(removed))
        #expect(!fewer.plan.hasSameShape(as: live.plan))
    }

    /// Граф превью офлайн: по плееру на дорожку → сумма → стиль (в обходе) → лимитер. Дорожки подключаются до старта
    /// движка, как в превью. Громкость дорожки и мастер слышны в следующем цикле рендера — без новых буферов.
    @Test func laneVolumeAndMuteApplyOnTheNextRenderCycle() throws {
        let graph = LiveMixGraph()
        try graph.engine.enableManualRenderingMode(.offline, format: ClipRenderer.format, maximumFrameCount: 4_096)
        let format = ClipRenderer.format
        let players = try graph.addLanes(["L1", "L2"])
        try graph.start()
        defer { graph.stop() }
        for player in players {
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000)!
            buffer.frameLength = 48_000
            for c in 0..<2 { for i in 0..<48_000 { buffer.floatChannelData![c][i] = 0.2 } }
            player.scheduleBuffer(buffer)
        }
        graph.setVolumes(["L1": 1, "L2": 1], master: 1)
        graph.play(players)
        let out = AVAudioPCMBuffer(pcmFormat: graph.engine.manualRenderingFormat, frameCapacity: 4_096)!
        func tail() throws -> Float {
            #expect(try graph.engine.renderOffline(4_096, to: out) == .success)
            return out.floatChannelData![0][Int(out.frameLength) - 1]
        }
        _ = try tail()
        #expect(abs(try tail() - 0.4) < 0.01)
        graph.setVolumes(["L1": 0, "L2": 1], master: 1)       // mute дорожки 1
        #expect(abs(try tail() - 0.2) < 0.01)
        graph.setVolumes(["L1": 0, "L2": 0.5], master: 1)     // −6 dB дорожке 2
        #expect(abs(try tail() - 0.1) < 0.01)
        graph.setVolumes(["L1": 1, "L2": 0.5], master: 0.5)   // мастер −6 dB
        #expect(abs(try tail() - 0.15) < 0.01)
        #expect(graph.lanes.map(\.id) == ["L1", "L2"])
        graph.removeLanes()
        #expect(graph.lanes.isEmpty)
    }
}
