import AVFoundation
import CSpike
import Foundation
import Packer

@MainActor
public enum S10 {
    /// Все автоматические замеры по порядку. Ошибка прогона — строка «error», остальные идут дальше.
    public static func runAll() async -> [S10Line] {
        let runs: [(String, @MainActor () async throws -> [S10Line])] = [
            ("S10.1", gapless), ("S10.2", streamFixture), ("S10.3", latency), ("S10.4", lifetime), ("S10.5", transient),
        ]
        var lines: [S10Line] = []
        for (id, run) in runs {
            do {
                lines += try await run()
            } catch {
                lines.append(S10Line(id, "error", "\(error)", false))
            }
        }
        return lines
    }

    /// S10.1 — склейка с tap. M1: кадры tap по элементам. M2: захват стыка против декодированного эталона.
    /// M3: зазор по часам плеера, с tap и без.
    public static func gapless() async throws -> [S10Line] {
        cs_reset()
        let dir = try SpikeFixtures.workDir()
        let pair = try SpikeFixtures.sweepPair(in: dir)
        let decodedA = try DiagnosticSignals.decodeAll(pair.a)[0]
        let decodedB = try DiagnosticSignals.decodeAll(pair.b)[0]
        let reference = decodedA + decodedB
        let seconds = Double(pair.framesA + pair.framesB) / 48_000 + 1.5
        let base = await Playback.play([AVPlayerItem(url: pair.a), AVPlayerItem(url: pair.b)], seconds: seconds)
        let sa = Playback.serial()
        let sb = Playback.serial()
        let items = [
            try await Playback.item(AVURLAsset(url: pair.a), serial: sa, mode: CS_PASSTHROUGH, captureBase: 0),
            try await Playback.item(AVURLAsset(url: pair.b), serial: sb, mode: CS_PASSTHROUGH,
                                    captureBase: Int64(pair.framesA)),
        ]
        let tapped = await Playback.play(items, seconds: seconds)
        let log = Playback.log()
        let framesA = log.filter { $0.item == sa }.reduce(0) { $0 + Int($1.frames) }
        let framesB = log.filter { $0.item == sb }.reduce(0) { $0 + Int($1.frames) }
        var lines = [
            S10Line("S10.1", "M1_framesA", "\(framesA)", framesA == pair.framesA),
            S10Line("S10.1", "M1_framesB", "\(framesB)", framesB == pair.framesB),
            S10Line("S10.1", "M2_decoded_frames", "\(decodedA.count)+\(decodedB.count)",
                    decodedA.count == pair.framesA && decodedB.count == pair.framesB),
        ]
        let j = pair.framesA
        let window = (j - 2_400)..<(j + 2_400)
        let snr = DiagnosticSignals.snrDB(reference: [Array(reference[window])], test: [Playback.capture(window)])
        let maxStep = zip(reference.dropFirst(), reference).map { abs($0 - $1) }.max() ?? 0
        let edge = Playback.capture((j - 1)..<(j + 1))
        let jump = abs(edge[1] - edge[0])
        lines.append(S10Line("S10.1", "M2_snr_dB", f(snr), snr >= 60))
        lines.append(S10Line("S10.1", "M2_jump_ratio", f(Double(jump / max(maxStep, 1e-9))), jump <= 1.5 * maxStep))
        let durationA = Double(pair.framesA) / 48_000
        if let gapBase = gap(base, durationA: durationA), let gapTap = gap(tapped, durationA: durationA) {
            lines.append(S10Line("S10.1", "M3_gap_base_ms", f(gapBase * 1_000), nil))
            lines.append(S10Line("S10.1", "M3_gap_tap_ms", f(gapTap * 1_000),
                                 abs(gapTap - gapBase) <= 0.002 && abs(gapTap) <= 0.005))
        } else {
            lines.append(S10Line("S10.1", "M3_gap", "нет данных для подгонки", false))
        }
        return lines
    }

