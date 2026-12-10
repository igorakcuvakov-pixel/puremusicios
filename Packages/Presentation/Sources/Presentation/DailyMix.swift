import Foundation
import Core
import Library
import Sourcing

/// Строка «Плейлиста дня» (план 22): трек библиотеки (играет файлом) или новое — строка YouTube Music (играет потоком).
public struct DailyItem: Equatable, Sendable, Identifiable {
    /// Корзина подбора. rawValue лежит в `daily_mix.kind`.
    public enum Kind: String, Equatable, Sendable, CaseIterable {
        /// С ♥ или дослушанное.
        case familiar
        /// Забытое: не касались 60+ дней.
        case gem
        /// Остальная библиотека: добор, когда журнала и ♥ мало.
        case library
        /// Новое: волны YouTube Music и релизы отслеживаемых.
        case fresh
    }

    public enum Content: Equatable, Sendable {
        case track(LibraryTrack)
        case stream(Candidate)
    }

    public var kind: Kind
    public var content: Content

    public init(kind: Kind, content: Content) {
        self.kind = kind
        self.content = content
    }

    /// id трека библиотеки или `Candidate.id`.
    public var id: String {
        switch content {
        case .track(let track): track.id
        case .stream(let candidate): candidate.id
        }
    }

    /// «<provider>:<id>».
    public var sourceKey: String {
        switch content {
        case .track(let track): track.sourceKey
        case .stream(let candidate): candidate.id
        }
    }

    public var title: String {
        switch content {
        case .track(let track): track.title
        case .stream(let candidate): candidate.title
        }
    }

    public var artist: String? {
        switch content {
        case .track(let track): track.artistName
        case .stream(let candidate): candidate.artist
        }
    }

    /// Длительность, с; неизвестна — 0.
    public var durationSeconds: Double {
        switch content {
        case .track(let track): Double(track.durationMs) / 1_000
        case .stream(let candidate): Double(candidate.durationSeconds ?? 0)
        }
    }

    public var cover: ListCover? {
        switch content {
        case .track(let track): track.coverSHA256.map { .library(sha256: $0) }
        case .stream(let candidate): candidate.thumbnailURL.map { .remote($0) }
        }
    }

    /// Строка для меню, радио и ♥: трек библиотеки — `RadioLibrary.candidate`, поток — он сам.
    public var candidate: Candidate {
        switch content {
        case .track(let track): RadioLibrary.candidate(for: track)
        case .stream(let candidate): candidate
        }
    }

    /// Куда положить ♥ и «Сохранить как плейлист».
    public var listTarget: ListTarget {
        switch content {
        case .track(let track): .track(track.id)
        case .stream(let candidate): .candidate(candidate)
        }
    }

    /// Подпись под исполнителем: «новое», «давно не слушал»; знакомое — без подписи.
    public var badge: String? {
        switch kind {
        case .fresh: "новое"
        case .gem: "давно не слушал"
        case .familiar, .library: nil
        }
    }

    /// Песня: нормализованное название и первый исполнитель (`Wave.song`).
    var song: String {
        switch content {
        case .track(let track): Wave.song(title: track.title, artist: track.artists.first?.name ?? track.artistName)
        case .stream(let candidate): RadioMemory.song(candidate)
        }
    }

    /// Строка в базе.
    public var record: DailyRecord {
        switch content {
        case .track(let track):
            DailyRecord(kind: kind.rawValue, trackID: track.id, sourceKey: track.sourceKey, title: track.title,
                        artist: track.artistName, album: track.albumTitle, artworkURL: nil,
                        durationSeconds: Double(track.durationMs) / 1_000, artists: track.artists)
        case .stream(let candidate):
            DailyRecord(kind: kind.rawValue, trackID: nil, sourceKey: candidate.id, title: candidate.title,
                        artist: candidate.artist, album: candidate.album, artworkURL: candidate.thumbnailURL,
                        durationSeconds: candidate.durationSeconds.map(Double.init),
                        albumBrowseID: candidate.albumBrowseID, artists: candidate.artists)
        }
    }

