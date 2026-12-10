import AVFoundation
import CoreML
import Foundation
import Testing
@testable import Separation

/// S-M1 на Mac: своя Core ML-конвертация против официальной PyTorch-модели на одних и тех же входах.
/// Идёт, только если на диске есть модель и эталон (`Tools/convert-htdemucs`, вне git):
/// - модель FP32 — `App/Resources/Models/htdemucs.mlpackage` (та, что в приложении), либо
///   `PLASTINKA_HTDEMUCS_DIR` — папка с `fp32/`, `fp16w/`, `fp16/htdemucs.mlpackage`;
/// - `PLASTINKA_HTDEMUCS_REF` — папка `reference.py` (clipA/clipB и эталонные стемы).
/// По умолчанию — scratch-папки потока mashml. Нет их — тесты пропускаются с этим сообщением.
@Suite(.serialized, .cleansTemp)
struct SeparationSmokeTests {
    static let scratch = ProcessInfo.processInfo.environment["PLASTINKA_SCRATCH"] ?? NSTemporaryDirectory()
    static let modelDir = URL(filePath: ProcessInfo.processInfo.environment["PLASTINKA_HTDEMUCS_DIR"]
        ?? "\(scratch)/mashml-model", directoryHint: .isDirectory)
    static let referenceDir = URL(filePath: ProcessInfo.processInfo.environment["PLASTINKA_HTDEMUCS_REF"]
        ?? "\(scratch)/mashml-ref", directoryHint: .isDirectory)