    /// Зазор = t_host(B, 0) − t_host(A, конец): подгонка последней секунды A и первой секунды B.
    static func gap(_ samples: [TimelineSample], durationA: Double) -> Double? {
        let a = samples.filter { $0.item == 0 && $0.time >= durationA - 1 && $0.time < durationA - 0.02 }
            .map { (x: $0.host, y: $0.time) }
        let b = samples.filter { $0.item == 1 && $0.time > 0.02 && $0.time <= 1 }.map { (x: $0.host, y: $0.time) }
        guard let fa = Playback.fit(a), let fb = Playback.fit(b) else { return nil }
        return (-fb.b / fb.a) - ((durationA - fa.b) / fa.a)
    }

    /// S10.2 (d): AAC 44,1 кГц через spike-stream://.
    public static func streamFixture() async throws -> [S10Line] {
        cs_reset()
        let loader = StreamLoader(data: try Data(contentsOf: SpikeFixtures.aacFixture))
        return try await StreamCheck.run(label: "fixture") { loader.makeAsset() }
    }

    /// S10.3 — задержка смены параметра: громкость блока 0 ↔ −6 дБ каждые 2 с.
    public static func latency() async throws -> [S10Line] {
        cs_reset()
        let url = try SpikeFixtures.pink(seconds: 20, in: try SpikeFixtures.workDir())
        let serial = Playback.serial()
        let item = try await Playback.item(AVURLAsset(url: url), serial: serial, mode: CS_PASSTHROUGH)
        var published: [(version: UInt32, t0: Double)] = []
        var nextAt = 2.0
        let samples = await Playback.play([item], seconds: 20.5) { elapsed, _ in
            guard elapsed >= nextAt, nextAt < 19 else { return }
            let version = UInt32(published.count + 1)
            cs_set_gain_db(version % 2 == 1 ? -6 : 0, version)
            published.append((version, cs_now()))
            nextAt += 2
        }
        guard let clock = Playback.fit(samples.filter { $0.time > 0.5 }.map { (x: $0.host, y: $0.time) }) else {
            return [S10Line("S10.3", "fit", "нет данных", false)]
        }
        let log = Playback.log().filter { $0.item == serial && $0.start_frame != CS_NO_TIME }
        var delays: [Double] = []
        for p in published {
            guard let entry = log.first(where: { $0.version == p.version }) else { continue }
            let tauBuffer = Double(entry.start_frame) / 48_000
            let tauPlaying = clock.a * entry.host_s + clock.b
            delays.append((entry.host_s - p.t0) + (tauBuffer - tauPlaying))
        }
        delays.sort()
        guard let last = delays.last else { return [S10Line("S10.3", "changes", "0", false)] }
        let p95 = delays[max(0, min(delays.count - 1, Int((0.95 * Double(delays.count)).rounded(.up)) - 1))]
        return [
            S10Line("S10.3", "changes", "\(delays.count)", nil),
            S10Line("S10.3", "p95_ms", f(p95 * 1_000), p95 <= 0.3),
            S10Line("S10.3", "max_ms", f(last * 1_000), nil),
        ]
    }

    /// S10.4 — время жизни: 200 переходов по 250 мс, 20 перестроек по 3 элемента, audioMix = nil через 1 с.
    public static func lifetime() async throws -> [S10Line] {
        cs_reset()
        let urls = try SpikeFixtures.copies(in: try SpikeFixtures.workDir())
        let before = cs_phys_footprint()
        try await lifetimeRun(urls)
        try? await Task.sleep(for: .seconds(3))
        let after = cs_phys_footprint()
        let live = cs_live_contexts()
        let late = cs_process_after_finalize()
        let growth = (Double(after) - Double(before)) / 1_048_576
        return [
            S10Line("S10.4", "live_contexts", "\(live)", live == 0),
            S10Line("S10.4", "process_after_finalize", "\(late)", late == 0),
            S10Line("S10.4", "footprint_growth_MB", f(growth), growth <= 5),
        ]
    }

