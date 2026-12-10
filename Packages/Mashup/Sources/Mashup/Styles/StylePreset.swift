import AVFoundation
import Foundation

/// Стиль-«эдит» (план 24): одна кнопка — узнаваемое звучание. Названия — как их знают; подпись по-русски.
/// `rawValue` — id в файле стилей проекта.
public enum StylePreset: String, CaseIterable, Codable, Sendable, Identifiable {
    case nightcore
    case spedUp = "sped_up"
    case slowedReverb = "slowed_reverb"
    case daycore
    case superSlowed = "super_slowed"
    case lofi
    case vaporwave
    case eightD = "8d"
    case bassBoosted = "bass_boosted"
    case anotherRoom = "another_room"
    case choppedScrewed = "chopped_screwed"
    case minus
    case acapella

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .nightcore: "Nightcore"
        case .spedUp: "Sped up"
        case .slowedReverb: "Slowed + reverb"
        case .daycore: "Daycore"
        case .superSlowed: "Super slowed"
        case .lofi: "Lo-fi"
        case .vaporwave: "Vaporwave"
        case .eightD: "8D"
        case .bassBoosted: "Bass boosted"
        case .anotherRoom: "Из другой комнаты"
        case .choppedScrewed: "Chopped & Screwed"
        case .minus: "Минус"
        case .acapella: "Акапелла"
        }
    }

    public var subtitle: String {
        switch self {
        case .nightcore: "быстрее и выше"
        case .spedUp: "чуть быстрее"
        case .slowedReverb: "медленно, в зале"
        case .daycore: "медленнее и ниже"
        case .superSlowed: "очень медленно, долгий хвост"
        case .lofi: "тёплый шум кассеты"
        case .vaporwave: "замедленный ретро-сон"
        case .eightD: "звук кружит вокруг головы"
        case .bassBoosted: "бас в пол"
        case .anotherRoom: "вечеринка за стеной"
        case .choppedScrewed: "медленно, с повторами"
        case .minus: "без вокала"
        case .acapella: "только вокал"
        }
    }

    /// Суффикс названия версии: «Название (nightcore)».
    public var tag: String {
        switch self {
        case .nightcore: "nightcore"
        case .spedUp: "sped up"
        case .slowedReverb: "slowed + reverb"
        case .daycore: "daycore"
        case .superSlowed: "super slowed"
        case .lofi: "lo-fi"
        case .vaporwave: "vaporwave"
        case .eightD: "8D"
        case .bassBoosted: "bass boosted"
        case .anotherRoom: "из другой комнаты"
        case .choppedScrewed: "chopped & screwed"
        case .minus: "минус"
        case .acapella: "акапелла"
        }
    }

    /// «Сила» по умолчанию: числа таблицы плана — на 0,5; у стемовых — 1 (вокала совсем нет / только вокал).
    public var defaultIntensity: Double { needsStems ? 1 : 0.5 }

    /// Нужна сетка долей (сильные доли анализа): рубка идёт по тактам.
    public var needsGrid: Bool { self == .choppedScrewed }

    /// Нужны стемы (разделение трека): гейны вокала и музыки «запекаются» в каждый клип.
    public var needsStems: Bool { self == .minus || self == .acapella }

    /// Тон метки на обложке версии (sRGB 0…1).
    var tint: (red: Double, green: Double, blue: Double) {
        switch self {
        case .nightcore: (1.0, 0.35, 0.75)
        case .spedUp: (1.0, 0.62, 0.2)
        case .slowedReverb: (0.35, 0.45, 1.0)
        case .daycore: (0.3, 0.7, 0.75)
        case .superSlowed: (0.45, 0.3, 0.9)
        case .lofi: (0.85, 0.62, 0.38)
        case .vaporwave: (0.55, 0.85, 1.0)
        case .eightD: (0.3, 0.9, 0.5)
        case .bassBoosted: (1.0, 0.25, 0.2)
        case .anotherRoom: (0.62, 0.62, 0.68)
        case .choppedScrewed: (0.75, 0.2, 0.85)
        case .minus: (0.95, 0.75, 0.2)
        case .acapella: (0.95, 0.5, 0.6)
        }
    }
}

/// Стиль и его «Сила» (0…1).
public struct StyleSetting: Codable, Equatable, Hashable, Sendable {
    public var preset: StylePreset
    public var intensity: Double

    public init(_ preset: StylePreset, intensity: Double? = nil) {
        self.preset = preset
        self.intensity = min(1, max(0, intensity ?? preset.defaultIntensity))
    }

    public var params: StyleParams { StyleParams.make(self) }

    /// Ключ кэша клипа: пресет и сила с точностью 0,001.
    var code: String { "\(preset.rawValue)@\(Int((intensity * 1_000).rounded()))" }

    private enum CodingKeys: String, CodingKey { case preset, intensity }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let preset = try c.decode(StylePreset.self, forKey: .preset)
        self.init(preset, intensity: try c.decodeIfPresent(Double.self, forKey: .intensity))
    }
}

