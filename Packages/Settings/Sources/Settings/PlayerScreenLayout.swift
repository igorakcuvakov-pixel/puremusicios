import Foundation

/// Ряд экрана «Сейчас играет» сверху вниз (план 11). «⌄» и строки ошибок в раскладку не входят: они всегда на месте.
public enum PlayerRow: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Обложка; «Текст» встаёт на её место.
    case cover
    /// Название с ♥ и исполнитель.
    case title
    /// Перемотка и подпись качества.
    case progress
    /// Назад, играть/пауза, вперёд — не выключается.
    case transport
    /// Системная громкость.
    case volume
    /// Плитки.
    case tiles

    public var id: Self { self }

    public var title: String {
        switch self {
        case .cover: "Обложка"
        case .title: "Название и исполнитель"
        case .progress: "Перемотка"
        case .transport: "Назад, пауза, вперёд"
        case .volume: "Громкость"
        case .tiles: "Плитки"
        }
    }

    /// Без этого ряда экран теряет смысл: двигать можно, выключить нельзя.
    public var isRequired: Bool { self == .transport }
}

/// Плитка нижнего ряда.
public enum PlayerTile: String, Codable, CaseIterable, Sendable, Identifiable {
    case lyrics, queue, equalizer, radio, shuffle
    case repeatMode = "repeat"
    /// Выбор вывода: AirPlay, Bluetooth, динамик.
    case output

    public var id: Self { self }

    public var title: String {
        switch self {
        case .lyrics: "Текст"
        case .queue: "Очередь"
        case .equalizer: "Эквалайзер"
        case .radio: "Радио"
        case .shuffle: "Перемешать"
        case .repeatMode: "Повтор"
        case .output: "Вывод"
        }
    }

    public var systemImage: String {
        switch self {
        case .lyrics: "quote.bubble"
        case .queue: "list.bullet"
        case .equalizer: "slider.vertical.3"
        case .radio: "dot.radiowaves.left.and.right"
        case .shuffle: "shuffle"
        case .repeatMode: "repeat"
        case .output: "airplay.audio"
        }
    }
}

/// Мелочь без своего места: только показать или спрятать.
public enum PlayerDetail: String, Codable, CaseIterable, Sendable, Identifiable {
    case radioCapsule, moreMenu, like, saveStream, quality

    public var id: Self { self }

    public var title: String {
        switch self {
        case .radioCapsule: "Капсула радио наверху"
        case .moreMenu: "Меню «⋯»"
        case .like: "♥ «Мне нравится»"
        case .saveStream: "⤓ «Сохранить» у потока"
        case .quality: "Качество под перемоткой"
        }
    }
}

/// Раскладка «Сейчас играет» (план 11): порядок и видимость рядов и плиток, видимость деталей.
/// Хранится JSON в «plastinka.player.layout». Чтение терпимое: незнакомое и дубли выбрасываются, недостающее (новое
/// в следующей версии) встаёт после своего соседа по умолчанию с видимостью по умолчанию; «Кнопки» всегда видны,
/// лишние плитки сверх `maxTiles` выключаются.
public struct PlayerScreenLayout: JSONSettingsValue, Equatable {
    public struct Slot<Element: Sendable & Equatable>: Equatable, Sendable {
        public var element: Element
        public var isOn: Bool

        public init(_ element: Element, isOn: Bool) {
            self.element = element
            self.isOn = isOn
        }
    }

    /// Шестая плитка не помещается по ширине iPhone с подписью 11 pt.
    public static let maxTiles = 5
    static let version = 1

    public private(set) var rows: [Slot<PlayerRow>]
    public private(set) var tiles: [Slot<PlayerTile>]
    public private(set) var hiddenDetails: Set<PlayerDetail>

    /// Экран редизайна A: обложка, название, перемотка, кнопки, плитки «Текст», «Очередь», «Эквалайзер», «Радио».
    public static let standard = PlayerScreenLayout(
        rows: [.init(.cover, isOn: true), .init(.title, isOn: true), .init(.progress, isOn: true),
               .init(.transport, isOn: true), .init(.volume, isOn: false), .init(.tiles, isOn: true)],
        tiles: [.init(.lyrics, isOn: true), .init(.queue, isOn: true), .init(.equalizer, isOn: true),
                .init(.radio, isOn: true), .init(.shuffle, isOn: false), .init(.repeatMode, isOn: false),
                .init(.output, isOn: false)],
        hiddenDetails: [])

    init(rows: [Slot<PlayerRow>], tiles: [Slot<PlayerTile>], hiddenDetails: Set<PlayerDetail>) {
        self.rows = rows
        self.tiles = tiles
        self.hiddenDetails = hiddenDetails
    }

