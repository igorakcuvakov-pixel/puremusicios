import AVFoundation

/// Элемент, снятый с очереди, отпускает tap не сразу: `audioMix = nil` через 1 с (ресерч §3.1, S10.4).
/// Элемент, который к этому моменту снова (или всё ещё) в очереди, не трогается.
@MainActor
final class TapReleaser {
    static let delay: Duration = .seconds(1)

    private let isQueued: @MainActor (AVPlayerItem) -> Bool
    /// Для тестов: сколько элементов уже отпущено.
    private(set) var releasedCount = 0

    init(isQueued: @escaping @MainActor (AVPlayerItem) -> Bool) {
        self.isQueued = isQueued
    }

    func retire(_ items: [AVPlayerItem]) {
        let withMix = items.filter { $0.audioMix != nil }
        guard !withMix.isEmpty else { return }
        Task { [weak self] in
            try? await Task.sleep(for: Self.delay)
            self?.release(withMix)
        }
    }

    private func release(_ items: [AVPlayerItem]) {
        for item in items where !isQueued(item) {
            item.audioMix = nil
            releasedCount += 1
        }
    }
}
