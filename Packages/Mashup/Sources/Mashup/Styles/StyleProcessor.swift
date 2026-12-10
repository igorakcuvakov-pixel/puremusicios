import Foundation

/// Биквад RBJ (Audio EQ Cookbook) на два канала, состояние в Double (полка 80 Гц на 48 кГц в Float шумит).
public struct Biquad: Sendable {
    public enum Kind: Equatable, Sendable {
        case lowPass(q: Double)
        case highPass(q: Double)
        /// Полки с наклоном S = 1.
        case lowShelf(db: Double)
        case highShelf(db: Double)
    }

    public private(set) var kind: Kind
    public private(set) var hz: Double
    let sampleRate: Double
    private var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    private var l1 = 0.0, l2 = 0.0, r1 = 0.0, r2 = 0.0

    public init(_ kind: Kind, hz: Double, sampleRate: Double = MashupConstants.sampleRate) {
        self.kind = kind
        self.hz = hz
        self.sampleRate = sampleRate
        setCoefficients()
    }

    /// Новые частота и вид; состояние сохраняется (перестройка на ходу без щелчка при малых шагах).
    public mutating func set(_ kind: Kind, hz: Double) {
        guard kind != self.kind || hz != self.hz else { return }
        self.kind = kind
        self.hz = hz
        setCoefficients()
    }

    private mutating func setCoefficients() {
        let w0 = 2 * Double.pi * min(max(hz, 1), sampleRate * 0.49) / sampleRate
        let cosw = cos(w0), sinw = sin(w0)
        var nb0, nb1, nb2, na0, na1, na2: Double
        switch kind {
        case .lowPass(let q):
            let alpha = sinw / (2 * q)
            nb0 = (1 - cosw) / 2; nb1 = 1 - cosw; nb2 = (1 - cosw) / 2
            na0 = 1 + alpha; na1 = -2 * cosw; na2 = 1 - alpha
        case .highPass(let q):
            let alpha = sinw / (2 * q)
            nb0 = (1 + cosw) / 2; nb1 = -(1 + cosw); nb2 = (1 + cosw) / 2
            na0 = 1 + alpha; na1 = -2 * cosw; na2 = 1 - alpha
        case .lowShelf(let db):
            let a = pow(10, db / 40), alpha = sinw / 2 * sqrt(2.0), k = 2 * sqrt(a) * alpha
            nb0 = a * ((a + 1) - (a - 1) * cosw + k)
            nb1 = 2 * a * ((a - 1) - (a + 1) * cosw)
            nb2 = a * ((a + 1) - (a - 1) * cosw - k)
            na0 = (a + 1) + (a - 1) * cosw + k
            na1 = -2 * ((a - 1) + (a + 1) * cosw)
            na2 = (a + 1) + (a - 1) * cosw - k
        case .highShelf(let db):
            let a = pow(10, db / 40), alpha = sinw / 2 * sqrt(2.0), k = 2 * sqrt(a) * alpha
            nb0 = a * ((a + 1) + (a - 1) * cosw + k)
            nb1 = -2 * a * ((a - 1) + (a + 1) * cosw)
            nb2 = a * ((a + 1) + (a - 1) * cosw - k)
            na0 = (a + 1) - (a - 1) * cosw + k
            na1 = 2 * ((a - 1) - (a + 1) * cosw)
            na2 = (a + 1) - (a - 1) * cosw - k
        }
        b0 = nb0 / na0; b1 = nb1 / na0; b2 = nb2 / na0
        a1 = na1 / na0; a2 = na2 / na0
    }

    /// АЧХ на частоте `f`, дБ.
    public func magnitudeDB(at f: Double) -> Double {
        let w = 2 * Double.pi * f / sampleRate
        let (c1, s1, c2, s2) = (cos(w), sin(w), cos(2 * w), sin(2 * w))
        let nr = b0 + b1 * c1 + b2 * c2, ni = -(b1 * s1 + b2 * s2)
        let dr = 1 + a1 * c1 + a2 * c2, di = -(a1 * s1 + a2 * s2)
        return 10 * log10((nr * nr + ni * ni) / max(dr * dr + di * di, 1e-300))
    }

