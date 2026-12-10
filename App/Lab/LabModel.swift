#if DEBUG
import AVFoundation
import Observation
import UIKit

@MainActor @Observable
final class LabModel {
    var log: [String] = []
    var busy = false
    private(set) var playable: [URL] = []
    @ObservationIgnored private let player = AVQueuePlayer()

    func run(_ title: String, _ work: @escaping @Sendable () throws -> LabRuns.Outcome) {
        busy = true
        log.append("▶︎ \(title)")
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try work() }
            }.value
            switch result {
            case .success(let outcome):
                log.append(contentsOf: outcome.lines)
                playable = outcome.playable
            case .failure(let error):
                log.append("✗ \(error)")
            }
            busy = false
        }
    }

    /// S4 асинхронный и долгий (сеть): строки журнала приходят по мере прогона и пишутся в Documents/s4-log.txt.
    func runS4() {
        guard !busy else { return }
        busy = true
        // Пока идёт S4, экран не гаснет: в фоне приложение засыпает, и прогон молча встаёт.
        UIApplication.shared.isIdleTimerDisabled = true
        log.append("▶︎ S4")
        let sink = S4Log { line in
            Task { @MainActor in self.log.append(line) }
        }
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                await S4Runs.gate(log: sink)
            }.value
            playable = outcome.playable
            busy = false
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    func playAll() {
        player.pause()
        player.removeAllItems()
        for url in playable {
            player.insert(AVPlayerItem(url: url), after: nil)
        }
        player.play()
    }
}
#endif