/// Реверб стиля: заводской пресет `AVAudioUnitReverb`, доля мокрого (0…100) и хвост рендера.
public struct StyleReverb: Equatable, Sendable {
    public enum Room: String, Sendable {
        case smallRoom, largeHall, plate, cathedral

        var preset: AVAudioUnitReverbPreset {
            switch self {
            case .smallRoom: .smallRoom
            case .largeHall: .largeHall
            case .plate: .plate
            case .cathedral: .cathedral
            }
        }
    }

    public var room: Room
    public var wetPercent: Double
    /// Сколько секунд хвоста дописать после конца звука (рендер в файл, конец превью).
    public var tailSeconds: Double
}

/// Числа стиля (план 24, таблица пресетов). Частоты — после varispeed (как слышно), Swift-звенья сами переводят
/// их во время контента.
public struct StyleParams: Equatable, Sendable {
    /// Varispeed: темп и тон вместе (×1,25 — на 25 % быстрее и на 3,86 полутона выше).
    public var speed: Double = 1
    public var highShelfHz: Double = 6_000
    public var highShelfDB: Double = 0
    public var lowShelfHz: Double = 80
    public var lowShelfDB: Double = 0
    /// ФНЧ (Баттерворт 12 дБ/окт на ступень); nil — нет.
    public var lowPassHz: Double?
    public var lowPassStages = 1
    public var reverb: StyleReverb?
    /// Wow и flutter плёнки (качание задержки).
    public var wow: Wow?
    public var chorus: ChorusParams?
    /// Вращение 8D вокруг головы.
    public var pan8D: Pan8D?
    /// Бит-краш: разрядность и удержание отсчёта.
    public var crush: Crush?
    /// Мягкая сатурация tanh (drive), после фильтров.
    public var saturationDrive: Double?
    /// Треск и шорох — подложка во времени выхода (после varispeed и реверба).
    public var crackle: Crackle?
    /// Рубка по тактам (Chopped & Screwed); без сетки звено молчит.
    public var chop: Chop?
    /// Гейны стемов («Минус», «Акапелла»): вокал и остальное (ударные, бас, прочее). Применяются в клипе при сумме
    /// стемов, не в мастере.
    public var stemMix: StemMix?

    public struct Wow: Equatable, Sendable {
        /// Глубина медленного качания (мс задержки) и его частота; flutter — быстрое качание.
        public var depthMs: Double
        public var rateHz: Double
        public var flutterMs: Double
        public var flutterHz: Double
    }

    public struct ChorusParams: Equatable, Sendable {
        /// Доля мокрого 0…1.
        public var mix: Double
        public var baseMs: Double
        public var depthMs: Double
        public var rateHz: Double
    }

    public struct Pan8D: Equatable, Sendable {
        /// Ширина панорамы 0…1 (1 — до упора).
        public var width: Double
        /// Межушная задержка сбоку при полной ширине.
        public var maxITDms: Double
        /// Тень головы: срез ФНЧ дальнего уха, когда источник сбоку.
        public var shadowHz: Double
        /// Оборот вокруг головы (с сеткой — ближайшее целое число тактов).
        public var periodSeconds: Double
    }

    public struct Crush: Equatable, Sendable {
        public var bits: Int
        /// Удержание отсчёта, кадры (1 — без понижения частоты).
        public var hold: Int
    }

    public struct Chop: Equatable, Sendable {
        /// Рубится последний такт каждой группы из `everyBars` тактов.
        public var everyBars: Int
        /// Заикание полудолями в начале рубленого такта.
        public var stutter: Bool
    }

    public struct StemMix: Equatable, Sendable {
        public var vocals: Double
        public var music: Double

        /// Гейн стема по имени (`Stem.rawValue`).
        public func gain(_ stem: String) -> Double { stem == "vocals" ? vocals : music }
    }

    public struct Crackle: Equatable, Sendable {
        /// Уровень подложки, дБ RMS.
        public var levelDB: Double
        /// Щелчков в секунду (в среднем).
        public var clicksPerSecond: Double
    }

    public init() {}

    /// Кусочно-линейно: 0 → `low`, 0,5 → `mid`, 1 → `high`.
    static func scale(_ low: Double, _ mid: Double, _ high: Double, _ t: Double) -> Double {
        let t = min(1, max(0, t))
        // a·(1 − u) + b·u — на концах отрезков ровно табличные числа
        if t <= 0.5 {
            let u = t * 2
            return low * (1 - u) + mid * u
        }
        let u = (t - 0.5) * 2
        return mid * (1 - u) + high * u
    }