    /// Транспонированная форма II.
    @inline(__always)
    public mutating func process(_ l: inout Float, _ r: inout Float) {
        let xl = Double(l), xr = Double(r)
        let yl = b0 * xl + l1
        l1 = b1 * xl - a1 * yl + l2
        l2 = b2 * xl - a2 * yl
        let yr = b0 * xr + r1
        r1 = b1 * xr - a1 * yr + r2
        r2 = b2 * xr - a2 * yr
        l = Float(yl)
        r = Float(yr)
    }
}

/// Сетка стиля во времени контента (кадры 48 кГц): сильные доли и метр. Для рубки и вращения 8D по тактам.
public struct StyleGrid: Hashable, Sendable {
    /// Кадры сильных долей контента по возрастанию.
    public var downbeats: [Int]
    public var meter: Int

    public init(downbeats: [Int], meter: Int) {
        self.downbeats = downbeats
        self.meter = max(1, meter)
    }

    /// Сетка проекта миксапа: такт k — кадр k · метр · кадров на долю, до `totalFrames`.
    public static func project(bpm: Double, meter: Int, totalFrames: Int) -> StyleGrid {
        let bar = MashupTimeline.framesPerBeat(bpm: bpm) * Double(max(1, meter))
        var downbeats: [Int] = []
        var k = 0
        while Double(k) * bar <= Double(totalFrames) + bar {
            downbeats.append(Int((Double(k) * bar).rounded()))
            k += 1
        }
        return StyleGrid(downbeats: downbeats, meter: meter)
    }

    /// Сетка трека по анализу: сильные доли (с) → кадры контента с началом `startSeconds` и скоростью клипа `rate`.
    public static func track(downbeatSeconds: [Double], meter: Int, startSeconds: Double = 0, rate: Double = 1) -> StyleGrid {
        StyleGrid(downbeats: downbeatSeconds.map { Int((($0 - startSeconds) / max(rate, 0.01) * MashupConstants.sampleRate).rounded()) },
                  meter: meter)
    }

    /// Коротко для ключа кэша: первая сильная доля, средний такт, число тактов.
    var code: String {
        "\(downbeats.first ?? 0):\(Int((barFrames ?? 0).rounded())):\(downbeats.count):\(meter)"
    }

    /// Средняя длина такта, кадры; нет двух сильных долей — nil.
    public var barFrames: Double? {
        guard downbeats.count >= 2, let first = downbeats.first, let last = downbeats.last, last > first else { return nil }
        return Double(last - first) / Double(downbeats.count - 1)
    }
}

/// Swift-звенья стиля (план 24): рубка → wow/flutter → хорус → 8D → бит-краш → полки и ФНЧ → сатурация. Работает во времени
/// контента ДО varispeed: частоты и скорости модуляций делятся на скорость, задержки умножаются — после varispeed
/// всё на месте. Фазы модуляций и удержание бит-краша — от кадра контента. Состояние — между кусками; на очереди
/// подачи, не в RT-потоке (память линий задержки — при создании звена).
/// Обработка дорожек живого превью одинаковая и зависит только от кадра контента — для линейных звеньев сумма
/// дорожек = обработанная сумма; бит-краш и сатурация нелинейны (в превью — по дорожке, в рендере — по сумме).
public final class StyleProcessor {
    public private(set) var params: StyleParams
    let grid: StyleGrid?
    private var chopper: Chopper?
    private var wow: WowFlutter?
    private var chorus: Chorus?
    private var pan: Panner8D?
    private var crush: Bitcrusher?
    private var highShelf: Biquad?
    private var lowShelf: Biquad?
    private var lowPass: [Biquad] = []
    private var saturator: Saturator?

    public init(params: StyleParams, grid: StyleGrid? = nil) {
        self.params = params
        self.grid = grid
        configure()
    }

    /// Сколько кадров контента прогнать перед стартом с середины, чтобы состояние было как при игре с начала
    /// (линии задержки wow и хоруса ≤ 30 мс, фильтры; у рубки — ещё доля).
    public var historyFrames: Int { 2_400 + (chopper?.plan.maxDelay ?? 0) }

