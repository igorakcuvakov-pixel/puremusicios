import AVFoundation
import Foundation
import Library

/// Клип в сведении: где звучит (кадры проекта, 48 кГц) и как (гейн, фейды, переходы).
public struct MixItem: Equatable, Sendable {
    public var clipID: String
    /// Дорожка клипа: живое превью играет каждую дорожку своим плеером.
    public var laneID: String = ""
    public var title: String
    public var url: URL
    /// Первый кадр проекта.
    public var start: Int
    public var frames: Int
    /// Линейный гейн: клип × дорожка.
    public var gain: Float
    public var fadeInFrames: Int
    public var fadeOutFrames: Int
    /// Переход из предыдущего клипа цепочки: окно с начала клипа.
    public var transitionIn: MashupClip.Transition
    public var transitionInFrames: Int
    /// Переход в следующий клип цепочки: окно до конца клипа.
    public var transitionOut: MashupClip.Transition
    public var transitionOutFrames: Int
    /// Обмен баса: где в окне (кадры от начала окна) начинается передача низов и сколько длится.
    public var inSwapAt = 0
    public var outSwapAt = 0
    public var swapFrames = 0
    /// Эхо уходящего: задержка (1 доля проекта), кадры.
    public var echoDelayFrames = 0

    public var end: Int { start + frames }
    /// Начало окна перехода на выход (локальный кадр клипа) = точка среза у эха.
    public var outWindowStart: Int { frames - transitionOutFrames }

    /// Что нельзя поменять без пересборки сведения: файл, место, длина, окна переходов. Гейн, фейды и вид
    /// перехода (при той же длине окна) меняются на ходу.
    struct Shape: Equatable {
        var clipID: String
        var laneID: String
        var url: URL
        var start: Int
        var frames: Int
        var transitionInFrames: Int
        var transitionOutFrames: Int
    }

    var shape: Shape {
        Shape(clipID: clipID, laneID: laneID, url: url, start: start, frames: frames,
              transitionInFrames: transitionInFrames, transitionOutFrames: transitionOutFrames)
    }
}

/// План сведения: клипы слышимых дорожек (mute/solo учтены) и мастер.
public struct MixPlan: Equatable, Sendable {
    public var items: [MixItem]
    public var totalFrames: Int
    public var masterGain: Float
    public var bpm: Double
    /// Долей в такте — сетка стиля (8D, рубка) по тактам проекта.
    public var meter = 4
    /// Сетка стиля мастера вместо тактов проекта (версия трека — сильные доли анализа); nil — такты проекта.
    public var grid: StyleGrid?

    /// Из разложенного проекта (`MashupTimeline.layout`) и подготовленных клипов: id клипа → (файл, длина в кадрах).
    /// `live` — для живого превью: все дорожки (и без звука), гейн клипа без гейна дорожки — громкость, mute
    /// и solo дорожки ставит её плеер (`laneVolumes`), мастер — сумма. Иначе — только слышимые дорожки, гейн
    /// дорожки внутри клипа (рендер в файл).
    public static func make(_ project: MashupProject, clips: [String: (url: URL, frames: Int)],
                            live: Bool = false) -> MixPlan {
        let fpb = MashupTimeline.framesPerBeat(bpm: project.bpm)
        let soloed = project.lanes.contains(where: \.solo)
        var items: [MixItem] = []
        for lane in project.lanes where live || (!lane.mute && (!soloed || lane.solo)) {
            var laneItems: [MixItem] = []
            for (index, clip) in lane.clips.enumerated() {
                guard let audio = clips[clip.id], audio.frames > 0 else { continue }
                var item = MixItem(clipID: clip.id, laneID: lane.id, title: clip.sourceTitle, url: audio.url,
                                   start: Int((clip.atBeat * fpb).rounded()), frames: audio.frames,
                                   gain: Float(pow(10, (clip.gainDB + (live ? 0 : lane.gainDB)) / 20)),
                                   fadeInFrames: Int((clip.fadeInBeats * fpb).rounded()),
                                   fadeOutFrames: Int((clip.fadeOutBeats * fpb).rounded()),
                                   transitionIn: .cut, transitionInFrames: 0, transitionOut: .cut, transitionOutFrames: 0)
                if lane.kind == .chain, index > 0, let previous = laneItems.last,
                   lane.clips[index - 1].id == previous.clipID {
                    let overlap = max(0, min(previous.end - item.start, item.frames, previous.frames))
                    if clip.transition != .cut, overlap > 0 {
                        item.transitionIn = clip.transition
                        item.transitionInFrames = overlap
                        laneItems[laneItems.count - 1].transitionOut = clip.transition
                        laneItems[laneItems.count - 1].transitionOutFrames = overlap
                        switch clip.transition {
                        case .bassSwap:
                            let swap = min(MashupConstants.bassSwapBeats, Double(overlap) / fpb)
                            let at = swapStartBeats(windowStart: Double(item.start) / fpb,
                                                    windowBeats: Double(overlap) / fpb, meter: project.meter,
                                                    swapBeats: swap)
                            item.inSwapAt = Int((at * fpb).rounded())
                            item.swapFrames = max(1, Int((swap * fpb).rounded()))
                            laneItems[laneItems.count - 1].outSwapAt = item.inSwapAt
                            laneItems[laneItems.count - 1].swapFrames = item.swapFrames
                        case .echo:
                            laneItems[laneItems.count - 1].echoDelayFrames =
                                max(1, Int((MashupConstants.echoDelayBeats * fpb).rounded()))
                        case .cut, .crossfade, .filter:
                            break
                        }
                    }
                }
                laneItems.append(item)
            }
            items += laneItems
        }
        let total = items.map(\.end).max() ?? 0
        return MixPlan(items: items, totalFrames: total, masterGain: Float(pow(10, project.masterGainDB / 20)),
                       bpm: project.bpm, meter: project.meter)
    }

