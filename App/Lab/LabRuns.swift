#if DEBUG
import AVFoundation
import Packer

enum LabError: Error {
    case missingFixture(String)
}

/// Прогоны шлюзов на устройстве. Вызываются не с главного потока.
enum LabRuns {
    struct Outcome: Sendable {
        var lines: [String]
        var playable: [URL]
    }

    static var workDir: URL {
        let dir = URL.documentsDirectory.appending(path: "Lab", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func bundled(_ name: String, _ ext: String) throws -> URL {
        guard let url = Bundle.main.url(forResource: name, withExtension: ext) else {
            throw LabError.missingFixture("\(name).\(ext)")
        }
        return url
    }

    static func f(_ value: Double, _ digits: Int = 1) -> String {
        String(format: "%.\(digits)f", value)
    }

    /// S2: WebM → CAF без перекодирования, сравнение с эталоном ffmpeg.
    static func s2() throws -> Outcome {
        let stream = try WebMOpusDemuxer.demux(url: bundled("opus251-10s", "webm"))
        let out = workDir.appending(path: "remux.caf")
        let started = ContinuousClock.now
        try CAFWriter.writeOpus(stream, to: out)
        let elapsed = ContinuousClock.now - started
        let info = try CAFInspector.inspect(out)
        let seconds = try AudioDuration.seconds(of: out)
        let snr = DiagnosticSignals.snrDB(reference: try DiagnosticSignals.decodeAll(bundled("ref-opus251-10s", "wav")),
                                          test: try DiagnosticSignals.decodeAll(out))
        let pass = abs(seconds - 10) <= 0.020 && info.primingFrames == 312 && snr > 30
        return Outcome(lines: [
            "S2: \(stream.packets.count) пакетов, запись CAF за \(elapsed)",
            "  длительность \(f(seconds, 4)) с, priming \(info.primingFrames), remainder \(info.remainderFrames)",
            "  SNR к эталону ffmpeg: \(f(snr)) дБ",
            pass ? "S2 ✓ PASS — теперь «Играть» в AirPods" : "S2 ✗ FAIL",
        ], playable: [out])
    }

    /// S2+: моно и кадры 2,5/10/60 мс, оба режима cookie; по одной строке на случай.
    static func s2Variants() throws -> Outcome {
        let cases: [(name: String, seconds: Double)] = [
            ("opus251-10s", 10), ("opus-mono-5s", 5), ("opus-fd2.5-5s", 5),
            ("opus-fd10-5s", 5), ("opus-fd60-5s", 5),
        ]
        let modes: [(label: String, mode: OpusCookieMode)] = [(".apple", .apple), (".none", .none)]
        var lines = ["S2+: 5 фикстур × cookie .apple/.none"]
        var passed: [String: Int] = [:]
        var playable: [URL] = []
        for c in cases {
            let stream = try WebMOpusDemuxer.demux(url: bundled(c.name, "webm"))
            let reference = try DiagnosticSignals.decodeAll(bundled("ref-\(c.name)", "wav"))
            for m in modes {
                let out = workDir.appending(path: "s2plus-\(c.name)-\(m.label.dropFirst()).caf")
                try CAFWriter.writeOpus(stream, to: out, cookieMode: m.mode)
                let info = try CAFInspector.inspect(out)
                let seconds = try AudioDuration.seconds(of: out)
                let snr = DiagnosticSignals.snrDB(reference: reference, test: try DiagnosticSignals.decodeAll(out))
                let pass = abs(seconds - c.seconds) <= 0.020 && info.primingFrames == stream.head.preSkip && snr > 30
                if pass { passed[m.label, default: 0] += 1 }
                if m.mode == .apple { playable.append(out) }
                lines.append("  \(c.name) \(m.label): \(f(seconds, 4)) с, priming \(info.primingFrames), fpp \(info.framesPerPacket), SNR \(f(snr)) дБ \(pass ? "✓" : "✗")")
            }
        }
        lines.append("S2+ .apple: \(passed[".apple", default: 0])/5 ✓ · .none: \(passed[".none", default: 0])/5 ✓")
        return Outcome(lines: lines, playable: playable)
    }

    /// S1: лестница битрейтов на розовом шуме 20 с, стерео.
    static func s1() throws -> Outcome {
        let src = workDir.appending(path: "pink.wav")
        try DiagnosticSignals.writeWAV(channels: [DiagnosticSignals.pinkNoise(frames: 960_000, seed: 7),
                                                  DiagnosticSignals.pinkNoise(frames: 960_000, seed: 8)], to: src)
        var lines = ["S1: розовый шум 20 с, стерео"]
        var pass = true
        var urls: [URL] = []
        for kbps in [64, 96, 128, 160] {
            let started = ContinuousClock.now
            let r = try OpusEncoder.encode(source: src, to: workDir.appending(path: "s1-\(kbps).caf"), kbps: kbps)
            let elapsed = ContinuousClock.now - started
            let deviation = (r.kbps / Double(kbps) - 1) * 100
            pass = pass && abs(deviation) <= 10
            urls.append(r.url)
            lines.append("  \(kbps) → \(f(r.kbps)) kbps (\(deviation >= 0 ? "+" : "")\(f(deviation)) %), \(r.sizeBytes) Б, \(elapsed)")
        }
        lines.append(pass ? "S1 ✓ PASS" : "S1 ✗ FAIL")
        return Outcome(lines: lines, playable: urls)
    }

    /// Склейка: свип, разрезанный не на границе пакета, два отдельных CAF подряд в AVQueuePlayer.
    static func gapless() throws -> Outcome {
        let sweep = DiagnosticSignals.sweep(seconds: 6)
        let (a, b) = DiagnosticSignals.split(sweep, at: 144_123)
        let wa = workDir.appending(path: "gap-a.wav")
        let wb = workDir.appending(path: "gap-b.wav")
        try DiagnosticSignals.writeWAV(channels: [a, a], to: wa)
        try DiagnosticSignals.writeWAV(channels: [b, b], to: wb)
        let ca = try OpusEncoder.encode(source: wa, to: workDir.appending(path: "gap-a.caf"), kbps: 128)
        let cb = try OpusEncoder.encode(source: wb, to: workDir.appending(path: "gap-b.caf"), kbps: 128)
        return Outcome(lines: [
            "Склейка: свип 200→2000 Гц 6 с, разрез на 3,0026 с",
            "  A \(f(ca.durationSeconds, 4)) с + B \(f(cb.durationSeconds, 4)) с",
            "  «Играть» и слушать стык на 3 с: тон идёт ровно, без щелчка и паузы",
        ], playable: [ca.url, cb.url])
    }
}
#endif
