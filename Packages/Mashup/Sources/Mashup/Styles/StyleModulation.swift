import Foundation

/// Кольцевая линия задержки (стерео, степень двойки) с дробным чтением (линейная интерполяция).
/// Память выделяется один раз; на очереди подачи, не в RT-потоке.
final class DelayLine {
    let size: Int
    private let mask: Int
    private let left: UnsafeMutablePointer<Float>
    private let right: UnsafeMutablePointer<Float>
    private var write = 0

    init(maxFrames: Int) {
        var n = 1
        while n < maxFrames + 4 { n <<= 1 }
        size = n
        mask = n - 1
        left = .allocate(capacity: n)
        right = .allocate(capacity: n)
        left.initialize(repeating: 0, count: n)
        right.initialize(repeating: 0, count: n)
    }

    deinit {
        left.deallocate()
        right.deallocate()
    }

    @inline(__always)
    func push(_ l: Float, _ r: Float) {
        write = (write + 1) & mask
        left[write] = l
        right[write] = r
    }

    /// Отсчёт `delay` кадров назад от последнего записанного (дробная задержка ≥ 0).
    @inline(__always)
    func readLeft(_ delay: Double) -> Float { read(left, delay) }

    @inline(__always)
    func readRight(_ delay: Double) -> Float { read(right, delay) }

    @inline(__always)
    private func read(_ data: UnsafeMutablePointer<Float>, _ delay: Double) -> Float {
        let d = min(max(delay, 0), Double(size - 2))
        let whole = Int(d)
        let frac = Float(d - Double(whole))
        let a = data[(write - whole) & mask]
        let b = data[(write - whole - 1) & mask]
        return a + (b - a) * frac
    }
}

/// Детерминированный шум: хэш SplitMix64 номера кадра. Одинаков на любой дорожке и после перемотки.
enum StyleNoise {
    @inline(__always)
    static func hash(_ x: UInt64) -> UInt64 {
        var z = x &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Равномерное 0…1 для кадра `frame` и потока `stream`.
    @inline(__always)
    static func uniform(_ frame: Int, _ stream: UInt64) -> Double {
        Double(hash(UInt64(bitPattern: Int64(frame)) &* 16 &+ stream) >> 11) / Double(1 << 53)
    }
}

/// Wow и flutter плёнки: задержка, качаемая двумя медленными синусами (wow) и одним быстрым (flutter). Фаза —
/// от кадра контента, поэтому все дорожки качаются вместе. Частоты и глубины уже во времени контента.
final class WowFlutter {
    private let line = DelayLine(maxFrames: 2_048)
    var depthFrames: Double
    var rateHz: Double
    var flutterFrames: Double
    var flutterHz: Double
    private let sr = MashupConstants.sampleRate

    init(_ wow: StyleParams.Wow, speed: Double) {
        (depthFrames, rateHz, flutterFrames, flutterHz) = (0, 0, 0, 0)
        set(wow, speed: speed)
    }

    func set(_ wow: StyleParams.Wow, speed: Double) {
        // до varispeed: скорость модуляции ÷ скорость, глубина × скорость — после varispeed как задано
        depthFrames = wow.depthMs / 1_000 * speed * sr
        rateHz = wow.rateHz / speed
        flutterFrames = wow.flutterMs / 1_000 * speed * sr
        flutterHz = wow.flutterHz / speed
    }

    @inline(__always)
    func process(_ l: inout Float, _ r: inout Float, frame: Int) {
        line.push(l, r)
        let t = Double(frame) / sr
        let wow = 0.7 * sin(2 * .pi * rateHz * t) + 0.3 * sin(2 * .pi * rateHz * 0.37 * t + 1.3)
        let flutter = sin(2 * .pi * flutterHz * t)
        let delay = depthFrames + flutterFrames + 2 + depthFrames * wow + flutterFrames * flutter
        l = line.readLeft(delay)
        r = line.readRight(delay)
    }
}

/// Лёгкий хорус: по голосу на канал (задержка 15–20 мс, качание в противофазе), подмешивается к сухому.
final class Chorus {
    private let line = DelayLine(maxFrames: 4_096)
    var mix: Float
    var baseFrames: Double
    var depthFrames: Double
    var rateHz: Double
    private let sr = MashupConstants.sampleRate

    init(_ chorus: StyleParams.ChorusParams, speed: Double) {
        (mix, baseFrames, depthFrames, rateHz) = (0, 0, 0, 0)
        set(chorus, speed: speed)
    }

    func set(_ chorus: StyleParams.ChorusParams, speed: Double) {
        mix = Float(chorus.mix)
        baseFrames = chorus.baseMs / 1_000 * speed * sr
        depthFrames = chorus.depthMs / 1_000 * speed * sr
        rateHz = chorus.rateHz / speed
    }