    /// Обмен баса: начало передачи низов, доли от начала окна. Средняя сильная доля окна (кратная `meter`
    /// в долях проекта, строго внутри окна, с местом на передачу); такой нет (окно в такт) — середина окна.
    public static func swapStartBeats(windowStart: Double, windowBeats: Double, meter: Int, swapBeats: Double) -> Double {
        let m = Double(max(1, meter))
        let mid = windowStart + windowBeats / 2
        let candidates = [(mid / m).rounded(.down) * m, (mid / m).rounded(.up) * m].filter {
            $0 > windowStart + 1e-6 && $0 + swapBeats <= windowStart + windowBeats + 1e-6
        }
        if let best = candidates.min(by: { abs($0 - mid) < abs($1 - mid) }) { return best - windowStart }
        return max(0, (windowBeats - swapBeats) / 2)
    }

    /// Громкость плеера каждой дорожки в живом превью: гейн дорожки, 0 — без звука или не в соло.
    public static func laneVolumes(_ project: MashupProject) -> [String: Float] {
        let soloed = project.lanes.contains(where: \.solo)
        var volumes: [String: Float] = [:]
        for lane in project.lanes {
            let audible = !lane.mute && (!soloed || lane.solo)
            volumes[lane.id] = audible ? Float(pow(10, lane.gainDB / 20)) : 0
        }
        return volumes
    }

    /// Дорожки плана в порядке появления.
    public var laneIDs: [String] {
        var seen: Set<String> = []
        return items.map(\.laneID).filter { seen.insert($0).inserted }
    }

    /// Одна дорожка живого плана: её клипы, общая длина проекта (все дорожки кончаются вместе), мастер 1.
    public func lane(_ id: String) -> MixPlan {
        MixPlan(items: items.filter { $0.laneID == id }, totalFrames: totalFrames, masterGain: 1, bpm: bpm, meter: meter,
                grid: grid)
    }

    /// Сетка стиля мастера: заданная (`grid`), иначе такты проекта от нулевого кадра.
    public var styleGrid: StyleGrid { grid ?? .project(bpm: bpm, meter: meter, totalFrames: totalFrames) }

    /// Планы совпадают по форме: новую правку можно подать в идущее сведение без перезапуска.
    func hasSameShape(as other: MixPlan) -> Bool {
        totalFrames == other.totalFrames && bpm == other.bpm && meter == other.meter
            && items.map(\.shape) == other.items.map(\.shape)
    }
}

