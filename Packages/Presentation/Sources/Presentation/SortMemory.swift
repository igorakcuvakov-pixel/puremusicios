import Foundation
import Observation
import Library

/// Сортировка списков (план 27): экраны «Моё», память выбора и подписи меню.

// MARK: - Экраны

extension SortScreen where Key == TrackSortKey {
    /// «Треки»: по умолчанию — новые сверху.
    public static var tracks: Self { Self(id: "tracks", keys: TrackSortKey.allCases, defaultChoice: SortChoice(.dateAdded)) }
}

extension SortScreen where Key == AlbumSortKey {
    public static var albums: Self { Self(id: "albums", keys: AlbumSortKey.allCases, defaultChoice: SortChoice(.dateAdded)) }
}

extension SortScreen where Key == ArtistSortKey {
    public static var artists: Self { Self(id: "artists", keys: ArtistSortKey.allCases, defaultChoice: SortChoice(.name)) }
}

extension SortScreen where Key == PlaylistSortKey {
    /// «Плейлисты»: своего порядка нет — по умолчанию новые сверху, как было.
    public static var playlists: Self {
        Self(id: "playlists", keys: PlaylistSortKey.allCases, defaultChoice: SortChoice(.dateCreated))
    }
}

extension SortScreen where Key == ListSortKey {
    /// Плейлист: «Мой порядок» по умолчанию; выбор помнится у каждого плейлиста свой.
    public static func playlist(_ id: String) -> Self {
        Self(id: "playlist.\(id)", keys: [.manual, .title, .artist, .duration], defaultChoice: SortChoice(.manual))
    }

    /// «Мне нравится»: новые ♥ сверху.
    public static var liked: Self {
        Self(id: "liked", keys: [.dateLiked, .title, .artist, .duration], defaultChoice: SortChoice(.dateLiked))
    }
}

// MARK: - Память

/// Выбор сортировки и фильтры по экранам — в UserDefaults приложения: «plastinka.sort.<экран>» = «ключ.направление»,
/// «plastinka.sort.<экран>.filter» = «liked,noCover». Выбор по умолчанию не хранится (ключ удаляется). Чужое или
/// устаревшее значение (ключа нет среди ключей экрана) читается как выбор по умолчанию. Ключи «plastinka.*» попадают
/// в резервную копию настроек сами (план 23).
@MainActor @Observable
public final class SortMemory {
    public nonisolated static let prefix = "plastinka.sort."

    @ObservationIgnored private let defaults: UserDefaults
    /// Номер правки: чтение отмечает его, запись меняет — экран перерисуется после выбора.
    private var revision = 0

    /// `defaults` — `.standard` в приложении, `UserDefaults(suiteName:)` в тестах.
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func choice<Key>(for screen: SortScreen<Key>) -> SortChoice<Key> {
        _ = revision
        guard let stored = defaults.string(forKey: Self.prefix + screen.id),
              let choice = SortChoice<Key>(stored: stored), screen.keys.contains(choice.key) else {
            return screen.defaultChoice
        }
        return choice
    }

    public func set<Key>(_ choice: SortChoice<Key>, for screen: SortScreen<Key>) {
        let key = Self.prefix + screen.id
        if choice == screen.defaultChoice {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(choice.stored, forKey: key)
        }
        revision += 1
    }

    /// Фильтры экрана; незнакомые значения пропускаются.
    public func filters<Filter: RawRepresentable & Hashable>(for screenID: String,
                                                             as type: Filter.Type = Filter.self) -> Set<Filter>
    where Filter.RawValue == String {
        _ = revision
        guard let stored = defaults.string(forKey: Self.prefix + screenID + ".filter") else { return [] }
        return Set(stored.split(separator: ",").compactMap { Filter(rawValue: String($0)) })
    }

    public func set<Filter: RawRepresentable & Hashable>(filters: Set<Filter>, for screenID: String)
    where Filter.RawValue == String {
        let key = Self.prefix + screenID + ".filter"
        if filters.isEmpty {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(filters.map(\.rawValue).sorted().joined(separator: ","), forKey: key)
        }
        revision += 1
    }

    /// Экрана больше нет (плейлист удалён): его выбор и фильтры забываются.
    public func forget(screenID: String) {
        defaults.removeObject(forKey: Self.prefix + screenID)
        defaults.removeObject(forKey: Self.prefix + screenID + ".filter")
        revision += 1
    }
}
