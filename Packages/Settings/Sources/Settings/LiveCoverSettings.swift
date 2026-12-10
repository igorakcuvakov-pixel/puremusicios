import Foundation

/// «Живая обложка» (план 11): обложка и фон «Сейчас играет» двигаются под музыку — только от настоящего сигнала
/// (бас своего движка или ленты эквалайзера, сетка долей анализа). Хранится JSON в «plastinka.player.liveCover».
/// Чтение терпимое: нет поля или незнакомое значение — значение по умолчанию этого поля. Старое поле `band` («на что
/// реагирует») не читается и не пишется: движение всегда от баса.
public struct LiveCoverSettings: JSONSettingsValue, Equatable {
    public enum Style: String, Codable, CaseIterable, Sendable, Identifiable {
        /// Масштаб и мягкое свечение от баса.
        case breathe
        /// Ореол цвета обложки от баса, вспышка на долях.
        case halo
        /// Толчок масштаба на долях, сильнее — на сильной.
        case beat
        /// Круги от обложки на долях.
        case ripples
        /// Полосы вокруг обложки от энергии полос: снизу бас, по бокам середина, сверху верх.
        case spectrum
        /// Лента баса последних двух секунд течёт по низу обложки.
        case wave
        /// Мягкое цветное поле в цвет обложки дышит от баса; пятна плывут, только пока звучит.
        case aura
        /// Обложка — пластинка: крутится 33⅓ по позиции воспроизведения, на паузе стоит, перемотка — скретч.
        case vinyl
        /// Стиль по музыке: спокойная — «Дыхание», плотный ритм — «Бит»; переход плавный.
        case auto

        public var id: Self { self }

        public var title: String {
            switch self {
            case .breathe: "Дыхание"
            case .halo: "Ореол"
            case .beat: "Бит"
            case .ripples: "Круги"
            case .spectrum: "Спектр"
            case .wave: "Волна"
            case .aura: "Аура"
            case .vinyl: "Винил"
            case .auto: "Авто"
            }
        }

        public var caption: String {
            switch self {
            case .breathe: "Обложка мягко дышит от баса, вокруг — свечение в цвет обложки."
            case .halo: "Ореол в цвет обложки разгорается от баса и вспыхивает на долях — не чаще трёх раз в секунду."
            case .beat: "Обложка толкается на каждой доле, сильнее — на первой доле такта."
            case .ripples: "На долях от обложки расходятся круги, как по воде."
            case .spectrum: "Вокруг обложки — полосы спектра: снизу бас, по бокам голос и середина, сверху верх."
            case .wave: "По низу обложки течёт лента баса последних двух секунд."
            case .aura: "За обложкой — мягкое цветное поле: дышит от баса, пятна плывут, пока звучит музыка."
            case .vinyl: "Обложка становится пластинкой: крутится 33⅓ оборота, пока играет, стоит на паузе, при перемотке — скретч."
            case .auto: "Сам выбирает по музыке: спокойная — «Дыхание», плотный ритм — «Бит». Меняет стиль плавно."
            }
        }
    }

    /// Тактильный отклик на доли.
    public enum Haptics: String, Codable, CaseIterable, Sendable, Identifiable {
        case off, light, strong

        public var id: Self { self }

        public var title: String {
            switch self {
            case .off: "Выкл"
            case .light: "Лёгкий"
            case .strong: "Сильный"
            }
        }
    }

    /// Чему следует движение: огибающей баса или ударам.
    public enum Motion: String, Codable, CaseIterable, Sendable, Identifiable {
        /// Плавно за басом.
        case smooth
        /// Толчками на долях и ударах, между ними — спад.
        case beats

        public var id: Self { self }

        public var title: String {
            switch self {
            case .smooth: "Плавно"
            case .beats: "По битам"
            }
        }
    }

    /// Цвет эффекта: из обложки или из небольшой палитры.
    public enum Tint: String, Codable, CaseIterable, Sendable, Identifiable {
        case cover, white, amber, coral, lilac, azure, mint

        public var id: Self { self }

        public var title: String {
            switch self {
            case .cover: "Из обложки"
            case .white: "Белый"
            case .amber: "Янтарь"
            case .coral: "Коралл"
            case .lilac: "Сирень"
            case .azure: "Лазурь"
            case .mint: "Мята"
            }
        }