/// Сведение плана кусками (спека §3.5): клипы читаются из кэша, на каждый — гейн, анти-щелчок 20 мс по краям,
/// фейды и окна переходов с равной мощностью (sin/cos), у «фильтра» — свип ФНЧ/ФВЧ, у «обмена баса» — LR4 150 Гц
/// (верха — кроссфейд, низы — за 1 долю), у «эха» — срез уходящего и хвост с обратной связью; сумма × мастер →
/// лимитер −1 dBFS. Один и тот же код для превью и рендера: превью = файл. Не RT (буферы готовятся заранее).
/// Живое превью сводит так каждую дорожку отдельно (`limited: false` — без мастера и лимитера: их делает
/// граф превью), а правки гейна, фейдов и вида перехода подаёт на ходу (`update`).
public final class MixSession {
    public private(set) var plan: MixPlan
    /// Следующий кадр проекта.
    public private(set) var position: Int
    private var files: [Int: AVAudioFile] = [:]
    private var filters: [Int: StereoBiquad] = [:]
    private var crossovers: [Int: Crossover] = [:]
    private var echoes: [Int: EchoTail] = [:]
    private var limiterGain: Float = 1
    private let scratch: AVAudioPCMBuffer
    private let chunk: Int
    private let ceiling = Float(pow(10, MashupConstants.limiterCeilingDB / 20))
    private let release = Float(1 - exp(-1 / (MashupConstants.limiterReleaseSeconds * MashupConstants.sampleRate)))
    private let edgeRamp = Int(MashupConstants.edgeRampSeconds * MashupConstants.sampleRate)
    /// Мастер-гейн и лимитер на выходе (рендер в файл); false — дорожка живого превью.
    public let limited: Bool
    /// Swift-звенья стиля мастера (план 24): после суммы клипов, до мастера и лимитера; nil — без стиля.
    public private(set) var processor: StyleProcessor?
    /// Старт с середины со стилем: сначала прогрев звеньев с `position` до этого кадра (выход прогрева отбрасывается).
    private var warmUntil: Int?

    public init(plan: MixPlan, startFrame: Int = 0, chunk: Int = MashupConstants.previewBufferFrames,
                limited: Bool = true, processor: StyleProcessor? = nil) {
        self.plan = plan
        self.chunk = chunk
        self.limited = limited
        self.processor = processor
        let start = max(0, startFrame)
        if let processor, start > 0 {
            position = max(0, start - processor.historyFrames)
            warmUntil = start
        } else {
            position = start
        }
        scratch = AVAudioPCMBuffer(pcmFormat: ClipRenderer.format, frameCapacity: AVAudioFrameCount(chunk))!
    }

    /// Новые параметры стиля на ходу: следующий кусок — уже с ними (состояние звеньев сохраняется).
    public func updateStyle(_ params: StyleParams?) {
        guard let params else {
            processor = nil
            return
        }
        if let processor { processor.update(params) } else { processor = StyleProcessor(params: params, grid: plan.styleGrid) }
    }

    /// Правка на ходу: гейн, фейды, вид перехода (форма плана та же). Следующий кусок — уже с правкой,
    /// позиция, открытые файлы и состояние фильтров сохраняются. false — форма другая, нужна пересборка.
    @discardableResult
    public func update(_ next: MixPlan) -> Bool {
        guard plan.hasSameShape(as: next) else { return false }
        plan = next
        return true
    }

    public var isFinished: Bool { position >= plan.totalFrames }

    /// Свести следующие кадры в `buffer` (48 кГц стерео, не перемежённый, ёмкость ≥ chunk). 0 — конец проекта.
    public func render(into buffer: AVAudioPCMBuffer) throws -> Int {
        if let until = warmUntil {
            warmUntil = nil
            if let warm = AVAudioPCMBuffer(pcmFormat: ClipRenderer.format, frameCapacity: AVAudioFrameCount(chunk)) {
                while position < until {
                    warm.frameLength = 0
                    let cap = min(chunk, until - position)
                    guard try mix(into: warm, frames: cap) > 0 else { break }
                }
            }
            position = max(position, until)
        }
        return try mix(into: buffer, frames: min(chunk, Int(buffer.frameCapacity)))
    }