    /// Из базы: трек есть — файлом, иначе — потоком по снимку. Ключ не разобрать — nil.
    public init?(_ entry: DailyEntry) {
        let kind = Kind(rawValue: entry.record.kind) ?? .library
        if let track = entry.track {
            self.init(kind: kind, content: .track(track))
            return
        }
        let record = entry.record
        guard let key = SourceKey(record.sourceKey) else { return nil }
        let candidate = Candidate(provider: key.provider, providerID: key.providerID, title: record.title,
                                  artist: record.artist, album: record.album,
                                  durationSeconds: record.durationSeconds.map { Int($0.rounded()) },
                                  thumbnailURL: record.artworkURL, albumBrowseID: record.albumBrowseID,
                                  artists: record.artists)
        self.init(kind: kind, content: .stream(candidate))
    }
}

/// Всё, из чего собирается день (читается из базы одним заходом).
public struct DailyInputs: Sendable {
    /// `yyyy-MM-dd`, локальный.
    public var day: String
    public var now: Date
    /// Музыка библиотеки (с файлом), новые сверху. План 26: подкасты отсеяны в `init` — их ключи в `podcastKeys`.
    public var tracks: [LibraryTrack]
    /// План 26: ключи подкастов — не «новое» для дня (уже скачаны), но и не кандидаты.
    public var podcastKeys: Set<String>
    /// «Мне нравится», новые сверху (скачанные и ожидающие).
    public var liked: [ListedTrack]
    public var tallies: [JournalTally]
    /// Вчерашний день (последний собранный раньше): не повторять.
    public var yesterday: [DailyRecord]
    /// Сегодняшний, который заменяет «Обновить»: брать в последнюю очередь, нового — не брать.
    public var replaced: [DailyRecord]
    /// Новые релизы отслеживаемых, свежие первыми.
    public var releases: [ShelfRelease]
    /// Ключи библиотеки (с псевдонимами источников — их знает приложение); пусто — ключи `tracks`.
    public var libraryKeys: Set<String>

    public init(day: String, now: Date, tracks: [LibraryTrack], liked: [ListedTrack] = [], tallies: [JournalTally] = [],
                yesterday: [DailyRecord] = [], replaced: [DailyRecord] = [], releases: [ShelfRelease] = [],
                libraryKeys: Set<String> = []) {
        self.day = day
        self.now = now
        let split = PodcastShelf.split(tracks)
        self.tracks = split.music
        podcastKeys = Set(split.podcasts.map(\.sourceKey))
        self.liked = liked.filter { item in
            if case .saved(let track) = item.content { !track.isPodcast } else { true }
        }
        self.tallies = tallies
        self.yesterday = yesterday
        self.replaced = replaced
        self.releases = releases
        self.libraryKeys = libraryKeys
    }
}

/// Подбор «Плейлиста дня» (план 22): числа, корзины, ярусы, чередование. Без сети и базы — их делает `DailyPlaylist`.
public enum DailyPlan {
    /// Цель: 25 треков — 12 знакомых, 5 забытых, 8 новых; не дольше 100 мин.
    public static let target = 25
    public static let familiarCount = 12
    public static let gemCount = 5
    public static let freshCount = 8
    public static let maxSeconds = 100.0 * 60
    /// Меньше — не плейлист: честный текст вместо него.
    public static let minimumCount = 5
    /// «Недавно звучал» — за 14 дней; «забытое» — не касались 60 дней.
    public static let recentWindow: TimeInterval = 14 * 86_400
    public static let gemAge: TimeInterval = 60 * 86_400
    /// Семян волн; релизов (по первому треку), не старше 30 дней с обнаружения.
    public static let maxSeeds = 4
    public static let maxReleases = 2
    public static let releaseAge: TimeInterval = 30 * 86_400

