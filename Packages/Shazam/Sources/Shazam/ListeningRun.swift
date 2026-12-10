import Foundation

/// Когда спрашивать сервис: по набранным секундам звука. Стандарт — 4, 8 и 12 с; на последней отметке запись кончается.
public struct AttemptSchedule: Equatable, Sendable {
    /// Секунды звука перед каждой попыткой, по возрастанию.
    public var marks: [Double]
    /// Меньше этого звука (поток кончился раньше первой отметки) — не спрашиваем: отпечаток слишком беден.
    public var minimumSeconds: Double

    public static let standard = AttemptSchedule(marks: [4, 8, 12], minimumSeconds: 3)

    public init(marks: [Double], minimumSeconds: Double) {
        self.marks = marks
        self.minimumSeconds = minimumSeconds
    }

    public var maxSeconds: Double { marks.last ?? 0 }
    public var maxSamples: Int { Self.samples(maxSeconds) }

    /// Пора ли следующая попытка: сделано `done`, набрано `captured` сэмплов. nil — ещё рано или попытки кончились.
    public func due(captured: Int, done: Int) -> Int? {
        guard done < marks.count, captured >= Self.samples(marks[done]) else { return nil }
        return done
    }

    /// Поток звука кончился раньше всех отметок (запись остановилась): ещё одна попытка по набранному — если звука не
    /// меньше минимума и он длиннее того, что уже спрашивали.
    public func finalAttempt(captured: Int, done: Int, lastAsked: Int) -> Bool {
        done < marks.count && captured >= Self.samples(minimumSeconds) && captured > lastAsked
    }

    static func samples(_ seconds: Double) -> Int { Int(seconds * Double(ShazamSignature.sampleRate)) }
}

/// Одно «Распознать»: звук с микрофона кусками (16 кГц моно) → попытки по расписанию → первое совпадение.
/// Каждая попытка — отпечаток всего набранного (вне главного потока) и один запрос. Попытки идут по очереди: пока
/// запрос в пути, звук копится в потоке, следующая попытка — на своей отметке. Нет сети — сразу ошибка;
/// сбой сервиса — пробуем на следующей отметке; кончились попытки — последняя причина (обычно «не узнал»).
/// Сомнительное совпадение (`doubtful`) до последней попытки не принимается: ждём следующую отметку; если дальше
/// уверенного нет — отдаём его. Отмена задачи — в любой момент (`CancellationError`).
public struct ListeningRun: Sendable {
    public enum Event: Equatable, Sendable {
        /// Набрано секунд звука.
        case captured(seconds: Double)
        /// Попытка номер n (с 1) по стольким секундам звука.
        case attempt(Int, seconds: Double)
        /// Попытка n: сервис не узнал (или не ответил) — ждём следующую отметку.
        case missed(Int)
    }

    public var schedule: AttemptSchedule
    public var sign: @Sendable ([Int16]) async -> ShazamSignature
    public var recognize: @Sendable (ShazamSignature) async throws -> ShazamOutcome

    public init(schedule: AttemptSchedule = .standard,
                sign: @escaping @Sendable ([Int16]) async -> ShazamSignature = ListeningRun.signDetached,
                recognize: @escaping @Sendable (ShazamSignature) async throws -> ShazamOutcome) {
        self.schedule = schedule
        self.sign = sign
        self.recognize = recognize
    }

    /// Отпечаток в отдельной задаче: главный поток его не ждёт.
    public static let signDetached: @Sendable ([Int16]) async -> ShazamSignature = { samples in
        await Task.detached(priority: .userInitiated) { SignatureGenerator.signature(of: samples) }.value
    }

    public func run(_ chunks: AsyncThrowingStream<[Int16], Error>,
                    events: @escaping @Sendable (Event) -> Void = { _ in }) async throws -> ShazamMatch {
        var samples: [Int16] = []
        samples.reserveCapacity(schedule.maxSamples)
        var done = 0
        var lastAsked = 0
        var reason = ShazamError.noMatch
        var doubtful: ShazamMatch?
        let rate = Double(ShazamSignature.sampleRate)

        func attempt(last: Bool) async throws -> ShazamMatch? {
            done += 1
            lastAsked = samples.count
            events(.attempt(done, seconds: Double(samples.count) / rate))
            let signature = await sign(samples)
            try Task.checkCancellation()
            do {
                switch try await recognize(signature) {
                case .match(let match, doubtful: false):
                    return match
                case .match(let match, doubtful: true):
                    if last { return match }
                    doubtful = match
                    reason = .noMatch
                case .noMatch:
                    reason = .noMatch
                }
            } catch ShazamError.offline {
                throw ShazamError.offline
            } catch let error as ShazamError {
                reason = error
            }
            try Task.checkCancellation()
            events(.missed(done))
            return nil
        }

        for try await chunk in chunks {
            try Task.checkCancellation()
            let room = schedule.maxSamples - samples.count
            if room > 0 { samples.append(contentsOf: chunk.prefix(room)) }
            events(.captured(seconds: Double(samples.count) / rate))
            while let index = schedule.due(captured: samples.count, done: done) {
                if let match = try await attempt(last: index == schedule.marks.count - 1) { return match }
            }
            if done >= schedule.marks.count { break }
        }
        try Task.checkCancellation()
        if schedule.finalAttempt(captured: samples.count, done: done, lastAsked: lastAsked),
           let match = try await attempt(last: true) {
            return match
        }
        if let doubtful { return doubtful }
        throw reason
    }
}
