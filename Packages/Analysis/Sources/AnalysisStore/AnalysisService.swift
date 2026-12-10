import Analysis
import Core
import Dispatch
import Foundation
import Library
import Synchronization

/// Анализ по требованию (трек впервые попал в миксап) и фоновый догон старых треков (спека миксапов §3.3).
/// Догон: по одной версии, низкий приоритет, отменяется отменой задачи; продолжение — по базе (что уже записано,
/// второй раз не считается). Нечитаемые файлы пропускаются до конца сессии, причина — в debug.log.
public final class AnalysisService: Sendable {
    public let store: LibraryStore

    public init(store: LibraryStore) {
        self.store = store
    }

    /// Анализ версии: из базы, а если его нет — посчитать сейчас (≈ 1 с на 4 минуты) и записать.
    public func analysis(fileVersionID: String, trackID: String) async throws -> TrackAnalysis {
        if let stored = try store.trackAnalysis(fileVersionID: fileVersionID) { return stored }
        guard let path = try store.fileVersionPath(id: fileVersionID) else {
            throw LibraryError.trackNotFound(trackID)
        }
        let url = store.paths.url(forRelativePath: path)
        let analysis = try await Self.offload(qos: .userInitiated) { isCancelled in
            try AudioAnalyzer.analyze(url: url, isCancelled: isCancelled)
        }
        try store.save(analysis, fileVersionID: fileVersionID, trackID: trackID)
        // Сохранённая строка могла унаследовать ручные правки прежней версии — читаем, что легло.
        return try store.trackAnalysis(fileVersionID: fileVersionID) ?? analysis
    }

    /// Фоновый догон до конца очереди или до отмены. `progress` — сколько версий осталось (после каждой).
    /// Возвращает число проанализированных версий.
    @discardableResult
    public func backfill(pause: Duration = .milliseconds(250),
                         progress: @Sendable (Int) -> Void = { _ in }) async -> Int {
        var skipped: Set<String> = []
        var done = 0
        while !Task.isCancelled {
            let next: PendingAnalysis
            do {
                guard let first = try store.filesNeedingAnalysis(limit: 1, excluding: skipped).first else { break }
                next = first
            } catch {
                DebugLog.append("analysis backfill stage=read error=\(String(reflecting: error))", paths: store.paths)
                break
            }
            let url = store.paths.url(forRelativePath: next.relativePath)
            do {
                let analysis = try await Self.offload(qos: .background) { isCancelled in
                    try AudioAnalyzer.analyze(url: url, isCancelled: isCancelled)
                }
                try store.save(analysis, fileVersionID: next.fileVersionID, trackID: next.trackID)
                done += 1
            } catch AnalysisError.cancelled {
                break
            } catch {
                skipped.insert(next.fileVersionID)
                DebugLog.append("analysis backfill \(next.fileVersionID) error=\(String(reflecting: error))",
                                paths: store.paths)
            }
            progress((try? store.analysisBacklogCount()) ?? 0)
            try? await Task.sleep(for: pause)
        }
        return done
    }

    /// Синхронная работа вне пула Swift Concurrency; отмена задачи видна работе через `isCancelled`.
    static func offload<T: Sendable>(qos: DispatchQoS.QoSClass,
                                     _ work: @escaping @Sendable (_ isCancelled: () -> Bool) throws -> T) async throws -> T {
        let flag = CancelFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: qos).async {
                    continuation.resume(with: Result { try work { flag.isSet } })
                }
            }
        } onCancel: {
            flag.set()
        }
    }
}

final class CancelFlag: Sendable {
    private let value = Atomic<Bool>(false)

    var isSet: Bool { value.load(ordering: .relaxed) }

    func set() { value.store(true, ordering: .relaxed) }
}