    /// Модель из репозитория — та, что идёт в приложение (FP32).
    static let bundledPackage = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "App/Resources/Models/htdemucs.mlpackage")

    static func package(_ precision: String) -> URL {
        if precision == "fp32", ProcessInfo.processInfo.environment["PLASTINKA_HTDEMUCS_DIR"] == nil,
           exists(bundledPackage) {
            return bundledPackage
        }
        return modelDir.appending(path: "\(precision)/htdemucs.mlpackage")
    }
    static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }
    static var hasReference: Bool { exists(referenceDir.appending(path: "clipA.ref.vocals.wav")) }
    static var hasFP32: Bool { exists(package("fp32")) && hasReference }
    static var hasAny: Bool { (exists(package("fp32")) || exists(package("fp16"))) && hasReference }

    static let skipMessage: Comment = "Нет модели или эталона S-M1 (PLASTINKA_HTDEMUCS_DIR / PLASTINKA_HTDEMUCS_REF) — смоук пропущен"

    struct Config: CustomTestStringConvertible, Sendable {
        let precision: String
        let units: MLComputeUnits
        var testDescription: String { "\(precision)/\(Self.name(units))" }
        static func name(_ u: MLComputeUnits) -> String {
            switch u {
            case .cpuOnly: "cpuOnly"
            case .cpuAndGPU: "cpuAndGPU"
            case .all: "all"
            case .cpuAndNeuralEngine: "cpuAndNE"
            @unknown default: "?"
            }
        }
    }

    /// Что идёт в приложение: FP32 на GPU (передний план) и на CPU (фон, спека §3.4). Прогон 2026-12-06 на Mac:
    /// чистый FP16 не годится (GPU: вокал 37,8 dB; CPU: 6,6 dB; `.all`/ANE: −27,7 dB), веса FP16 + счёт FP32
    /// (`--precision fp16w`) точны (≥ 65,7 dB), но на GPU держат 2,86 ГБ против 0,86 ГБ у FP32.
    /// Другие варианты: PLASTINKA_HTDEMUCS_PRECISIONS=fp16w,fp16.
    static let configs: [Config] = {
        let list = ProcessInfo.processInfo.environment["PLASTINKA_HTDEMUCS_PRECISIONS"]?
            .split(separator: ",").map(String.init) ?? ["fp32"]
        return list.flatMap { [Config(precision: $0, units: .cpuAndGPU), Config(precision: $0, units: .cpuOnly)] }
    }()

    /// Первый кусок clipA: STFT обвязки против torch-спектра и сырые выходы Core ML против ядра в torch.
    @Test(.enabled(if: hasFP32, skipMessage))
    func chunk0MatchesTorch() async throws {
        let ref = Self.referenceDir
        let segment = ChunkPlan.htdemucsSegment
        let mix = try Self.readF32(ref.appending(path: "clipA.chunk0.mix.f32"))
        let spec = try Self.readF32(ref.appending(path: "clipA.chunk0.spec.f32"))
        let wave = try Self.readF32(ref.appending(path: "clipA.chunk0.wave.f32"))
        let zout = try Self.readF32(ref.appending(path: "clipA.chunk0.zout.f32"))

        let stft = DemucsSTFT(nfft: 4096, hop: 1024, length: segment)
        let plane = stft.bins * stft.frames
        var mySpec = [Float](repeating: 0, count: 4 * plane)
        mix.withUnsafeBufferPointer { m in
            mySpec.withUnsafeMutableBufferPointer { s in
                for c in 0..<2 {
                    stft.forward(m.baseAddress! + c * segment, re: s.baseAddress! + 2 * c * plane,
                                 im: s.baseAddress! + (2 * c + 1) * plane)
                }
            }
        }
        let specSNR = STFTTests.snr(spec, mySpec)
        print("S-M1 chunk0: STFT vDSP против torch: \(Self.db(specSNR))")
        #expect(specSNR > 100)

        // torch: полный выход ядра = wave + ISTFT(zout), считаем ISTFT своей обвязкой (она сверена с torch отдельно).
        let torchFull = Self.assemble(wave: wave, zout: zout, stft: stft)
        let compiled = try await Self.compile(Self.package("fp32"))
        let model = try await ModelStore(modelURL: compiled).load(computeUnits: .cpuAndGPU)
        let core = HTDemucsModel(model: model)
        let mine = try await core.separate(mix: mix)
        for (s, stem) in Stem.allCases.enumerated() {
            let range = (s * 2 * segment)..<((s + 1) * 2 * segment)
            let snr = STFTTests.snr(Array(torchFull[range]), Array(mine[range]))
            print("S-M1 chunk0 fp32/cpuAndGPU \(stem.rawValue): \(Self.db(snr))")
            #expect(snr >= 30)
        }
    }

    /// Весь конвейер на clipA (20 с) и clipB (13,3 с) против `apply_model(shifts=0, overlap=0.25)`; время и память.
    @Test(.enabled(if: hasAny, skipMessage), arguments: configs)
    func separateMatchesPyTorch(config: Config) async throws {
        let pkg = Self.package(config.precision)
        guard Self.exists(pkg) else {
            print("S-M1 \(config.testDescription): нет \(pkg.path) — пропуск")
            return
        }
        let compiled = try await Self.compile(pkg)
        let cache = TempFiles.url("stems")
        let separator = StemSeparator(modelStore: ModelStore(modelURL: compiled), cacheDirectory: cache,
                                      computeUnits: config.units)
        var totalAudio = 0.0, totalWall = 0.0, worst = Double.infinity
        for clip in ["clipA", "clipB"] {
            let monitor = FootprintMonitor()
            monitor.start()
            let started = Date()
            let stems = try await separator.separate(fileURL: Self.referenceDir.appending(path: "\(clip).wav"),
                                                     fileVersionID: "\(clip)-\(config.precision)")
            let wall = Date().timeIntervalSince(started)
            let peak = monitor.stop()
            totalAudio += stems.duration
            totalWall += wall
            var line = "S-M1 \(config.testDescription) \(clip) (\(String(format: "%.1f", stems.duration)) с):"
            for stem in Stem.allCases {
                let mine = try Self.readAudio(stems.url(for: stem))
                let ref = try Self.readAudio(Self.referenceDir.appending(path: "\(clip).ref.\(stem.rawValue).wav"))
                #expect(mine.count == ref.count)
                let snr = STFTTests.snr(ref, mine)
                worst = min(worst, snr)
                line += " \(stem.rawValue) \(Self.db(snr))"
            }
            line += String(format: " · %.2f с · пик footprint %.2f ГБ", wall, Double(peak) / 1e9)
            print(line)
        }
        print(String(format: "S-M1 %@: %.1f с на минуту звука, худший стем %@", config.testDescription,
                     totalWall / totalAudio * 60, Self.db(worst)))
        #expect(worst >= 30, "S-M1: согласие с PyTorch ниже 30 dB")
        await separator.unloadModel()
    }

    // MARK: - Помощники

    static func db(_ v: Double) -> String { v.isInfinite ? "∞ dB" : String(format: "%.1f dB", v) }

    static func compile(_ pkg: URL) async throws -> URL {
        let compiled = try await MLModel.compileModel(at: pkg)
        let kept = TempFiles.url("htdemucs", suffix: ".mlmodelc")
        try FileManager.default.moveItem(at: compiled, to: kept)
        return kept
    }

    static func readF32(_ url: URL) throws -> [Float] {
        let data = try Data(contentsOf: url)
        return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    /// Файл целиком, планарно [L…, R…].
    static func readAudio(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let n = Int(file.length)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(n))!
        try file.read(into: buffer)
        let channels = Int(file.processingFormat.channelCount)
        var out = [Float]()
        out.reserveCapacity(channels * n)
        for c in 0..<channels { out.append(contentsOf: UnsafeBufferPointer(start: buffer.floatChannelData![c], count: n)) }
        return out
    }

    static func assemble(wave: [Float], zout: [Float], stft: DemucsSTFT) -> [Float] {
        let segment = stft.length, plane = stft.bins * stft.frames
        var out = wave
        var spectral = [Float](repeating: 0, count: segment)
        zout.withUnsafeBufferPointer { z in
            for s in 0..<4 {
                for c in 0..<2 {
                    stft.inverse(re: z.baseAddress! + (s * 4 + c * 2) * plane,
                                 im: z.baseAddress! + (s * 4 + c * 2 + 1) * plane, rowStride: stft.frames, out: &spectral)
                    for i in 0..<segment { out[(s * 2 + c) * segment + i] += spectral[i] }
                }
            }
        }
        return out
    }
}

/// Пик `phys_footprint` процесса за время замера (опрос каждые 20 мс).
final class FootprintMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var peak: UInt64 = 0
    private var running = false
    private var thread: Thread?

    static func current() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }

    func start() {
        lock.withLock { running = true; peak = Self.current() }
        let t = Thread { [self] in
            while lock.withLock({ running }) {
                let now = Self.current()
                lock.withLock { peak = max(peak, now) }
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
        thread = t
        t.start()
    }

    func stop() -> UInt64 {
        lock.withLock {
            running = false
            peak = max(peak, Self.current())
            return peak
        }
    }
}