    @inline(__always)
    func process(_ l: inout Float, _ r: inout Float, frame: Int) {
        line.push(l, r)
        let phase = 2 * Double.pi * rateHz * Double(frame) / sr
        let dl = baseFrames + depthFrames * (1 + sin(phase)) / 2
        let dr = baseFrames * 1.27 + depthFrames * (1 + cos(phase)) / 2
        let wetL = line.readLeft(dl), wetR = line.readRight(dr)
        let dry = 1 - mix * 0.5
        l = l * dry + wetL * mix
        r = r * dry + wetR * mix
    }
}

/// 8D: моно-источник кружит вокруг головы. Боковая составляющая x = sin θ даёт панораму равной мощности
/// (gL² + gR² = 1, ×√2 — в центре моно на месте) с шириной w; ITD — задержка дальнего уха (до `maxITDms` · w);
/// тень головы — однополюсный ФНЧ дальнего уха (сбоку — `shadowHz`); сзади (cos θ < 0) оба уха темнее (до 9 кГц).
/// Коэффициенты ФНЧ — линейно от «насколько ухо дальнее» (0 — фильтр прозрачен), поэтому всё непрерывно по θ.
/// θ — от кадра контента: оборот — целое число тактов около `periodSeconds` (с сеткой) или ровно `periodSeconds`;
/// на стыке оборота sin и cos непрерывны — щелчка нет.
final class Panner8D {
    private let line = DelayLine(maxFrames: 256)
    private(set) var width = 0.0
    private(set) var maxITDFrames = 0.0
    private(set) var periodFrames = 1.0
    private(set) var anchorFrame = 0.0
    private var shadowCoef = 1.0
    private var backCoef = 1.0
    private var lowL = 0.0, lowR = 0.0
    private var backL = 0.0, backR = 0.0
    private let sr = MashupConstants.sampleRate

    init(_ pan: StyleParams.Pan8D, speed: Double, grid: StyleGrid?) {
        set(pan, speed: speed, grid: grid)
    }

    func set(_ pan: StyleParams.Pan8D, speed: Double, grid: StyleGrid?) {
        width = min(1, max(0, pan.width))
        maxITDFrames = pan.maxITDms / 1_000 * sr * speed * width
        shadowCoef = 1 - exp(-2 * Double.pi * pan.shadowHz / speed / sr)
        backCoef = 1 - exp(-2 * Double.pi * 9_000 / speed / sr)
        let target = max(1, pan.periodSeconds * speed * sr)
        if let grid, let bar = grid.barFrames, bar > 0 {
            periodFrames = max(1, (target / bar).rounded()) * bar
            anchorFrame = Double(grid.downbeats.first ?? 0)
        } else {
            periodFrames = target
            anchorFrame = 0
        }
    }

    /// Азимут на кадре контента, 0…2π: 0 — спереди, π/2 — справа, π — сзади.
    @inline(__always)
    func azimuth(frame: Int) -> Double {
        let turns = (Double(frame) - anchorFrame) / periodFrames
        return 2 * Double.pi * (turns - turns.rounded(.down))
    }

    /// Панорама равной мощности: x ∈ −1…1 (лево…право), ширина w; gL² + gR² = 1.
    @inline(__always)
    static func gains(x: Double, width: Double) -> (left: Double, right: Double) {
        let p = 0.5 + 0.5 * width * x
        return (cos(p * Double.pi / 2), sin(p * Double.pi / 2))
    }

    @inline(__always)
    func process(_ l: inout Float, _ r: inout Float, frame: Int) {
        line.push((l + r) * 0.5, 0)
        let theta = azimuth(frame: frame)
        let x = sin(theta), front = cos(theta)
        let g = Self.gains(x: x, width: width)
        let farL = max(0, x), farR = max(0, -x)
        // дальнее ухо слышит позже
        let inL = Double(line.readLeft(maxITDFrames * farL)) * g.left * 2.0.squareRoot()
        let inR = Double(line.readLeft(maxITDFrames * farR)) * g.right * 2.0.squareRoot()
        let aL = 1 + (shadowCoef - 1) * farL, aR = 1 + (shadowCoef - 1) * farR
        lowL += aL * (inL - lowL)
        lowR += aR * (inR - lowR)
        let aB = 1 + (backCoef - 1) * max(0, -front)
        backL += aB * (lowL - backL)
        backR += aB * (lowR - backR)
        l = Float(backL)
        r = Float(backR)
    }
}

/// Бит-краш: удержание отсчёта на `hold` кадров (по кадру контента — одинаково на всех дорожках) и квантование до `bits`.
/// Нелинеен: в превью — по дорожке, в рендере — по сумме.
struct Bitcrusher {
    var bits: Int
    var hold: Int
    private var heldL: Float = 0, heldR: Float = 0