    private func mix(into buffer: AVAudioPCMBuffer, frames: Int) throws -> Int {
        let n = min(frames, plan.totalFrames - position)
        guard n > 0, let out = buffer.floatChannelData, buffer.format.channelCount == 2 else {
            buffer.frameLength = 0
            return 0
        }
        let left = out[0], right = out[1]
        for i in 0..<n {
            left[i] = 0
            right[i] = 0
        }
        let from = position, to = position + n
        for (index, item) in plan.items.enumerated() where item.start < to && item.end > from {
            let a = max(0, from - item.start)
            let b = min(item.frames, to - item.start)
            guard b > a else { continue }
            let file = try openFile(index, item)
            file.framePosition = AVAudioFramePosition(a)
            scratch.frameLength = 0
            try file.read(into: scratch, frameCount: AVAudioFrameCount(b - a))
            let got = Int(scratch.frameLength)
            guard got > 0, let src = scratch.floatChannelData else { continue }
            let srcL = src[0]
            let srcR = scratch.format.channelCount > 1 ? src[1] : src[0]
            let offset = item.start + a - from
            let filter = item.transitionIn == .filter || item.transitionOut == .filter ? filterFor(index) : nil
            let crossover = item.transitionIn == .bassSwap || item.transitionOut == .bassSwap ? crossoverFor(index) : nil
            let echo = item.transitionOut == .echo && item.echoDelayFrames > 0 ? echoFor(index, item) : nil
            for k in 0..<got {
                let local = a + k
                var l = srcL[k], r = srcR[k]
                if let filter { filterSample(filter, item: item, local: local, l: &l, r: &r) }
                if let crossover { bassSwapSample(crossover, item: item, local: local, l: &l, r: &r) }
                if let echo { echo.process(local: local, cut: item.outWindowStart, l: &l, r: &r) }
                let g = envelope(item, local: local)
                left[offset + k] += l * g
                right[offset + k] += r * g
            }
        }
        processor?.process(left, right, count: n, at: from)
        // мастер и лимитер: мгновенная атака (выше потолка не бывает), отпускание 150 мс
        let master = plan.masterGain
        if limited {
            for i in 0..<n {
                let l = left[i] * master, r = right[i] * master
                let peak = max(abs(l), abs(r))
                let target = peak > ceiling ? ceiling / peak : 1
                if target < limiterGain { limiterGain = target } else { limiterGain += (target - limiterGain) * release }
                left[i] = l * limiterGain
                right[i] = r * limiterGain
            }
        }
        buffer.frameLength = AVAudioFrameCount(n)
        position = to
        // клипы, которые кончились, закрываем
        for (index, item) in plan.items.enumerated() where item.end <= position && files[index] != nil {
            files[index] = nil
            filters[index] = nil
            crossovers[index] = nil
            echoes[index] = nil
        }
        return n
    }

    private func openFile(_ index: Int, _ item: MixItem) throws -> AVAudioFile {
        if let file = files[index] { return file }
        do {
            let file = try AVAudioFile(forReading: item.url, commonFormat: .pcmFormatFloat32, interleaved: false)
            files[index] = file
            return file
        } catch {
            throw MashupError.mixFailed("клип «\(item.title)» не читается: \(error.localizedDescription)")
        }
    }

    private func filterFor(_ index: Int) -> StereoBiquad {
        if let filter = filters[index] { return filter }
        let filter = StereoBiquad()
        filters[index] = filter
        return filter
    }

    private func crossoverFor(_ index: Int) -> Crossover {
        if let crossover = crossovers[index] { return crossover }
        let crossover = Crossover(hz: MashupConstants.bassSwapCrossoverHz)
        crossovers[index] = crossover
        return crossover
    }

    private func echoFor(_ index: Int, _ item: MixItem) -> EchoTail {
        if let echo = echoes[index], echo.delay == item.echoDelayFrames { return echo }
        let echo = EchoTail(delay: item.echoDelayFrames)
        echoes[index] = echo
        return echo
    }

    /// Гейны обмена баса в точке `x` окна длиной `window`: верха — равная мощность на всё окно (cos/sin),
    /// низы — равная мощность за `swapFrames` начиная с `swapAt` (до — у уходящего, после — у входящего).
    public static func bassSwapGains(x: Int, window: Int, swapAt: Int, swapFrames: Int)
        -> (outLow: Float, outHigh: Float, inLow: Float, inHigh: Float) {
        let t = Double(min(max(x, 0), window)) / Double(max(window, 1))
        let u = min(1, max(0, Double(x - swapAt) / Double(max(swapFrames, 1))))
        return (Float(cos(Double.pi / 2 * u)), Float(cos(Double.pi / 2 * t)),
                Float(sin(Double.pi / 2 * u)), Float(sin(Double.pi / 2 * t)))
    }

