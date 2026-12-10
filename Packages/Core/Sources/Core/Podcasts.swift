import Foundation

/// Вид записи библиотеки (план 26). rawValue лежит в `track.kind`.
public enum TrackKind: String, Codable, Sendable, CaseIterable {
    case music, podcast
}

/// «Качество подкастов» в «Качество и память»: речь хорошо жмётся — по умолчанию «Эконом».
public enum PodcastQuality: String, Codable, Sendable, CaseIterable {
    case economy
    /// Как музыка: ступень из «Качество и память».
    case music

    /// Ступень упаковки подкаста при выбранной ступени музыки.
    public func step(music: QualityStep) -> QualityStep {
        self == .economy ? .economy : music
    }

    public var titleRU: String {
        switch self {
        case .economy: "Эконом"
        case .music: "Как музыка"
        }
    }
}

/// Настройки «Подкастов» (Настройки → «Подкасты», «Качество и память»): читаются очередью загрузок с любого потока.
/// Ключи — те же, что у `SettingsKey("podcasts.…")` в приложении: «plastinka.» + имя.
public struct PodcastPolicy: Equatable, Sendable {
    public static let autoKey = "plastinka.podcasts.auto"
    public static let thresholdKey = "plastinka.podcasts.threshold"
    public static let qualityKey = "plastinka.podcasts.quality"
    /// Порог, мин: выбор в настройках.
    public static let thresholds = [10, 15, 20, 30]
    public static let defaultThreshold = 10
    public static let standard = PodcastPolicy(isAuto: true, thresholdMinutes: defaultThreshold, quality: .economy)

    /// Длинные видео уходят в «Подкасты» сами.
    public var isAuto: Bool
    public var thresholdMinutes: Int
    public var quality: PodcastQuality

    public init(isAuto: Bool, thresholdMinutes: Int, quality: PodcastQuality) {
        self.isAuto = isAuto
        self.thresholdMinutes = thresholdMinutes
        self.quality = quality
    }

    public var thresholdSeconds: Double { Double(thresholdMinutes * 60) }

    /// Нет значения или мусор — по умолчанию (авто вкл., 10 мин, «Эконом»).
    public static func stored(in defaults: UserDefaults = .standard) -> PodcastPolicy {
        let auto = defaults.object(forKey: autoKey) as? Bool ?? standard.isAuto
        let minutes = (defaults.object(forKey: thresholdKey) as? Int).flatMap { thresholds.contains($0) ? $0 : nil }
        let quality = defaults.string(forKey: qualityKey).flatMap(PodcastQuality.init(rawValue:))
        return PodcastPolicy(isAuto: auto, thresholdMinutes: minutes ?? defaultThreshold, quality: quality ?? .economy)
    }
}

/// Авто-правило: длительность больше порога И источник — видео YouTube, а не песня каталога YouTube Music.
public enum PodcastRule {
    /// Видео — YouTube без альбома каталога (MPREb_…): строка «Видео», ссылка, клип. Песня YouTube Music приходит
    /// с альбомом — то же правило, что у распознавания сохранённого (`SaveBoard.wantsRecognition`).
    public static func isYouTubeVideo(provider: Provider, albumBrowseID: String?) -> Bool {
        provider == .youtube && albumBrowseID == nil
    }

    /// То же при сохранении: кандидат YouTube без альбома — видео (строка «Видео», ссылка); песня каталога приходит
    /// с альбомом (`SaveBoard.wantsRecognition` — то же условие).
    public static func isYouTubeVideo(provider: Provider, hasAlbum: Bool) -> Bool {
        provider == .youtube && !hasAlbum
    }

    /// Вид новой записи по правилу. Длительность неизвестна или авто выключено — музыка.
    public static func autoKind(durationSeconds: Double?, isVideo: Bool, policy: PodcastPolicy) -> TrackKind {
        guard policy.isAuto, isVideo, let durationSeconds, durationSeconds > policy.thresholdSeconds else { return .music }
        return .podcast
    }
}

/// Скорость подкастов: одна на все подкасты, с сохранением тона. Музыка всегда 1×.
public enum PodcastSpeed {
    public static let defaultsKey = "plastinka.podcasts.speed"
    public static let options: [Double] = [0.8, 1.0, 1.25, 1.5, 1.75, 2.0]

    /// Нет значения или не из списка — 1×.
    public static func stored(in defaults: UserDefaults = .standard) -> Double {
        guard let value = defaults.object(forKey: defaultsKey) as? Double, options.contains(value) else { return 1 }
        return value
    }

    public static func store(_ speed: Double, in defaults: UserDefaults = .standard) {
        defaults.set(speed, forKey: defaultsKey)
    }

    /// «1×», «1,25×», «0,8×».
    public static func label(_ speed: Double) -> String {
        let text = speed.formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "ru_RU")))
        return text + "×"
    }
}
