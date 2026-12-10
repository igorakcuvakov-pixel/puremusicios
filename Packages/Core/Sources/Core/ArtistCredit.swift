import Foundation

/// Исполнитель трека: имя и канал YouTube Music (UC…), если известен. Список у трека — в порядке источника
/// (план 16, решение 9).
public struct ArtistCredit: Codable, Equatable, Hashable, Sendable {
    public var name: String
    /// Канал YouTube Music (UC…); nil — только имя (страница исполнителя ищется по имени).
    public var browseID: String?

    public init(name: String, browseID: String? = nil) {
        self.name = name
        self.browseID = browseID
    }

    /// К кому можно перейти: известный список как есть; без него — строка исполнителя, поделённая на имена.
    public static func choices(artist: String?, credits: [ArtistCredit]) -> [ArtistCredit] {
        if !credits.isEmpty { return credits }
        guard let artist else { return [] }
        return split(artist).map { ArtistCredit(name: $0) }
    }

    /// «A, B и C», «A & B», «A feat. B», «A ft. B», «A x B» → имена без повторов (регистр не важен).
    /// Только для треков без списка: «Sweet Dreams, Sleep Tight» поделится неверно — новые треки хранят список.
    public static func split(_ artist: String) -> [String] {
        var seen = Set<String>()
        return artist.split(separator: #/,\s+|\s+(?:&|x|и|feat\.|ft\.)\s+/#.ignoresCase())
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }
}