    /// Обмен баса: клип с таким переходом целиком идёт через LR4 (сумма полос — всепропускающий, без скачка
    /// фазы на краю окна); в окнах — гейны полос, вне окон — 1 и 1.
    private func bassSwapSample(_ crossover: Crossover, item: MixItem, local: Int, l: inout Float, r: inout Float) {
        var lowL = l, lowR = r, highL = l, highR = r
        crossover.split(lowL: &lowL, lowR: &lowR, highL: &highL, highR: &highR)
        var gLow: Float = 1, gHigh: Float = 1
        if item.transitionIn == .bassSwap, local < item.transitionInFrames {
            let g = Self.bassSwapGains(x: local, window: item.transitionInFrames, swapAt: item.inSwapAt,
                                       swapFrames: item.swapFrames)
            gLow *= g.inLow
            gHigh *= g.inHigh
        }
        if item.transitionOut == .bassSwap, local >= item.outWindowStart {
            let g = Self.bassSwapGains(x: local - item.outWindowStart, window: item.transitionOutFrames,
                                       swapAt: item.outSwapAt, swapFrames: item.swapFrames)
            gLow *= g.outLow
            gHigh *= g.outHigh
        }
        l = lowL * gLow + highL * gHigh
        r = lowR * gLow + highR * gHigh
    }

    /// Огибающая клипа в кадре `local`: гейн × анти-щелчок × фейды × окна переходов (равная мощность).
    func envelope(_ item: MixItem, local: Int) -> Float {
        var g = item.gain
        let fromEnd = item.frames - local
        if local < edgeRamp { g *= Float(local) / Float(edgeRamp) }
        if fromEnd < edgeRamp { g *= Float(max(0, fromEnd)) / Float(edgeRamp) }
        if item.fadeInFrames > 0, local < item.fadeInFrames {
            g *= Float(sin(Double.pi / 2 * Double(local) / Double(item.fadeInFrames)))
        }
        if item.fadeOutFrames > 0, fromEnd < item.fadeOutFrames {
            g *= Float(sin(Double.pi / 2 * Double(max(0, fromEnd)) / Double(item.fadeOutFrames)))
        }
        // Окна кроссфейда и фильтра; обмен баса гейнит полосы сам, эхо — срез и хвост.
        if item.transitionInFrames > 0, local < item.transitionInFrames, item.transitionIn.fadesWholeSignal {
            g *= Float(sin(Double.pi / 2 * Double(local) / Double(item.transitionInFrames)))
        }
        if item.transitionOutFrames > 0, fromEnd < item.transitionOutFrames, item.transitionOut.fadesWholeSignal {
            g *= Float(sin(Double.pi / 2 * Double(max(0, fromEnd)) / Double(item.transitionOutFrames)))
        }
        return g
    }

    /// Свип перехода «фильтр»: входящий — ФВЧ 300 → 20 Гц по окну, уходящий — ФНЧ 20 кГц → 300 Гц.
    /// Коэффициенты пересчитываются каждые 32 кадра.
    private func filterSample(_ filter: StereoBiquad, item: MixItem, local: Int, l: inout Float, r: inout Float) {
        if item.transitionIn == .filter, local < item.transitionInFrames {
            if local % 32 == 0 || filter.kind != .highpass {
                let x = Double(local) / Double(item.transitionInFrames)
                let hz = MashupConstants.sweepLowHz * pow(MashupConstants.sweepFloorHz / MashupConstants.sweepLowHz, x)
                filter.set(.highpass, hz: hz)
            }
            filter.process(&l, &r)
            return
        }
        let fromEnd = item.frames - local
        if item.transitionOut == .filter, fromEnd <= item.transitionOutFrames {
            let into = item.transitionOutFrames - fromEnd
            if into % 32 == 0 || filter.kind != .lowpass {
                let x = Double(into) / Double(item.transitionOutFrames)
                let hz = MashupConstants.sweepHighHz * pow(MashupConstants.sweepLowHz / MashupConstants.sweepHighHz, x)
                filter.set(.lowpass, hz: hz)
            }
            filter.process(&l, &r)
        }
    }
}

/// Биквад RBJ (Q 0,707) на два канала, состояние между кусками.
final class StereoBiquad {
    enum Kind { case none, lowpass, highpass }
    private(set) var kind: Kind = .none
    private var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0
    private var l1: Float = 0, l2: Float = 0, r1: Float = 0, r2: Float = 0

