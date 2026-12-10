import Testing

/// Наборы движка, играющие в реальный вывод Mac (план 10b; копия из PlayerTests), — по одному тесту на весь процесс, а не только внутри
/// набора (`.serialized` разделяет лишь свои тесты). Движки в параллель делят выход и процессор: очередь движка
/// просыпается позже, и «позиция сразу после перемотки» уезжает на 100+ мс.
struct RealOutputTrait: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(for test: Test, testCase: Test.Case?,
                      performing function: @Sendable () async throws -> Void) async throws {
        guard testCase != nil else { return try await function() }    // уровень набора — без замка
        await RealOutputLock.shared.acquire()
        do {
            try await function()
        } catch {
            await RealOutputLock.shared.release()
            throw error
        }
        await RealOutputLock.shared.release()
    }
}

extension Trait where Self == RealOutputTrait {
    /// Один тест с реальным выводом за раз (по всему процессу тестов).
    static var realOutput: Self { RealOutputTrait() }
}

/// Замок FIFO для `RealOutputTrait`.
actor RealOutputLock {
    static let shared = RealOutputLock()
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        guard busy else {
            busy = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty {
            busy = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}