    /// Все ссылки на элементы и плеер живут только здесь: после выхода их не остаётся.
    static func lifetimeRun(_ urls: [URL]) async throws {
        var items: [AVPlayerItem] = []
        for url in urls {
            items.append(try await Playback.item(AVURLAsset(url: url), serial: Playback.serial(), mode: CS_PASSTHROUGH))
        }
        let player = AVQueuePlayer(items: items)
        player.isMuted = !Playback.audible
        items = []
        var retiring: [(item: AVPlayerItem, at: Double)] = []
        func retire(_ removed: [AVPlayerItem]) { retiring += removed.map { (item: $0, at: cs_now()) } }
        func release(force: Bool = false) {
            let now = cs_now()
            retiring.removeAll { entry in
                guard force || now - entry.at >= 1 else { return false }
                entry.item.audioMix = nil
                return true
            }
        }
        player.play()
        for _ in 0..<200 {
            try? await Task.sleep(for: .milliseconds(250))
            if let current = player.currentItem { retire([current]) }
            player.advanceToNextItem()
            release()
        }
        for _ in 0..<20 {
            let removed = player.items()
            player.removeAllItems()
            retire(removed)
            for url in urls.prefix(3) {
                let item = try await Playback.item(AVURLAsset(url: url), serial: Playback.serial(), mode: CS_PASSTHROUGH)
                player.insert(item, after: nil)
            }
            player.play()
            try? await Task.sleep(for: .milliseconds(250))
            release()
        }
        let removed = player.items()
        player.removeAllItems()
        retire(removed)
        player.pause()
        try? await Task.sleep(for: .seconds(1.1))
        release(force: true)
    }

    /// S10.5 — переходный процесс на стыке (LSC 105 Гц +10 дБ, −10 дБ) и чередование process на 50 стыках.
    public static func transient() async throws -> [S10Line] {
        cs_reset()
        let dir = try SpikeFixtures.workDir()
        let pair = try SpikeFixtures.sinePair(in: dir)
        let coeffs = SpikeDSP.lowShelf(freq: 105, gainDB: 10, q: 0.7, fs: 48_000)
        coeffs.withUnsafeBufferPointer { cs_set_biquad($0.baseAddress) }
        cs_set_gain_db(-10, 1)
        let items = [
            try await Playback.item(AVURLAsset(url: pair.a), serial: Playback.serial(), mode: CS_BIQUAD, captureBase: 0),
            try await Playback.item(AVURLAsset(url: pair.b), serial: Playback.serial(), mode: CS_BIQUAD,
                                    captureBase: Int64(pair.framesA)),
        ]
        _ = await Playback.play(items, seconds: Double(pair.framesA + pair.framesB) / 48_000 + 1.5)
        let source = try DiagnosticSignals.decodeAll(pair.a)[0] + DiagnosticSignals.decodeAll(pair.b)[0]
        let reference = SpikeDSP.filter(source, coeffs: coeffs, gainDB: -10)
        let j = pair.framesA
        let got = Playback.capture(j..<(j + 2_400))
        let peak = zip(got, reference[j..<(j + 2_400)]).map { abs($0 - $1) }.max() ?? 0
        let peakDB = 20 * log10(max(Double(peak), 1e-9))

        cs_reset()
        let chain = try SpikeFixtures.sineChain(in: dir)
        var serials: [UInt32] = []
        var chainItems: [AVPlayerItem] = []
        for url in chain {
            let serial = Playback.serial()
            serials.append(serial)
            chainItems.append(try await Playback.item(AVURLAsset(url: url), serial: serial, mode: CS_PASSTHROUGH))
        }
        _ = await Playback.play(chainItems, seconds: Double(chain.count) * 48_011 / 48_000 + 1.5)
        let log = Playback.log()
        var interleaved = 0
        for k in 0..<(serials.count - 1) {
            let lastA = log.filter { $0.item == serials[k] }.map(\.host_s).max() ?? 0
            let firstB = log.filter { $0.item == serials[k + 1] }.map(\.host_s).min() ?? .infinity
            if firstB < lastA { interleaved += 1 }
        }
        let policy = peakDB <= -50 ? "P1" : (interleaved == 0 ? "P2" : "P1+слушать-на-iPhone")
        return [
            S10Line("S10.5", "peak_e_dBFS", f(peakDB, 1), nil),
            S10Line("S10.5", "interleaved", "\(interleaved)/\(serials.count - 1)", nil),
            S10Line("S10.5", "policy", policy, nil),
        ]
    }
}

