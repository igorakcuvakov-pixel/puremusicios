import Foundation

/// Правила сопоставления альбомов и треков (план 02, раунд 3).
enum AlbumMatching {
    /// Регистр, ё/е, лишние пробелы; ремастер в скобках («(Remastered 2009)», «[2017 Remaster]») и через тире
    /// («- 2017 Remaster») отброшен. Прочие скобки — часть названия: «(For A Film)», «(Piano Version)».
    /// Горячий путь: библиотека из полутора тысяч треков нормализуется при каждом тапе по потоку (`RadioLibrary`).
    /// Литеральный Swift Regex стоил ≈ 0,1 мс на вызов — 0,3 с на библиотеку на главном потоке (заморозка тапа
    /// в «Плейлисте дня»); без «remaster»/«ремастер» в названии регулярки не нужны вовсе, с ними — заранее собранные
    /// NSRegularExpression (те же шаблоны, результат тот же — `AlbumMatchingTests.normalizedMatchesRegexReference`).
    static func normalized(_ title: String) -> String {
        var text = title.lowercased().replacingOccurrences(of: "ё", with: "е")
        if text.contains("remaster") || text.contains("ремастер") {
            let mutable = NSMutableString(string: text)
            for pattern in remasterPatterns {
                pattern.replaceMatches(in: mutable, range: NSRange(location: 0, length: mutable.length), withTemplate: "")
            }
            text = mutable as String
        }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Ремастер в скобках, затем через тире до конца строки (порядок важен: как у прежних двух `replacing`).
    nonisolated(unsafe) static let remasterPatterns: [NSRegularExpression] = [
        #"\s*[\(\[][^\)\]]*(remaster|ремастер)[^\)\]]*[\)\]]"#,
        #"\s+[-–—]\s+[^-–—]*(remaster|ремастер).*$"#,
    ].map { try! NSRegularExpression(pattern: $0) }

    /// Разделители артистов в строке YouTube Music (hl=ru: «A, B и C», «A & B», «feat.»).
    static let artistSeparators = [" & ", ", ", " и ", " feat. ", " ft. "]

    /// Имя целиком и каждое имя из списка, нормализованные.
    static func artistNames(_ artist: String) -> Set<String> {
        var names: Set<String> = [normalized(artist)]
        var parts = [artist.lowercased()]
        for separator in artistSeparators {
            parts = parts.flatMap { $0.components(separatedBy: separator) }
        }
        names.formUnion(parts.map(normalized).filter { !$0.isEmpty })
        return names
    }

    /// Совпадают целиком или общим именем из списка («Radiohead» и «Radiohead & Thom Yorke»).
    static func artistsMatch(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return false }
        return !artistNames(a).isDisjoint(with: artistNames(b))
    }

    /// Правило 3: название И артист; при равенстве «Альбом» раньше «Сингла»/«EP», дальше — порядок сервера.
    /// Артист неизвестен → nil (поправка 1: одно название слишком часто совпадает с чужим релизом).
    static func pickAlbum(_ refs: [AlbumRef], artist: String?, title: String) -> AlbumRef? {
        guard let artist = known(artist) else { return nil }
        let wanted = normalized(title)
        let matches = refs.filter { normalized($0.title) == wanted && artistsMatch(artist, $0.artist) }
        return matches.first { $0.kind == .album } ?? matches.first
    }

    /// Артист трека для правила 2: свой (сборник), иначе артист альбома; пустой — неизвестен.
    static func trackArtist(_ track: AlbumTrack, in album: AlbumDetails) -> String? {
        known(track.artist) ?? known(album.artist)
    }

    /// Пустая строка или одни пробелы — артиста нет.
    static func known(_ artist: String?) -> String? {
        guard let artist, !artist.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return artist
    }

    /// Правило 2: обязательны название и артист трека (`trackArtist`); +1 за |длительность − треклист| ≤ 3 с, +1 за тот
    /// же альбом. Лучший по оценке, при равенстве — раньше в выдаче. Никто не прошёл обязательные → nil.
    /// `excluding` — свой videoId серого трека: он не играет, обратно его не берём (поправка 1).
    static func bestMatch(for track: AlbumTrack, in album: AlbumDetails, among songs: [Candidate],
                          excluding ownVideoID: String? = nil) -> Candidate? {
        guard let artist = trackArtist(track, in: album) else { return nil }
        let wanted = normalized(track.title)
        let albumTitle = normalized(album.ref.title)
        var best: (score: Int, song: Candidate)?
        for song in songs where song.providerID != ownVideoID && normalized(song.title) == wanted
            && artistsMatch(artist, song.artist) {
            var score = 0
            if let expected = track.durationSeconds, let actual = song.durationSeconds, abs(expected - actual) <= 3 {
                score += 1
            }
            if song.albumBrowseID == album.ref.browseID || song.album.map(normalized) == albumTitle {
                score += 1
            }
            if score > best?.score ?? -1 { best = (score, song) }
        }
        return best?.song
    }
}
