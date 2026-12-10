import Core
import Foundation
import Library
import Testing
@testable import Mashup

/// Перемотка живого превью на настоящем движке (дорожка −120 дБ — не слышно): во время звучания — сразу с новой
/// доли, без повторной подготовки клипов; во время подготовки — старт с новой доли; стоп оставляет плейхед на месте.
@MainActor @Suite(.serialized, .cleansTemp)
struct PreviewSeekTests {
    /// Минута клик-трека 120 BPM целиком в цепочке: 120 долей проекта, 2 доли в секунду.
    func setup() throws -> (MashupPreview, MashupProject) {
        let store = try LibraryStore(paths: StoragePaths(root: TempFiles.url("mx-lib")))
        let id = try TestAudio.addTrack(store, version: "va", title: "Альфа", bpm: 120, seconds: 60, providerID: "a")
        var project = MashupProject(title: "П", bpm: 120)
        project.lanes = [MashupLane(kind: .chain, name: "Цепочка", gainDB: -120, clips: [
            MashupClip(sourceTrackID: id, sourceFileVersionID: "va", sourceTitle: "Альфа", sourceArtist: nil,
                       inSeconds: 0, outSeconds: 60, atBeat: 0, sourceBPM: 120),
        ])]
        let preview = MashupPreview(workspace: MashupWorkspace(store: store,
                                                               renderer: ClipRenderer(cacheDirectory: TempFiles.url("clips"))))
        return (preview, MashupTimeline.layout(project))
    }

    func waitPlaying(_ preview: MashupPreview) async throws {
        for _ in 0..<250 {
            if preview.state == .playing { return }
            if case .failed(let message) = preview.state {
                Issue.record("превью упало: \(message)")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("превью не заиграло: \(preview.state)")
    }

    @Test func seekWhilePlayingJumpsThereWithoutPreparingAgain() async throws {
        let (preview, project) = try setup()
        defer { preview.stop() }
        preview.play(project, fromBeats: 0)
        try await waitPlaying(preview)
        preview.seek(toBeats: 80)
        #expect(preview.state == .playing)   // без «Готовлю клипы…»
        #expect(preview.positionBeats == 80)
        try await Task.sleep(for: .milliseconds(400))
        let now = preview.positionBeats
        #expect(now >= 80 && now < 86, "плейхед после перемотки: \(now)")
        preview.stop()
        #expect(preview.positionBeats >= 80)   // стоп оставляет плейхед на месте
    }

    @Test func seekDuringPreparationStartsFromTheNewBeat() async throws {
        let (preview, project) = try setup()
        defer { preview.stop() }
        preview.play(project, fromBeats: 0)
        #expect(preview.state == .preparing(done: 0, total: 0))
        preview.seek(toBeats: 60)
        #expect(preview.positionBeats == 60)
        try await waitPlaying(preview)
        try await Task.sleep(for: .milliseconds(300))
        let now = preview.positionBeats
        #expect(now >= 60 && now < 66, "плейхед после перемотки во время подготовки: \(now)")
    }

    @Test func seekWhenStoppedDoesNothing() throws {
        let (preview, _) = try setup()
        preview.seek(toBeats: 10)
        #expect(preview.state == .idle && preview.positionBeats == 0)
    }
}
