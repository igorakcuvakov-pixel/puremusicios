import AVFoundation
import CoreML
import Foundation
#if os(iOS)
import os
#endif

/// Разделение трека на 4 стема (HTDemucs v4) с кэшем по id версии файла.
///
/// Конвейер — как `demucs.api.Separator` + `apply_model(shifts=0, split=True, overlap=0.25)`:
/// декод в 44,1 кГц стерео (временный CAF) → нормализация по моно-опоре → куски 7,8 с с перекрытием 25 % →
/// модель → треугольные веса → обратная нормализация → 4 CAF float32 → (если задан `StemEncoding`) сжатие
/// каждого стема, float32 удаляется → `<кэш>/<fileVersionID>/`.
/// Разделения идут по одному (актор); отмена задачи — между кусками, недоделанное удаляется.
/// Кэш — LRU: `markUsed` отмечает использование, `trimCache(capBytes:pinned:)` удаляет давно не нужные,
/// кроме закреплённых.
public actor StemSeparator {
    /// `Library/Caches/Stems` — система может вычистить кэш; тогда стемы просто считаются заново.
    public static var defaultCacheDirectory: URL {
        URL.cachesDirectory.appending(path: "Stems", directoryHint: .isDirectory)
    }

    /// Свободной памяти перед загрузкой модели, не меньше (iOS, `os_proc_available_memory`): пик S-M1 + запас.
    public static let requiredMemoryBytes: Int64 = 1_500_000_000
    /// Запас места сверх временного входа и стемов.
    static let diskMarginBytes: Int64 = 64_000_000

    public let cacheDirectory: URL
    public nonisolated let modelStore: ModelStore
    /// Сжатие стемов после разделения; nil — остаются float32.
    public nonisolated let encoding: StemEncoding?
    private let makeModel: @Sendable () async throws -> any SegmentSeparating
    private var model: (any SegmentSeparating)?
    /// Разделения строго по одному (актор реентерабелен на `await`): одна модель в памяти, один набор буферов.
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// Модель из бандла приложения; `.cpuAndGPU` — на переднем плане, `.cpuOnly` — в фоне (спека §3.4).
    /// ANE (`.all`, `.cpuAndNeuralEngine`) не использовать: на нём HTDemucs расходится с эталоном (S-M1).
    public init(modelStore: ModelStore = ModelStore(), cacheDirectory: URL = StemSeparator.defaultCacheDirectory,
                computeUnits: MLComputeUnits = .cpuAndGPU, encoding: StemEncoding? = nil) {
        self.cacheDirectory = cacheDirectory
        self.modelStore = modelStore
        self.encoding = encoding
        makeModel = {
            if let available = StemSeparator.availableMemory(), available < StemSeparator.requiredMemoryBytes {
                throw SeparationError.insufficientMemory(availableBytes: available,
                                                         requiredBytes: StemSeparator.requiredMemoryBytes)
            }
            return HTDemucsModel(model: try await modelStore.load(computeUnits: computeUnits))
        }
    }

    /// Тесты: своя модель куска.
    init(cacheDirectory: URL, encoding: StemEncoding? = nil,
         segmentModel: @escaping @Sendable () async throws -> any SegmentSeparating) {
        self.cacheDirectory = cacheDirectory
        modelStore = ModelStore(modelURL: nil)
        self.encoding = encoding
        makeModel = segmentModel
    }

    /// Готовые стемы из кэша или nil.
    public nonisolated func cachedStems(fileVersionID: String) -> Stems? {
        guard Self.isValidKey(fileVersionID) else { return nil }
        let directory = cacheDirectory.appending(path: fileVersionID, directoryHint: .isDirectory)
        guard let data = try? Data(contentsOf: directory.appending(path: "manifest.json")),
              let manifest = try? JSONDecoder().decode(StemManifest.self, from: data),
              manifest.version == 1, manifest.stems == Stem.allCases else { return nil }
        let stems = Stems(fileVersionID: fileVersionID, directory: directory, sampleRate: manifest.sampleRate,
                          frames: manifest.frames, codec: manifest.codec)
        for url in stems.urls.values where !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            return nil
        }
        return stems
    }

    /// Разделить файл (любой формат, который читает AVAudioFile). Есть в кэше — сразу из кэша.
    public func separate(fileURL: URL, fileVersionID: String,
                         progress: @escaping @Sendable (SeparationProgress) -> Void = { _ in }) async throws -> Stems {
        guard Self.isValidKey(fileVersionID) else { throw SeparationError.invalidCacheKey(fileVersionID) }
        if let cached = cachedStems(fileVersionID: fileVersionID) { return cached }
        await acquire()
        defer { release() }
        try Task.checkCancellation()
        if let cached = cachedStems(fileVersionID: fileVersionID) { return cached }   // пока ждали, сделал другой
        let fm = FileManager.default
        do { try fm.createDirectory(at: cacheDirectory, withIntermediateDirectories: true) } catch {
            throw SeparationError.writeFailed(error.localizedDescription)
        }
        try checkDisk(estimatedFrames: AudioIO.estimatedFrames(of: fileURL))

        let model = try await loadedModel()
        let work = cacheDirectory.appending(path: ".work-\(fileVersionID)-\(UUID().uuidString)", directoryHint: .isDirectory)
        do {
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            var frames = Int64(try await run(model: model, fileURL: fileURL, work: work, progress: progress))
            var sampleRate = AudioIO.sampleRate
            if let encoding {
                frames = try Self.encode(stemsIn: work, from: work, encoding: encoding)
                sampleRate = encoding.sampleRate
            }
            let manifest = StemManifest(model: ModelStore.modelName, checkpointSHA256: ModelStore.checkpointSHA256,
                                        sampleRate: sampleRate, frames: frames, stems: Stem.allCases,
                                        codec: encoding?.codec)
            try JSONEncoder().encode(manifest).write(to: work.appending(path: "manifest.json"), options: .atomic)
            let final = cacheDirectory.appending(path: fileVersionID, directoryHint: .isDirectory)
            if fm.fileExists(atPath: final.path(percentEncoded: false)) { try fm.removeItem(at: final) }
            try fm.moveItem(at: work, to: final)
            return Stems(fileVersionID: fileVersionID, directory: final, sampleRate: sampleRate, frames: frames,
                         codec: encoding?.codec)
        } catch {
            try? fm.removeItem(at: work)
            if error is SeparationError || error is CancellationError { throw error }
            throw SeparationError.writeFailed(error.localizedDescription)
        }
    }

    /// Удалить стемы одной версии файла (нет — не ошибка).
    public nonisolated func removeStems(fileVersionID: String) throws {
        guard Self.isValidKey(fileVersionID) else { throw SeparationError.invalidCacheKey(fileVersionID) }
        let directory = cacheDirectory.appending(path: fileVersionID, directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) else { return }
        try FileManager.default.removeItem(at: directory)
    }

    /// Стемы переезжают на новый ключ (перепаковка: тот же звук под новым `fileVersionID`). Нет папки со старым
    /// ключом или новый ключ уже занят — ничего не делает (`false`). Папка переименовывается целиком, манифест и
    /// дата последнего использования (LRU) сохраняются; сбой — исключение, стемы остаются на старом ключе целыми.
    @discardableResult
    public nonisolated func rekey(from oldID: String, to newID: String) throws -> Bool {
        try Self.rekey(in: cacheDirectory, from: oldID, to: newID)
    }

    /// То же без экземпляра: для тех, кому модель не нужна (`Repacker`).
    @discardableResult
    public static func rekey(in cacheDirectory: URL, from oldID: String, to newID: String) throws -> Bool {
        guard isValidKey(oldID) else { throw SeparationError.invalidCacheKey(oldID) }
        guard isValidKey(newID) else { throw SeparationError.invalidCacheKey(newID) }
        guard oldID != newID else { return false }
        let fm = FileManager.default
        let source = cacheDirectory.appending(path: oldID, directoryHint: .isDirectory)
        let target = cacheDirectory.appending(path: newID, directoryHint: .isDirectory)
        guard fm.fileExists(atPath: source.path(percentEncoded: false)),
              !fm.fileExists(atPath: target.path(percentEncoded: false)) else { return false }
        try fm.moveItem(at: source, to: target)
        return true
    }

    /// Сколько занимают стемы в кэше, байты.
    public nonisolated func cacheSizeBytes() -> Int64 { ModelStore.directorySize(cacheDirectory) }

    // MARK: - LRU и сжатие старых стемов

    /// Стемы одной версии в кэше: размер и последнее использование (дата `manifest.json`).
    public struct CacheEntry: Sendable, Equatable {
        public let fileVersionID: String
        public let sizeBytes: Int64
        public let lastUsed: Date
        /// nil — float32 без сжатия (или папка без манифеста).
        public let codec: String?
    }

    /// Отметить, что стемы версии пошли в работу (клип миксапа): LRU удалит их позже других.
    public nonisolated func markUsed(fileVersionID: String) {
        guard Self.isValidKey(fileVersionID) else { return }
        let manifest = cacheDirectory.appending(path: fileVersionID, directoryHint: .isDirectory)
            .appending(path: "manifest.json")
        try? FileManager.default.setAttributes([.modificationDate: Date()],
                                               ofItemAtPath: manifest.path(percentEncoded: false))
    }

    /// Готовые папки кэша (без рабочих `.work-…`). Папка без манифеста — недоделанная: последнее использование
    /// «никогда», LRU уберёт её первой.
    public nonisolated func cacheEntries() -> [CacheEntry] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: cacheDirectory.path(percentEncoded: false)) else {
            return []
        }
        return names.filter(Self.isValidKey).compactMap { name in
            let directory = cacheDirectory.appending(path: name, directoryHint: .isDirectory)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: directory.path(percentEncoded: false), isDirectory: &isDirectory),
                  isDirectory.boolValue else { return nil }
            let manifestURL = directory.appending(path: "manifest.json")
            let date = (try? manifestURL.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            let manifest = (try? Data(contentsOf: manifestURL)).flatMap { try? JSONDecoder().decode(StemManifest.self, from: $0) }
            return CacheEntry(fileVersionID: name, sizeBytes: ModelStore.directorySize(directory), lastUsed: date,
                              codec: manifest?.codec)
        }
    }

    /// LRU: пока стемы занимают больше `capBytes`, удаляются давно не использованные, кроме `pinned`
    /// (стемы, на которые ссылаются проекты). Закреплённые не удаляются, даже если лимит так и не достигнут.
    /// Возвращает удалённые id.
    @discardableResult
    public nonisolated func trimCache(capBytes: Int64, pinned: Set<String>) -> [String] {
        let entries = cacheEntries()
        var total = entries.reduce(Int64(0)) { $0 + $1.sizeBytes }
        guard total > capBytes else { return [] }
        var removed: [String] = []
        for entry in entries.sorted(by: { $0.lastUsed < $1.lastUsed }) where total > capBytes {
            guard !pinned.contains(entry.fileVersionID) else { continue }
            if (try? removeStems(fileVersionID: entry.fileVersionID)) != nil {
                total -= entry.sizeBytes
                removed.append(entry.fileVersionID)
            }
        }
        return removed
    }

    /// Сжать стемы, разделённые до появления сжатия (float32 без `codec`), тем же `encoding`: каждая версия —
    /// в стороне, затем подмена папки. Разделения ждут (одна тяжёлая работа за раз). Возвращает число сжатых.
    public func compactLegacyStems() async -> Int {
        guard let encoding else { return 0 }
        var compacted = 0
        for entry in cacheEntries() where entry.codec == nil {
            if Task.isCancelled { break }
            await acquire()
            let ok = (try? recode(fileVersionID: entry.fileVersionID, encoding: encoding)) ?? false
            release()
            if ok { compacted += 1 }
        }
        return compacted
    }

    /// Сжать одну папку float32. false — сжимать нечего (уже сжато или нет манифеста).
    private func recode(fileVersionID: String, encoding: StemEncoding) throws -> Bool {
        let fm = FileManager.default
        let directory = cacheDirectory.appending(path: fileVersionID, directoryHint: .isDirectory)
        guard let data = try? Data(contentsOf: directory.appending(path: "manifest.json")),
              var manifest = try? JSONDecoder().decode(StemManifest.self, from: data), manifest.codec == nil,
              manifest.stems == Stem.allCases else { return false }
        let work = cacheDirectory.appending(path: ".work-recode-\(fileVersionID)-\(UUID().uuidString)",
                                            directoryHint: .isDirectory)
        do {
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            manifest.frames = try Self.encode(stemsIn: work, from: directory, encoding: encoding)
            manifest.sampleRate = encoding.sampleRate
            manifest.codec = encoding.codec
            try JSONEncoder().encode(manifest).write(to: work.appending(path: "manifest.json"), options: .atomic)
            // Подмена: открытые читатели старых файлов дочитают их (файлы живы, пока открыты).
            let trash = cacheDirectory.appending(path: ".trash-\(UUID().uuidString)", directoryHint: .isDirectory)
            try fm.moveItem(at: directory, to: trash)
            do {
                try fm.moveItem(at: work, to: directory)
            } catch {
                try? fm.moveItem(at: trash, to: directory)
                throw error
            }
            try? fm.removeItem(at: trash)
            return true
        } catch {
            try? fm.removeItem(at: work)
            throw error
        }
    }

    /// Сжать 4 стема из `source` в `destination` (может совпадать: тогда float32 заменяется сжатым).
    /// float32 удаляется только после удачного сжатия своего стема. Возвращает длину сжатого стема в кадрах.
    static func encode(stemsIn destination: URL, from source: URL, encoding: StemEncoding) throws -> Int64 {
        let fm = FileManager.default
        var frames: Int64?
        for stem in Stem.allCases {
            try Task.checkCancellation()
            let input = source.appending(path: "\(stem.rawValue).caf")
            let output = destination.appending(path: "\(stem.rawValue).caf")
            let temp = destination.appending(path: "\(stem.rawValue).encoding.caf")
            do {
                try encoding.encode(input, temp)
                if source == destination { try fm.removeItem(at: input) }
                if fm.fileExists(atPath: output.path(percentEncoded: false)) { try fm.removeItem(at: output) }
                try fm.moveItem(at: temp, to: output)
                let length = try AVAudioFile(forReading: output).length
                frames = min(frames ?? length, length)
            } catch {
                try? fm.removeItem(at: temp)
                throw SeparationError.writeFailed("сжатие стема «\(stem.title)» (\(encoding.codec)): \(error.localizedDescription)")
            }
        }
        return frames ?? 0
    }

    /// Выгрузить модель из памяти (следующее разделение загрузит снова).
    public func unloadModel() { model = nil }

    // MARK: - Конвейер

    private func acquire() async {
        guard busy else { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }

    private func loadedModel() async throws -> any SegmentSeparating {
        if let model { return model }
        let loaded = try await makeModel()
        model = loaded
        return loaded
    }

    private func run(model: any SegmentSeparating, fileURL: URL, work: URL,
                     progress: @Sendable (SeparationProgress) -> Void) async throws -> Int {
        let inputURL = work.appending(path: "input.caf")
        let decoded = try AudioIO.decode(fileURL, into: inputURL)
        let frames = decoded.frames
        let plan = ChunkPlan(frames: frames, segment: model.segment)
        let weights = plan.weights()
        let mean = Float(decoded.mean)
        let std = Float(decoded.std) + 1e-8          // demucs.api: ref.std() + 1e-8
        progress(SeparationProgress(completedChunks: 0, totalChunks: plan.count))

        let input = try AudioIO.open(inputURL)
        let writers = try Stem.allCases.map { stem in
            do {
                return try AVAudioFile(forWriting: work.appending(path: "\(stem.rawValue).caf"),
                                       settings: AudioIO.cafSettings, commonFormat: .pcmFormatFloat32, interleaved: false)
            } catch {
                throw SeparationError.writeFailed(error.localizedDescription)
            }
        }
        var ola = OverlapAdd(channels: 8, segment: plan.segment)
        let write: (Int, Int, [Float]) throws -> Void = { _, count, planar in
            try Self.write(planar: planar, count: count, mean: mean, std: std, to: writers)
        }

        for (k, offset) in plan.offsets.enumerated() {
            try Task.checkCancellation()
            let window = plan.inputWindow(at: offset)
            var mix = try AudioIO.readWindow(input, frames: frames, start: window.start, count: plan.segment)
            // Нормализуется только звук трека: нули за краями остаются нулями (как pad после нормализации).
            let lo = max(0, -window.start), hi = min(plan.segment, frames - window.start)
            for c in 0..<2 where lo < hi {
                for i in (c * plan.segment + lo)..<(c * plan.segment + hi) { mix[i] = (mix[i] - mean) / std }
            }
            let out = try await model.separate(mix: mix)
            try Task.checkCancellation()
            precondition(out.count == 8 * plan.segment)
            try ola.advance(to: offset, emit: write)
            out.withUnsafeBufferPointer { o in
                ola.add(planar: o.baseAddress! + window.trimLeft, stride: plan.segment,
                        length: plan.chunkLength(at: offset), weights: weights)
            }
            progress(SeparationProgress(completedChunks: k + 1, totalChunks: plan.count))
        }
        try ola.finish(end: frames, emit: write)
        for writer in writers { writer.close() }
        input.close()
        try FileManager.default.removeItem(at: inputURL)
        return frames
    }

    private static func write(planar: [Float], count: Int, mean: Float, std: Float, to writers: [AVAudioFile]) throws {
        let buffer = AVAudioPCMBuffer(pcmFormat: AudioIO.stereoFormat, frameCapacity: AVAudioFrameCount(count))!
        buffer.frameLength = AVAudioFrameCount(count)
        for (s, writer) in writers.enumerated() {
            planar.withUnsafeBufferPointer { p in
                for c in 0..<2 {
                    let src = p.baseAddress! + (s * 2 + c) * count
                    let dst = buffer.floatChannelData![c]
                    for i in 0..<count { dst[i] = src[i] * std + mean }
                }
            }
            do { try writer.write(from: buffer) } catch { throw SeparationError.writeFailed(error.localizedDescription) }
        }
    }

    // MARK: - Проверки

    private func checkDisk(estimatedFrames: Int) throws {
        // Временный вход (2 канала) + 4 стема (8 каналов), float32.
        let required = Int64(estimatedFrames) * 10 * 4 + Self.diskMarginBytes
        let values = try? cacheDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let available = values?.volumeAvailableCapacityForImportantUsage, available < required {
            throw SeparationError.insufficientDisk(availableBytes: available, requiredBytes: required)
        }
    }

    static func availableMemory() -> Int64? {
        #if os(iOS)
        return Int64(os_proc_available_memory())
        #else
        return nil
        #endif
    }

    /// Ключ — одно имя папки: без «/», не «.»/«..», без скрытых имён.
    static func isValidKey(_ key: String) -> Bool {
        !key.isEmpty && key.count <= 200 && !key.hasPrefix(".") && !key.contains("/") && !key.contains(":")
            && !key.contains("\0")
    }
}