    // MARK: - Чтение

    public var visibleRows: [PlayerRow] { rows.filter(\.isOn).map(\.element) }
    public var visibleTiles: [PlayerTile] { tiles.filter(\.isOn).map(\.element) }

    public func isOn(_ row: PlayerRow) -> Bool { rows.first { $0.element == row }?.isOn ?? false }
    public func isOn(_ tile: PlayerTile) -> Bool { tiles.first { $0.element == tile }?.isOn ?? false }
    public func shows(_ detail: PlayerDetail) -> Bool { !hiddenDetails.contains(detail) }

    /// Включённую плитку можно оставить; новую — пока включено меньше `maxTiles`.
    public func canEnable(_ tile: PlayerTile) -> Bool {
        isOn(tile) || visibleTiles.count < Self.maxTiles
    }

    // MARK: - Правка

    /// Перестановка с семантикой SwiftUI `onMove`: `destination` — место в исходном массиве.
    public mutating func moveRows(from source: IndexSet, to destination: Int) {
        rows = Self.moved(rows, from: source, to: destination)
    }

    public mutating func moveTiles(from source: IndexSet, to destination: Int) {
        tiles = Self.moved(tiles, from: source, to: destination)
    }

    /// Обязательный ряд не выключается.
    public mutating func set(_ row: PlayerRow, on: Bool) {
        guard let index = rows.firstIndex(where: { $0.element == row }) else { return }
        rows[index].isOn = on || row.isRequired
    }

    /// Сверх `maxTiles` не включается.
    public mutating func set(_ tile: PlayerTile, on: Bool) {
        guard let index = tiles.firstIndex(where: { $0.element == tile }), !on || canEnable(tile) else { return }
        tiles[index].isOn = on
    }

    public mutating func set(_ detail: PlayerDetail, on: Bool) {
        if on { hiddenDetails.remove(detail) } else { hiddenDetails.insert(detail) }
    }

    static func moved<T>(_ items: [T], from source: IndexSet, to destination: Int) -> [T] {
        guard !source.isEmpty, source.allSatisfy(items.indices.contains), (0...items.count).contains(destination) else {
            return items
        }
        let moving = source.map { items[$0] }
        var rest = items.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        rest.insert(contentsOf: moving, at: destination - source.count { $0 < destination })
        return rest
    }

    // MARK: - JSON

    private struct RawSlot: Codable {
        var element: String
        var isOn: Bool?
    }

    private enum CodingKeys: String, CodingKey {
        case version, rows, tiles, hiddenDetails
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawRows = try container.decodeIfPresent([RawSlot].self, forKey: .rows) ?? []
        let rawTiles = try container.decodeIfPresent([RawSlot].self, forKey: .tiles) ?? []
        let rawHidden = try container.decodeIfPresent([String].self, forKey: .hiddenDetails) ?? []
        rows = Self.repaired(rawRows, standard: Self.standard.rows)
        tiles = Self.repaired(rawTiles, standard: Self.standard.tiles)
        hiddenDetails = Set(rawHidden.compactMap(PlayerDetail.init(rawValue:)))
        for index in rows.indices where rows[index].element.isRequired { rows[index].isOn = true }
        var shown = 0
        for index in tiles.indices where tiles[index].isOn {
            shown += 1
            if shown > Self.maxTiles { tiles[index].isOn = false }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.version, forKey: .version)
        try container.encode(rows.map { RawSlot(element: $0.element.rawValue, isOn: $0.isOn) }, forKey: .rows)
        try container.encode(tiles.map { RawSlot(element: $0.element.rawValue, isOn: $0.isOn) }, forKey: .tiles)
        try container.encode(hiddenDetails.map(\.rawValue).sorted(), forKey: .hiddenDetails)
    }

    /// Знакомое и без дублей — по порядку из JSON; недостающее — после ближайшего соседа по умолчанию.
    private static func repaired<E: RawRepresentable<String> & Sendable & Equatable>(
        _ raw: [RawSlot], standard: [Slot<E>]
    ) -> [Slot<E>] {
        var result: [Slot<E>] = []
        for item in raw {
            guard let element = E(rawValue: item.element), !result.contains(where: { $0.element == element }) else {
                continue
            }
            let fallback = standard.first { $0.element == element }?.isOn ?? false
            result.append(Slot(element, isOn: item.isOn ?? fallback))
        }
        for (position, slot) in standard.enumerated() where !result.contains(where: { $0.element == slot.element }) {
            let neighbour = standard[..<position].reversed().lazy
                .compactMap { previous in result.firstIndex { $0.element == previous.element } }
                .first
            result.insert(slot, at: neighbour.map { $0 + 1 } ?? 0)
        }
        return result
    }
}