    // MARK: - День

    /// Локальная дата `yyyy-MM-dd`: полночь календаря — граница дня.
    public static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// «2026-12-06» → «6 декабря».
    public static func title(day: String) -> String {
        let months = ["января", "февраля", "марта", "апреля", "мая", "июня", "июля", "августа", "сентября", "октября",
                      "ноября", "декабря"]
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]) else { return day }
        return "\(parts[2]) \(months[parts[1] - 1])"
    }

    /// Имя плейлиста из «Сохранить как плейлист»: «Плейлист дня — 6 декабря».
    public static func playlistName(day: String) -> String {
        "Плейлист дня — \(title(day: day))"
    }

    // MARK: - Подбор

    /// «Скипаемый»: пропущен ≥ 2 раз и чаще, чем дослушан.
    public static func isHeavySkipper(_ tally: JournalTally) -> Bool {
        tally.skipped >= 2 && tally.skipped > tally.finished
    }

    /// День: забытое (5), знакомое (12), новое (8); недобор — поочерёдно своим и новым; чередование корзин; не больше
    /// 25 треков и 100 мин. fresh — строки волн и релизов по порядку (исключения применяются здесь же).
    public static func select(_ inputs: DailyInputs, fresh: [Candidate]) -> [DailyItem] {
        let tallies = Dictionary(inputs.tallies.compactMap { t in t.trackID.map { ($0, t) } },
                                 uniquingKeysWith: { a, _ in a })
        let liked = Set(inputs.liked.map(\.id))
        let yesterday = Set(inputs.yesterday.map(\.sourceKey))
        let replaced = Set(inputs.replaced.map(\.sourceKey))
        func tier(_ track: LibraryTrack) -> Int {
            if yesterday.contains(track.sourceKey) { return 3 }
            if replaced.contains(track.sourceKey) { return 2 }
            if let last = tallies[track.id]?.lastPlayedAt, inputs.now.timeIntervalSince(last) < recentWindow { return 1 }
            return 0
        }
        func rank(_ tracks: [LibraryTrack]) -> [LibraryTrack] {
            tracks.map { (track: $0, tier: tier($0), noise: noise(inputs.day, $0.id)) }
                .sorted { $0.tier != $1.tier ? $0.tier < $1.tier : $0.noise < $1.noise }
                .map(\.track)
        }
        let eligible = inputs.tracks.filter { track in !(tallies[track.id].map(isHeavySkipper) ?? false) }
        let gemPool = rank(eligible.filter { lastTouched($0, tallies[$0.id]) <= inputs.now.addingTimeInterval(-gemAge) })
        let gems = Array(gemPool.prefix(gemCount))
        let taken = Set(gems.map(\.id))
        let familiarPool = rank(eligible.filter { track in
            !taken.contains(track.id) && (liked.contains(track.id) || (tallies[track.id]?.finished ?? 0) > 0)
        })
        let familiar = Array(familiarPool.prefix(familiarCount))
        let picked = taken.union(familiar.map(\.id))
        // Своё сверх корзин: по ярусу, при равенстве — знакомое, забытое, остальное; потом «шум дня».
        let kindOrder: [DailyItem.Kind: Int] = [.familiar: 0, .gem: 1, .library: 2]
        let familiarIDs = Set(familiarPool.map(\.id))
        let gemIDs = Set(gemPool.map(\.id))
        let ownRest: [DailyItem] = eligible.filter { !picked.contains($0.id) }
            .map { track -> (item: DailyItem, tier: Int, order: Int, noise: UInt64) in
                let kind: DailyItem.Kind = familiarIDs.contains(track.id) ? .familiar
                    : gemIDs.contains(track.id) ? .gem : .library
                return (DailyItem(kind: kind, content: .track(track)), tier(track), kindOrder[kind] ?? 2,
                        noise(inputs.day, track.id))
            }
            .sorted { a, b in
                if a.tier != b.tier { return a.tier < b.tier }
                if a.order != b.order { return a.order < b.order }
                return a.noise < b.noise
            }
            .map(\.item)
        let freshPool = freshRows(fresh, inputs: inputs).map { DailyItem(kind: .fresh, content: .stream($0)) }

        var own = gems.map { DailyItem(kind: .gem, content: .track($0)) }
            + familiar.map { DailyItem(kind: .familiar, content: .track($0)) }
        var news = Array(freshPool.prefix(freshCount))
        var ownExtra = ownRest[...]
        var freshExtra = freshPool.dropFirst(freshCount)
        var turnOwn = true
        while own.count + news.count < target, !ownExtra.isEmpty || !freshExtra.isEmpty {
            if turnOwn, let item = ownExtra.popFirst() {
                own.append(item)
            } else if let item = freshExtra.popFirst() {
                news.append(item)
            } else if let item = ownExtra.popFirst() {
                own.append(item)
            }
            turnOwn.toggle()
        }
        return interleave(familiar: own.filter { $0.kind != .gem }, fresh: news, gems: own.filter { $0.kind == .gem })
    }

    /// Гладкое чередование: на каждом месте — корзина с наименьшим (взято + 0,5) / всего; равенство — знакомое, новое,
    /// забытое. До 25 треков или ≥ 100 мин.
    static func interleave(familiar: [DailyItem], fresh: [DailyItem], gems: [DailyItem]) -> [DailyItem] {
        let buckets = [familiar, fresh, gems]
        var taken = [0, 0, 0]
        var result: [DailyItem] = []
        var seconds = 0.0
        while result.count < target, seconds < maxSeconds {
            var best: Int?
            var bestScore = Double.infinity
            for b in buckets.indices where taken[b] < buckets[b].count {
                let score = (Double(taken[b]) + 0.5) / Double(buckets[b].count)
                if score < bestScore {
                    best = b
                    bestScore = score
                }
            }
            guard let b = best else { break }
            let item = buckets[b][taken[b]]
            taken[b] += 1
            result.append(item)
            seconds += item.durationSeconds
        }
        return result
    }

    /// Новое без исключённого: библиотека (ключи и песни), весь журнал, вчерашнее, заменяемое сегодняшнее, ♥ ожидающие;
    /// без повторов (тот же id или та же песня).
    static func freshRows(_ rows: [Candidate], inputs: DailyInputs) -> [Candidate] {
        var memory = exclusion(inputs)
        var result: [Candidate] = []
        for row in rows where !memory.contains(row) {
            memory.insert(row)
            result.append(row)
        }
        return result
    }

    /// Чего не предлагать новым.
    static func exclusion(_ inputs: DailyInputs) -> RadioMemory {
        var ids = inputs.libraryKeys.union(inputs.tracks.map(\.sourceKey)).union(inputs.podcastKeys)
        var songs = Set(inputs.tracks.map { Wave.song(title: $0.title, artist: $0.artists.first?.name ?? $0.artistName) })
        for tally in inputs.tallies {
            ids.insert(tally.key)
            songs.insert(Wave.song(title: tally.title, artist: tally.artist))
        }
        for record in inputs.yesterday + inputs.replaced {
            ids.insert(record.sourceKey)
            songs.insert(Wave.song(title: record.title, artist: record.artists.first?.name ?? record.artist))
        }
        for item in inputs.liked {
            ids.insert(item.sourceKey)
            if let pending = item.pendingTrack {
                songs.insert(Wave.song(title: pending.title, artist: pending.artists.first?.name ?? pending.artistName))
            }
        }
        return RadioMemory(ids: ids, songs: songs)
    }

    /// Семена волн (≤ 4, разные исполнители): самый дослушанный трек каждого из топа исполнителей журнала (по
    /// дослушанным, потом по прослушиваниям, потом свежести); не хватает — ♥ (новые первыми), потом библиотека (новые
    /// первыми). «Скипаемые» и свои файлы семенами не бывают.
    public static func seeds(_ inputs: DailyInputs) -> [Candidate] {
        let byID = Dictionary(inputs.tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var seeds: [Candidate] = []
        var artists = Set<String>()
        func add(_ candidate: Candidate?) {
            guard let candidate, seeds.count < maxSeeds, candidate.provider != .fileImport,
                  candidate.provider != .mashup else { return }
            let artist = artistKey(candidate.artists.first?.name ?? candidate.artist)
            guard !artists.contains(artist), !seeds.contains(where: { $0.id == candidate.id }) else { return }
            artists.insert(artist)
            seeds.append(candidate)
        }
        struct Score {
            var finished = 0
            var plays = 0
            var last = Date.distantPast
            var best: JournalTally?
        }
        var scores: [String: Score] = [:]
        for tally in inputs.tallies where !isHeavySkipper(tally) && tally.artist != nil {
            var s = scores[artistKey(tally.artist), default: Score()]
            s.finished += tally.finished
            s.plays += tally.plays
            s.last = max(s.last, tally.lastPlayedAt)
            if let best = s.best {
                if (tally.finished, tally.plays, tally.lastPlayedAt) > (best.finished, best.plays, best.lastPlayedAt) {
                    s.best = tally
                }
            } else {
                s.best = tally
            }
            scores[artistKey(tally.artist)] = s
        }
        // Равенство — по имени: словарь обходится в случайном порядке, а день должен собираться одинаково.
        let top = scores.sorted { x, y in
            let (a, b) = (x.value, y.value)
            if a.finished != b.finished { return a.finished > b.finished }
            if a.plays != b.plays { return a.plays > b.plays }
            if a.last != b.last { return a.last > b.last }
            return x.key < y.key
        }.map(\.value)
        for score in top {
            guard let tally = score.best else { continue }
            if let id = tally.trackID, let track = byID[id] {
                add(RadioLibrary.candidate(for: track))
            } else if let key = SourceKey(tally.key) {
                add(Candidate(provider: key.provider, providerID: key.providerID, title: tally.title, artist: tally.artist,
                              album: nil, durationSeconds: nil, thumbnailURL: nil))
            }
        }
        for item in inputs.liked {
            switch item.content {
            case .saved(let track): add(RadioLibrary.candidate(for: track))
            case .pending(let pending): add(pending.candidate)
            }
        }
        for track in inputs.tracks.sorted(by: { $0.createdAt > $1.createdAt }) {
            add(RadioLibrary.candidate(for: track))
        }
        return seeds
    }

    /// Релизы для нового: свежие первыми, не старше 30 дней с обнаружения, не больше двух.
    public static func releases(_ inputs: DailyInputs) -> [ShelfRelease] {
        Array(inputs.releases.filter { inputs.now.timeIntervalSince($0.firstSeenAt) <= releaseAge }.prefix(maxReleases))
    }

    // MARK: - Внутри

    /// Последнее касание: последнее прослушивание или сохранение.
    static func lastTouched(_ track: LibraryTrack, _ tally: JournalTally?) -> Date {
        max(tally?.lastPlayedAt ?? .distantPast, parseStamp(track.createdAt) ?? .distantPast)
    }

    private static let isoPlain = Date.ISO8601FormatStyle()
    private static let isoFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    static func parseStamp(_ stamp: String) -> Date? {
        (try? isoPlain.parse(stamp)) ?? (try? isoFractional.parse(stamp))
    }

    static func artistKey(_ artist: String?) -> String {
        TitleMatching.normalized(artist.flatMap { ArtistCredit.split($0).first } ?? "")
    }

    /// «Шум дня»: FNV-1a 64 от «день|id» — каждый день свой порядок, один и тот же при перезапуске (не `Hasher`).
    static func noise(_ day: String, _ id: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in "\(day)|\(id)".utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }
}
