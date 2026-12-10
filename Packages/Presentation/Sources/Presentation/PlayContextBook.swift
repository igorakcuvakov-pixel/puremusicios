import Foundation
import Library

/// Откуда начато (план 21): место очереди (или поток прослушки) → контекст экрана, с которого оно встало. Решает первое
/// появление места: очередь доигрывает альбом, пока пользователь ушёл в поиск, — это всё ещё «альбом». Поток прослушки
/// (ключ — его id) при новом «слушать» записывается заново (`overwrite`). Помнит последние `limit` ключей.
@MainActor
public final class PlayContextBook {
    public static let defaultLimit = 500

    private var contexts: [String: PlayContext] = [:]
    private var order: [String] = []
    private var known: Set<String> = []
    private let limit: Int

    public init(limit: Int = PlayContextBook.defaultLimit) {
        self.limit = limit
    }

    /// Новые ключи получают context (nil — «не понять», тоже запоминается). Известные остаются, если не overwrite.
    public func note(_ keys: some Sequence<String>, context: PlayContext?, overwrite: Bool = false) {
        for key in keys {
            if known.contains(key) {
                guard overwrite else { continue }
                order.removeAll { $0 == key }
            }
            known.insert(key)
            order.append(key)
            contexts[key] = context
        }
        while order.count > limit {
            let old = order.removeFirst()
            known.remove(old)
            contexts[old] = nil
        }
    }

    public func knows(_ key: String) -> Bool {
        known.contains(key)
    }

    public func context(for key: String) -> PlayContext? {
        contexts[key]
    }
}

/// Правила контекста (план 21) — чистые функции над тем, что видит приложение.
public enum PlayContextRules {
    /// Вкладка корня.
    public enum Tab: Sendable {
        case home, search, mine, other
    }

    /// Страница сверху стека вкладки.
    public enum Page: Sendable {
        case album, artist, playlist, liked, library
    }

    /// Экран, с которого встала очередь. «Сейчас играет» — поверх всего; страница сверху стека — её контекст (плейлист,
    /// перемешанный своей кнопкой, — всё ещё плейлист); иначе перемешивание плеера или «Перемешать всё» — shuffle;
    /// иначе корень вкладки: Главная — «Недавнее», «Поиск» — поиск, «Моё» — библиотека; «Настройки» — не понять.
    public static func screenContext(tab: Tab, page: Page?, nowPlaying: Bool, shuffled: Bool) -> PlayContext? {
        if nowPlaying { return .nowPlaying }
        switch page {
        case .album?: return .album
        case .artist?: return .artist
        case .playlist?: return .playlist
        case .liked?: return .liked
        case .library?: return .library
        case nil: break
        }
        if shuffled { return .shuffle }
        return switch tab {
        case .home: .recent
        case .search: .search
        case .mine: .library
        case .other: nil
        }
    }

    /// «Перемешать всё»: очередь — вся библиотека (от двух треков) не в её порядке.
    public static func isShuffledLibrary(queue: [String], library: [String]) -> Bool {
        queue.count >= 2 && queue.count == library.count && queue != library && Set(queue) == Set(library)
    }

    /// Контекст прослушивания в начале: радио плана 14 и волна — по меткам радио, трек-миксап — mashup, иначе — что
    /// записала книга.
    public static func playContext(noted: PlayContext?, radio: Bool, wave: Bool, mashup: Bool) -> PlayContext? {
        if radio { return wave ? .wave : .radio }
        if mashup { return .mashup }
        return noted
    }

    /// Выход по типу порта (`AVAudioSession.Port.rawValue`) и привязке эквалайзера «это машина».
    public static func route(portType: String, isCar: Bool) -> ListeningRoute {
        if isCar || portType == "CarAudio" { return .car }
        switch portType {
        case "AirPlay": return .airplay
        case "BluetoothA2DPOutput", "BluetoothLE", "BluetoothHFP": return .bluetooth
        case "Headphones", "USBAudio": return .headphones
        case "Speaker", "Receiver": return .speaker
        default: return .other
        }
    }
}