        /// sRGB 0…1; nil — цвет берётся из обложки.
        public var rgb: (red: Double, green: Double, blue: Double)? {
            switch self {
            case .cover: nil
            case .white: (0.96, 0.96, 0.98)
            case .amber: (1.0, 0.72, 0.2)
            case .coral: (1.0, 0.45, 0.4)
            case .lilac: (0.72, 0.55, 1.0)
            case .azure: (0.3, 0.65, 1.0)
            case .mint: (0.35, 0.9, 0.7)
            }
        }
    }

    public var isOn: Bool
    public var style: Style
    /// 0…1; NaN — значение по умолчанию.
    public var intensity: Double {
        didSet { intensity = Self.clamped(intensity) }
    }
    /// Сила тряски на сильных долях 0…1, 0 — не трясёт (с «Уменьшением движения» не трясёт никогда).
    /// NaN — 0. Старый тумблер «Тряска» читается так: включён — `legacyShake`, выключен — 0.
    public var shake: Double {
        didSet { shake = Self.clampedShake(shake) }
    }
    /// Фон «Сейчас играет» светлеет в такт.
    public var background: Bool
    /// Отдача на долях (Taptic Engine), по умолчанию выключена.
    public var haptics: Haptics
    /// Плавно за басом или толчками по долям.
    public var motion: Motion
    /// Цвет эффекта.
    public var tint: Tint

    /// Включённый старый тумблер «Тряска на сильных долях» — середина ползунка: та же тряска, что была.
    public static let legacyShake = 0.5

    /// Включено, «Дыхание», 0,5, без тряски, фон в такт, без отдачи, плавно, цвет из обложки.
    public static let standard = LiveCoverSettings(isOn: true, style: .breathe, intensity: 0.5, shake: 0,
                                                   background: true)

    public init(isOn: Bool, style: Style, intensity: Double, shake: Double, background: Bool,
                haptics: Haptics = .off, motion: Motion = .smooth, tint: Tint = .cover) {
        self.isOn = isOn
        self.style = style
        self.intensity = Self.clamped(intensity)
        self.shake = Self.clampedShake(shake)
        self.background = background
        self.haptics = haptics
        self.motion = motion
        self.tint = tint
    }

    static func clamped(_ value: Double) -> Double {
        value.isNaN ? 0.5 : min(max(value, 0), 1)
    }

    static func clampedShake(_ value: Double) -> Double {
        value.isNaN ? 0 : min(max(value, 0), 1)
    }

    /// `shake` — старый тумблер (Bool), `shakeStrength` — ползунок.
    private enum CodingKeys: String, CodingKey {
        case isOn, style, intensity, shake, shakeStrength, background, haptics, motion, tint
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let standard = Self.standard
        isOn = (try? container.decodeIfPresent(Bool.self, forKey: .isOn)) ?? standard.isOn
        style = (try? container.decodeIfPresent(String.self, forKey: .style)).flatMap(Style.init(rawValue:))
            ?? standard.style
        intensity = Self.clamped((try? container.decodeIfPresent(Double.self, forKey: .intensity)) ?? standard.intensity)
        if let strength = try? container.decodeIfPresent(Double.self, forKey: .shakeStrength) {
            shake = Self.clampedShake(strength)
        } else if let legacy = try? container.decodeIfPresent(Bool.self, forKey: .shake) {
            shake = legacy ? Self.legacyShake : 0
        } else {
            shake = standard.shake
        }
        background = (try? container.decodeIfPresent(Bool.self, forKey: .background)) ?? standard.background
        haptics = (try? container.decodeIfPresent(String.self, forKey: .haptics)).flatMap(Haptics.init(rawValue:))
            ?? standard.haptics
        motion = (try? container.decodeIfPresent(String.self, forKey: .motion)).flatMap(Motion.init(rawValue:))
            ?? standard.motion
        tint = (try? container.decodeIfPresent(String.self, forKey: .tint)).flatMap(Tint.init(rawValue:))
            ?? standard.tint
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(isOn, forKey: .isOn)
        try container.encode(style.rawValue, forKey: .style)
        try container.encode(intensity, forKey: .intensity)
        try container.encode(shake, forKey: .shakeStrength)
        try container.encode(background, forKey: .background)
        try container.encode(haptics.rawValue, forKey: .haptics)
        try container.encode(motion.rawValue, forKey: .motion)
        try container.encode(tint.rawValue, forKey: .tint)
    }
}
