import Foundation

/// Пресет — шаблон: выбор создаёт обычный свой профиль (его можно править) с этими десятью ручными полосами.
/// Кривые намеренно больше режут, чем поднимают: подъём съедает запас, и автогейн делает звук тише.
public struct EQPreset: Sendable, Identifiable, Hashable {
    public let id: String
    public let name: String
    public let group: String
    public let kind: ProfileKind
    /// Усиление полос 31, 63, 125, 250, 500, 1к, 2к, 4к, 8к, 16к, дБ.
    public let gains: [Double]

    public init(id: String, name: String, group: String, kind: ProfileKind, gains: [Double]) {
        self.id = id
        self.name = name
        self.group = group
        self.kind = kind
        self.gains = gains
    }

    /// Ручные полосы пресета: только усиление, частоты и Q — по умолчанию.
    public var manual: ManualEQ { ManualEQ(bands: gains.map { ManualBand(gainDB: $0) }) }

    /// Группы в порядке каталога.
    public static var groups: [String] {
        var seen: [String] = []
        for preset in all where !seen.contains(preset.group) { seen.append(preset.group) }
        return seen
    }

    public static func presets(in group: String) -> [EQPreset] { all.filter { $0.group == group } }

    public static let all: [EQPreset] = [
        EQPreset(id: "cayenne-bose", name: "Cayenne · Bose Surround", group: "Porsche Cayenne", kind: .car,
                 gains: [0, -1, -2.5, -2, -0.5, 0, 1, 0.5, 0, 1]),
        EQPreset(id: "cayenne-burmester", name: "Cayenne · Burmester 3D", group: "Porsche Cayenne", kind: .car,
                 gains: [1, 0, -1.5, -1.5, 0, 0, 0, -1, -1.5, -0.5]),
        EQPreset(id: "cayenne-stock", name: "Cayenne · штатная аудиосистема", group: "Porsche Cayenne", kind: .car,
                 gains: [1.5, 1, -1, -2, -1, 0, 1, 1, 0.5, 1]),
        EQPreset(id: "car-suv", name: "Внедорожник", group: "Машины", kind: .car,
                 gains: [0, -1, -2, -1.5, -0.5, 0, 0.5, 0.5, 0, 0.5]),
        EQPreset(id: "car-sedan", name: "Седан", group: "Машины", kind: .car,
                 gains: [1, 0.5, -1, -1, 0, 0, 0.5, 0.5, 0, 0.5]),
        EQPreset(id: "speaker-bluetooth", name: "Bluetooth-колонка (JBL, Marshall)", group: "Колонки", kind: .speaker,
                 gains: [-2, 0, 0.5, -0.5, 0, 0, 0.5, 1, 0.5, 1]),
        EQPreset(id: "speaker-smart", name: "Умная колонка (HomePod, Яндекс Станция)", group: "Колонки", kind: .speaker,
                 gains: [-1, -0.5, -1, -0.5, 0, 0, 0.5, 0.5, 0.5, 1]),
        EQPreset(id: "hp-anc", name: "Накладные с шумодавом (Sony, Bose)", group: "Наушники", kind: .headphones,
                 gains: [-1, -1, -0.5, -0.5, 0, 0, 0.5, 1, 0, 0]),
        EQPreset(id: "hp-wired", name: "Проводные вкладыши", group: "Наушники", kind: .headphones,
                 gains: [1.5, 1, 0.5, 0, 0, 0, 0, -0.5, 0, 0.5]),
    ]
}