    public static func make(_ setting: StyleSetting) -> StyleParams {
        let t = setting.intensity
        func s(_ low: Double, _ mid: Double, _ high: Double) -> Double { scale(low, mid, high, t) }
        var p = StyleParams()
        switch setting.preset {
        case .nightcore:
            p.speed = s(1.15, 1.25, 1.35)
            p.highShelfDB = s(1, 2.5, 4)
        case .spedUp:
            p.speed = s(1.08, 1.15, 1.25)
        case .slowedReverb:
            p.speed = s(0.92, 0.85, 0.78)
            p.lowPassHz = s(12_000, 9_000, 6_500)
            p.reverb = StyleReverb(room: .largeHall, wetPercent: s(20, 35, 50), tailSeconds: 3)
        case .daycore:
            p.speed = s(0.88, 0.80, 0.72)
        case .superSlowed:
            p.speed = s(0.78, 0.70, 0.62)
            p.reverb = StyleReverb(room: .cathedral, wetPercent: s(30, 45, 60), tailSeconds: 5)
        case .lofi:
            p.lowPassHz = s(6_000, 4_500, 3_000)
            p.crush = Crush(bits: Int(s(14, 12, 9).rounded()), hold: Int(s(1, 2, 3).rounded()))
            p.wow = Wow(depthMs: s(0.5, 1.2, 2.2), rateHz: 0.6, flutterMs: s(0.03, 0.06, 0.1), flutterHz: 5.5)
            p.crackle = Crackle(levelDB: s(-46, -38, -31), clicksPerSecond: s(3, 6, 10))
        case .vaporwave:
            p.speed = s(0.86, 0.80, 0.74)
            p.lowPassHz = s(8_000, 6_000, 4_500)
            p.chorus = ChorusParams(mix: s(0.12, 0.22, 0.35), baseMs: 15, depthMs: 4, rateHz: 0.8)
            p.wow = Wow(depthMs: s(0.4, 0.9, 1.6), rateHz: 0.5, flutterMs: 0, flutterHz: 0)
            p.reverb = StyleReverb(room: .plate, wetPercent: s(20, 30, 45), tailSeconds: 3)
        case .eightD:
            p.pan8D = Pan8D(width: s(0.55, 0.8, 0.95), maxITDms: 0.66, shadowHz: s(6_000, 4_000, 2_500), periodSeconds: 10)
            p.reverb = StyleReverb(room: .smallRoom, wetPercent: s(8, 12, 18), tailSeconds: 1)
        case .bassBoosted:
            p.lowShelfDB = s(5, 9, 12)
            p.saturationDrive = s(1.5, 2.5, 4)
        case .anotherRoom:
            p.lowPassHz = s(1_200, 800, 500)
            p.lowPassStages = 2
            p.reverb = StyleReverb(room: .smallRoom, wetPercent: s(15, 25, 35), tailSeconds: 1.5)
        case .choppedScrewed:
            p.speed = s(0.82, 0.75, 0.68)
            p.chop = Chop(everyBars: Int(s(8, 4, 2).rounded()), stutter: t >= 0.75)
        case .minus:
            p.stemMix = StemMix(vocals: 1 - t, music: 1)
        case .acapella:
            p.stemMix = StemMix(vocals: 1, music: 1 - t)
        }
        return p
    }

    /// Сдвиг тона varispeed, центы: 1200 · log2(скорость).
    public var pitchCents: Double { 1_200 * log2(max(speed, 0.01)) }

    public var tailSeconds: Double { reverb?.tailSeconds ?? 0 }

    /// Есть работа для AU (varispeed или реверб).
    public var hasRack: Bool { abs(speed - 1) > 1e-9 || reverb != nil }

    /// Есть работа для Swift-звеньев.
    public var hasProcessor: Bool {
        highShelfDB != 0 || lowShelfDB != 0 || lowPassHz != nil || wow != nil || chorus != nil || pan8D != nil
            || crush != nil || saturationDrive != nil || chop != nil
    }

    /// Есть подложка (треск).
    public var hasBed: Bool { crackle != nil }

    /// Стиль на клипе (дорожке): темп держит проект, поэтому скорость уходит в тон (`pitchCents`), varispeed нет.
    public var forClip: StyleParams {
        var p = self
        p.speed = 1
        return p
    }
}

/// Длина и сетка после стиля.
public enum StyleTiming {
    /// Кадры выхода: контент / скорость (округление) + хвост реверба.
    public static func outputFrames(contentFrames: Int, params: StyleParams,
                                    sampleRate: Double = MashupConstants.sampleRate) -> Int {
        Int((Double(contentFrames) / max(params.speed, 0.01)).rounded())
            + Int((params.tailSeconds * sampleRate).rounded())
    }

    /// Длина без хвоста: 240 с при ×1,25 → 192 с.
    public static func outputSeconds(contentSeconds: Double, speed: Double) -> Double {
        contentSeconds / max(speed, 0.01)
    }

    /// Темп после varispeed: 120 BPM × 1,25 → 150.
    public static func scaled(bpm: Double, speed: Double) -> Double { bpm * speed }

    /// Моменты долей после varispeed: × 1 / скорость (×1,25 → × 0,8).
    public static func scaled(beats: [Double], speed: Double) -> [Double] {
        beats.map { $0 / max(speed, 0.01) }
    }
}
