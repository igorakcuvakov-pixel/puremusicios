import Foundation

/// Вежливость предзагрузки к YouTube (решение 2026-12-08: домашний адрес уже попадал под бан Google, и фоновые
/// запросы были под подозрением). Всё, что предзагрузка просит у YouTube и YouTube Music, — ссылка, файл, страница
/// исполнителя или альбома — идёт сюда: строго по одному, после предыдущего — пауза `gap`, за скользящий час — не
/// больше `hourlyCap` запросов. Час исчерпан — запрос не делается вовсе (`run` → nil): тап добудет своё сам.
@MainActor
public final class PrefetchPacer {
    /// Пауза между концом одного запроса и началом следующего.
    public static let defaultGap: TimeInterval = 5
    /// Запросов за скользящий час (ссылка — 1, файл — 1, страница — 1): ≈ 20 треков в час с файлом.
    public static let defaultHourlyCap = 40
    static let hour: TimeInterval = 3_600

    public let gap: TimeInterval
    public let hourlyCap: Int
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Duration) async throws -> Void
    /// Начала запросов за последний час (по одному на единицу цены).
    private var starts: [Date] = []
    private var lastEnd: Date?
    private var running = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init(gap: TimeInterval = PrefetchPacer.defaultGap, hourlyCap: Int = PrefetchPacer.defaultHourlyCap,
                now: @escaping @Sendable () -> Date = { Date() },
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.gap = gap
        self.hourlyCap = hourlyCap
        self.now = now
        self.sleep = sleep
    }

    /// Запросов за последний час.
    public var spentThisHour: Int {
        prune()
        return starts.count
    }

    /// Когда можно следующий запрос цены cost: nil — сейчас; иначе — не раньше этой даты (пауза или исчерпан час).
    public func nextSlot(cost: Int = 1) -> Date? {
        prune()
        var slot: Date?
        if starts.count + cost > hourlyCap {
            // Освободится, когда из часа выйдет столько самых давних, сколько не хватает.
            let index = min(starts.count - 1, max(0, starts.count + cost - hourlyCap - 1))
            slot = starts.indices.contains(index) ? starts[index].addingTimeInterval(Self.hour) : nil
        }
        if let lastEnd {
            let ready = lastEnd.addingTimeInterval(gap)
            if ready > now() { slot = max(slot ?? ready, ready) }
        }
        return slot
    }

    /// Один запрос к YouTube (op). Ждёт своей очереди (по одному) и паузы после предыдущего; час исчерпан — nil,
    /// op не зовётся. Отмена во время ожидания — CancellationError.
    public func run<T>(cost: Int = 1, _ op: () async throws -> T) async throws -> T? {
        await acquire()
        defer { release() }
        try Task.checkCancellation()
        prune()
        guard starts.count + cost <= hourlyCap else { return nil }
        if let lastEnd {
            let wait = lastEnd.addingTimeInterval(gap).timeIntervalSince(now())
            if wait > 0 { try await sleep(.milliseconds(Int((wait * 1_000).rounded(.up)))) }
        }
        let date = now()
        starts.append(contentsOf: repeatElement(date, count: cost))
        return try await op()
    }

    private func prune() {
        let date = now()
        starts.removeAll { date.timeIntervalSince($0) >= Self.hour }
    }

    private func acquire() async {
        guard running else {
            running = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }    // очередь передаётся из `release`
    }

    private func release() {
        lastEnd = now()
        if waiters.isEmpty {
            running = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}