    init(bits: Int, hold: Int) {
        self.bits = bits
        self.hold = max(1, hold)
    }

    @inline(__always)
    mutating func process(_ l: inout Float, _ r: inout Float, frame: Int) {
        if ((frame % hold) + hold) % hold == 0 {
            let steps = Float(1 << max(1, bits - 1))
            heldL = (l * steps).rounded() / steps
            heldR = (r * steps).rounded() / steps
        }
        l = heldL
        r = heldR
    }
}

/// Мягкая сатурация tanh, нормированная по полной шкале (x = 1 → 1): тихое громче на drive / tanh(drive), громкое
/// плавно упирается в потолок — «бас в пол» с перегрузом. Нелинейна: в превью — по дорожке, в рендере — по сумме.
struct Saturator {
    var drive: Float
    private var norm: Float

    init(drive: Double) {
        self.drive = Float(max(drive, 0.01))
        norm = 1 / tanh(self.drive)
    }

    @inline(__always)
    func process(_ l: inout Float, _ r: inout Float) {
        l = tanh(drive * l) * norm
        r = tanh(drive * r) * norm
    }
}

/// Подложка lo-fi: шорох (белый шум через однополюсный ФНЧ 3,5 кГц) и щелчки пластинки (затухающие импульсы,
/// в среднем `clicksPerSecond`). Во времени выхода — после varispeed и реверба, не зависит от музыки; шум
/// детерминирован по кадру выхода. Громкость плавно (30 мс) идёт к цели: старт, смена стиля и конец — без щелчка.
/// Складывается в буфер (`add`).
final class CrackleBed {
    private(set) var params: StyleParams.Crackle?
    private var level = 0.0
    private var target = 0.0
    private var hissL = 0.0, hissR = 0.0
    private var clickL = 0.0, clickR = 0.0
    private let sr = MashupConstants.sampleRate
    private let hissCoef: Double
    private let clickDecay: Double
    private let smooth: Double
    /// RMS белого шума −1…1 после ФНЧ: √(1/3 · a / (2 − a)).
    private let hissRMS: Double

    init(_ params: StyleParams.Crackle? = nil) {
        hissCoef = 1 - exp(-2 * Double.pi * 3_500 / sr)
        hissRMS = (1.0 / 3 * hissCoef / (2 - hissCoef)).squareRoot()
        clickDecay = exp(-1 / (0.00025 * sr))
        smooth = 1 - exp(-1 / (0.03 * sr))
        set(params)
    }

    /// Новые параметры (nil — подложка затихает за ~100 мс).
    func set(_ next: StyleParams.Crackle?) {
        if let next { params = next }
        target = next == nil ? 0 : 1
    }

    /// Сложить `count` кадров подложки в буфер; `frame` — кадр выхода первого отсчёта. `fadeOutEnd` — кадр конца
    /// выхода: последние 100 мс подложка затихает (рендер в файл).
    func add(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, count: Int, at frame: Int,
             fadeOutEnd: Int? = nil) {
        guard let p = params, level > 1e-6 || target > 0 else { return }
        let rms = pow(10, p.levelDB / 20)
        // клики дают ~6 % мощности (см. тест), остальное — шорох
        let hissGain = rms * 0.97 / hissRMS
        let clickChance = p.clicksPerSecond / sr
        let clickPeak = rms * 12
        let fade = Int(0.1 * sr)
        for i in 0..<count {
            let f = frame + i
            level += (target - level) * smooth
            hissL += hissCoef * (StyleNoise.uniform(f, 1) * 2 - 1 - hissL)
            hissR += hissCoef * (StyleNoise.uniform(f, 2) * 2 - 1 - hissR)
            if StyleNoise.uniform(f, 3) < clickChance {
                let amp = clickPeak * (0.4 + 0.6 * StyleNoise.uniform(f, 4)) * (StyleNoise.uniform(f, 5) < 0.5 ? -1 : 1)
                clickL = amp * (0.7 + 0.3 * StyleNoise.uniform(f, 6))
                clickR = amp * (0.7 + 0.3 * StyleNoise.uniform(f, 7))
            } else {
                clickL *= clickDecay
                clickR *= clickDecay
            }
            var g = level
            if let end = fadeOutEnd { g *= min(1, max(0, Double(end - f) / Double(fade))) }
            left[i] += Float((hissL * hissGain + clickL) * g)
            right[i] += Float((hissR * hissGain + clickR) * g)
        }
    }
}