    /// Новые параметры на ходу (живое превью): состояние фильтров и линий задержки сохраняется.
    public func update(_ next: StyleParams) {
        guard next != params else { return }
        params = next
        configure()
    }

    /// Частота во времени контента: после varispeed со скоростью `speed` она станет `hz`.
    func contentHz(_ hz: Double) -> Double { hz / max(params.speed, 0.01) }

    private func configure() {
        let p = params
        let speed = max(p.speed, 0.01)
        if let c = p.chop, let grid {
            let plan = ChopPlan.make(downbeats: grid.downbeats, meter: grid.meter, everyBars: c.everyBars, stutter: c.stutter)
            if plan.switches.isEmpty {
                chopper = nil
            } else if let chopper, chopper.fits(plan) {
                if chopper.plan != plan { chopper.set(plan) }
            } else {
                chopper = Chopper(plan: plan)
            }
        } else {
            chopper = nil
        }
        if let w = p.wow {
            if let wow { wow.set(w, speed: speed) } else { wow = WowFlutter(w, speed: speed) }
        } else {
            wow = nil
        }
        if let c = p.chorus {
            if let chorus { chorus.set(c, speed: speed) } else { chorus = Chorus(c, speed: speed) }
        } else {
            chorus = nil
        }
        if let d = p.pan8D {
            if let pan { pan.set(d, speed: speed, grid: grid) } else { pan = Panner8D(d, speed: speed, grid: grid) }
        } else {
            pan = nil
        }
        crush = p.crush.map { Bitcrusher(bits: $0.bits, hold: $0.hold) }
        if p.highShelfDB != 0 {
            let kind = Biquad.Kind.highShelf(db: p.highShelfDB), hz = contentHz(p.highShelfHz)
            if highShelf == nil { highShelf = Biquad(kind, hz: hz) } else { highShelf?.set(kind, hz: hz) }
        } else {
            highShelf = nil
        }
        if p.lowShelfDB != 0 {
            let kind = Biquad.Kind.lowShelf(db: p.lowShelfDB), hz = contentHz(p.lowShelfHz)
            if lowShelf == nil { lowShelf = Biquad(kind, hz: hz) } else { lowShelf?.set(kind, hz: hz) }
        } else {
            lowShelf = nil
        }
        if let lp = p.lowPassHz {
            // Баттерворт: 1 ступень — Q 0,707; 2 ступени (24 дБ/окт) — 0,541 и 1,307.
            let qs = p.lowPassStages >= 2 ? [0.5412, 1.3066] : [0.7071]
            let hz = contentHz(lp)
            if lowPass.count != qs.count { lowPass = qs.map { Biquad(.lowPass(q: $0), hz: hz) } }
            for i in lowPass.indices { lowPass[i].set(.lowPass(q: qs[i]), hz: hz) }
        } else {
            lowPass = []
        }
        saturator = p.saturationDrive.map { Saturator(drive: $0) }
    }

    private var isIdle: Bool {
        chopper == nil && wow == nil && chorus == nil && pan == nil && crush == nil && highShelf == nil && lowShelf == nil
            && lowPass.isEmpty && saturator == nil
    }

    /// Обработать `count` кадров на месте; `frame` — кадр контента первого отсчёта.
    public func process(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, count: Int, at frame: Int) {
        guard count > 0, !isIdle else { return }
        for i in 0..<count {
            var l = left[i], r = right[i]
            let f = frame + i
            if let chopper { chopper.process(&l, &r, frame: f) }
            if let wow { wow.process(&l, &r, frame: f) }
            if let chorus { chorus.process(&l, &r, frame: f) }
            if let pan { pan.process(&l, &r, frame: f) }
            if crush != nil { crush!.process(&l, &r, frame: f) }
            if highShelf != nil { highShelf!.process(&l, &r) }
            if lowShelf != nil { lowShelf!.process(&l, &r) }
            for k in lowPass.indices { lowPass[k].process(&l, &r) }
            if let saturator { saturator.process(&l, &r) }
            left[i] = l
            right[i] = r
        }
    }
}