/// Проверка потока: prepare/process, формат, покрытие первых 10 с, перемотка на 5,0 с.
@MainActor
public enum StreamCheck {
    public static func run(label: String, makeAsset: () -> AVURLAsset) async throws -> [S10Line] {
        let asset = makeAsset()
        guard try await asset.load(.isPlayable) else { throw SpikeError.notPlayable(label) }
        let serial = Playback.serial()
        let item = try await Playback.item(asset, serial: serial, mode: CS_PASSTHROUGH)
        _ = await Playback.play([item], seconds: 10.5)
        let format = cs_format(serial)
        let entries = Playback.log().filter { $0.item == serial }
        let rate = format.sample_rate
        let limit = Int64((10 * rate).rounded())
        let covered = entries.reduce(Int64(0)) { sum, e in
            guard e.start_frame != CS_NO_TIME else { return sum }
            let lo = max(0, e.start_frame), hi = min(limit, e.start_frame + Int64(e.frames))
            return sum + max(0, hi - lo)
        }
        let isFloat = format.format_flags & kAudioFormatFlagIsFloat != 0
        let nonInterleaved = format.format_flags & kAudioFormatFlagIsNonInterleaved != 0
        var lines = [
            S10Line("S10.2", "\(label)_prepare_calls", "\(format.prepare_calls)", format.prepare_calls >= 1),
            S10Line("S10.2", "\(label)_process_calls", "\(entries.count)", !entries.isEmpty),
            S10Line("S10.2", "\(label)_fs", f(rate, 0), rate == 44_100),
            S10Line("S10.2", "\(label)_format",
                    "ch=\(format.channels) float=\(isFloat) noninterleaved=\(nonInterleaved) bits=\(format.bits)",
                    format.channels == 2 && isFloat && nonInterleaved && format.bits == 32),
            S10Line("S10.2", "\(label)_frames_10s", "\(covered)", abs(covered - 441_000) <= 1_024),
        ]
        let seekSerial = Playback.serial()
        let seekItem = try await Playback.item(makeAsset(), serial: seekSerial, mode: CS_PASSTHROUGH)
        var mark = 0
        var seeked = false
        _ = await Playback.play([seekItem], seconds: 4.5) { elapsed, player in
            guard !seeked, elapsed >= 2 else { return }
            seeked = true
            mark = Int(cs_log_count())
            player.seek(to: CMTime(seconds: 5, preferredTimescale: 44_100), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        let after = Playback.log().dropFirst(mark).filter { $0.item == seekSerial && $0.start_frame != CS_NO_TIME }
        var jumpIndex: Int?
        for (i, e) in after.enumerated() where i > 0 {
            let prev = after[after.index(after.startIndex, offsetBy: i - 1)]
            if e.start_frame != prev.start_frame + Int64(prev.frames) {
                jumpIndex = i
                break
            }
        }
        if jumpIndex == nil, let first = after.first, Double(first.start_frame) / 44_100 >= 4.5 { jumpIndex = 0 }
        if let jumpIndex {
            let e = after[after.index(after.startIndex, offsetBy: jumpIndex)]
            let t = Double(e.start_frame) / 44_100
            let continued = after.count - jumpIndex - 1
            lines.append(S10Line("S10.2", "\(label)_seek_start_s", f(t, 3), t >= 4.95 && t <= 5.05))
            lines.append(S10Line("S10.2", "\(label)_after_seek_buffers", "\(continued)", continued >= 10))
        } else {
            lines.append(S10Line("S10.2", "\(label)_seek", "разрыва не видно", false))
        }
        return lines
    }

    /// На слух: LSC 105 Гц +10 дБ, −10 дБ, 10 с, со звуком.
    public static func listenBoost(label: String, makeAsset: () -> AVURLAsset) async throws -> [S10Line] {
        let coeffs = SpikeDSP.lowShelf(freq: 105, gainDB: 10, q: 0.7, fs: 44_100)
        coeffs.withUnsafeBufferPointer { cs_set_biquad($0.baseAddress) }
        cs_set_gain_db(-10, 99)
        let wasAudible = Playback.audible
        Playback.audible = true
        defer {
            Playback.audible = wasAudible
            cs_set_gain_db(0, 0)
        }
        let item = try await Playback.item(makeAsset(), serial: Playback.serial(), mode: CS_BIQUAD)
        _ = await Playback.play([item], seconds: 10)
        return [S10Line("S10.2", "\(label)_listen_boost", "прослушано (оценку записать в итог)", nil)]
    }
}
