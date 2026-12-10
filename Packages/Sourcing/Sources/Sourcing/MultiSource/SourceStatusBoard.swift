import Foundation
import Synchronization
import Core

/// Как источник ответил при последнем поиске — подпись под переключателем в Настройках.
public final class SourceStatusBoard: Sendable {
    private let notes = Mutex<[Provider: String]>([:])

    public init() {}

    /// nil — ответил; ошибка — запомнить почему нет.
    public func record(_ provider: Provider, error: Error?) {
        let note = error.map(Self.describe)
        notes.withLock { $0[provider] = note }
    }

    public func note(for provider: Provider) -> String? {
        notes.withLock { $0[provider] }
    }

    static func describe(_ error: Error) -> String {
        if (error as? URLError)?.code == .timedOut { return "не успел ответить при последнем поиске" }
        if let access = error as? SourceAccessError { return access.messageRU }
        return "не ответил при последнем поиске — проверь сеть"
    }
}