    func set(_ kind: Kind, hz: Double) {
        if self.kind != kind {
            l1 = 0; l2 = 0; r1 = 0; r2 = 0
        }
        self.kind = kind
        let fs = MashupConstants.sampleRate
        let w0 = 2 * Double.pi * min(hz, fs * 0.45) / fs
        let alpha = sin(w0) / (2 * 0.7071)
        let cosw = cos(w0)
        let a0 = 1 + alpha
        let nb0, nb1, nb2: Double
        switch kind {
        case .lowpass:
            nb0 = (1 - cosw) / 2; nb1 = 1 - cosw; nb2 = (1 - cosw) / 2
        case .highpass:
            nb0 = (1 + cosw) / 2; nb1 = -(1 + cosw); nb2 = (1 + cosw) / 2
        case .none:
            nb0 = a0; nb1 = 0; nb2 = 0
        }
        b0 = Float(nb0 / a0); b1 = Float(nb1 / a0); b2 = Float(nb2 / a0)
        a1 = Float(-2 * cosw / a0); a2 = Float((1 - alpha) / a0)
    }

    /// Транспонированная форма II.
    func process(_ l: inout Float, _ r: inout Float) {
        let yl = b0 * l + l1
        l1 = b1 * l - a1 * yl + l2
        l2 = b2 * l - a2 * yl
        let yr = b0 * r + r1
        r1 = b1 * r - a1 * yr + r2
        r2 = b2 * r - a2 * yr
        l = yl
        r = yr
    }
}

extension MashupClip.Transition {
    /// Окно перехода — общий кроссфейд с равной мощностью (кроссфейд, фильтр).
    var fadesWholeSignal: Bool {
        switch self {
        case .crossfade, .filter: true
        case .cut, .bassSwap, .echo: false
        }
    }
}

/// Разделение Линквица–Райли 4-го порядка (два биквада Баттерворта на полосу): сумма полос ровная по амплитуде.
final class Crossover {
    private let lp1 = StereoBiquad(), lp2 = StereoBiquad(), hp1 = StereoBiquad(), hp2 = StereoBiquad()

    init(hz: Double) {
        lp1.set(.lowpass, hz: hz)
        lp2.set(.lowpass, hz: hz)
        hp1.set(.highpass, hz: hz)
        hp2.set(.highpass, hz: hz)
    }

    /// На входе в low и high — один и тот же отсчёт; на выходе — полосы.
    func split(lowL: inout Float, lowR: inout Float, highL: inout Float, highR: inout Float) {
        lp1.process(&lowL, &lowR)
        lp2.process(&lowL, &lowR)
        hp1.process(&highL, &highR)
        hp2.process(&highL, &highR)
    }
}

/// Хвост эха уходящего клипа: последняя доля до среза пишется в линию задержки; после среза сухой звук
/// гаснет за 20 мс, а линия повторяет себя с обратной связью 0,55 через ФВЧ 200 Гц: повтор k — 0,55^k.
/// Позиция в линии — `local % delay`, поэтому куски любой длины дают один и тот же звук.
final class EchoTail {
    let delay: Int
    private var ringL: [Float]
    private var ringR: [Float]
    private let loopFilter = StereoBiquad()
    private let ramp = Int(MashupConstants.edgeRampSeconds * MashupConstants.sampleRate)

    init(delay: Int) {
        self.delay = max(1, delay)
        ringL = [Float](repeating: 0, count: self.delay)
        ringR = [Float](repeating: 0, count: self.delay)
        loopFilter.set(.highpass, hz: MashupConstants.echoLoopHighPassHz)
    }

    func process(local: Int, cut: Int, l: inout Float, r: inout Float) {
        let i = local % delay
        if local < cut {
            if local >= cut - delay {
                ringL[i] = l
                ringR[i] = r
            }
            return
        }
        var wetL = ringL[i], wetR = ringR[i]
        loopFilter.process(&wetL, &wetR)
        wetL *= MashupConstants.echoFeedback
        wetR *= MashupConstants.echoFeedback
        ringL[i] = wetL
        ringR[i] = wetR
        let dry = Float(max(0, ramp - (local - cut))) / Float(ramp)
        l = l * dry + wetL
        r = r * dry + wetR
    }
}
