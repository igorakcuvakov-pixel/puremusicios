import Foundation
import Observation

/// «Играть следующим» и «В конец очереди» (план 16, решение 12).
public enum QueuePlacement: Sendable, CaseIterable, Hashable {
    case next, last

    public var title: String {
        switch self {
        case .next: "Играть следующим"
        case .last: "В конец очереди"
        }
    }

    public var systemImage: String {
        switch self {
        case .next: "text.line.first.and.arrowtriangle.forward"
        case .last: "text.line.last.and.arrowtriangle.forward"
        }
    }

    /// Тост после нажатия: «Следующим: Let Down», «В конце очереди: Let Down».
    public func toast(_ title: String) -> String {
        switch self {
        case .next: "Следующим: \(title)"
        case .last: "В конце очереди: \(title)"
        }
    }
}

/// Короткий тост сверху, как у эквалайзера: 2,5 с, новый заменяет прежний и заново отсчитывает время.
@MainActor @Observable
public final class Notice {
    public struct Message: Equatable, Identifiable, Sendable {
        public let id: UUID
        public let text: String
    }

    public private(set) var message: Message?
    @ObservationIgnored private let seconds: Double
    @ObservationIgnored private var task: Task<Void, Never>?

    public init(seconds: Double = 2.5) {
        self.seconds = seconds
    }

    public func show(_ text: String) {
        task?.cancel()
        let message = Message(id: UUID(), text: text)
        self.message = message
        let seconds = self.seconds
        task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.message?.id == message.id else { return }
            self.message = nil
        }
    }

    public func dismiss() {
        task?.cancel()
        task = nil
        message = nil
    }
}
