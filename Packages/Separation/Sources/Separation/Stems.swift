import Foundation

/// Стем HTDemucs v4 — в порядке выходов модели.
public enum Stem: String, CaseIterable, Sendable, Codable {
    case drums, bass, other, vocals

    /// Подпись в интерфейсе.
    public var title: String {
        switch self {
        case .drums: "Ударные"
        case .bass: "Бас"
        case .other: "Остальное"
        case .vocals: "Вокал"
        }
    }
}

/// Готовые стемы одной версии файла: `<кэш>/<fileVersionID>/{drums,bass,other,vocals}.caf` + `manifest.json`.
/// Без сжатия каждый CAF — PCM float32, 44,1 кГц, стерео; со сжатием (`StemEncoding`, у миксапов — Opus 128)
/// — то, что записал кодер (Opus: 48 кГц). Сумма четырёх ≈ исходный микс. Читаются одинаково — `AVAudioFile`.
public struct Stems: Sendable, Equatable {
    public let fileVersionID: String
    public let directory: URL
    public let sampleRate: Double
    /// Длина каждого стема в кадрах (`sampleRate`).
    public let frames: Int64
    /// Кодек сжатия (`StemEncoding.codec`); nil — PCM float32 без сжатия.
    public var codec: String? = nil

    public init(fileVersionID: String, directory: URL, sampleRate: Double, frames: Int64, codec: String? = nil) {
        self.fileVersionID = fileVersionID
        self.directory = directory
        self.sampleRate = sampleRate
        self.frames = frames
        self.codec = codec
    }

    public func url(for stem: Stem) -> URL { directory.appending(path: "\(stem.rawValue).caf") }

    public var urls: [Stem: URL] { Dictionary(uniqueKeysWithValues: Stem.allCases.map { ($0, url(for: $0)) }) }

    public var duration: TimeInterval { Double(frames) / sampleRate }
}

/// Прогресс разделения: куски модели (по 7,8 с звука).
public struct SeparationProgress: Sendable, Equatable {
    public let completedChunks: Int
    public let totalChunks: Int

    public var fractionCompleted: Double { totalChunks == 0 ? 0 : Double(completedChunks) / Double(totalChunks) }
}

/// Сжатие стемов после разделения: модель пишет float32, кодер перекладывает каждый стем в свой формат
/// (`encode(источник, назначение)`), float32 удаляется. Разделитель о кодеке не знает — его даёт вызывающий
/// (у миксапов — Opus 128 в CAF через `Packer`, спека миксапов §4.4).
public struct StemEncoding: Sendable {
    /// Метка в `manifest.json` («opus128»).
    public let codec: String
    /// Частота выхода кодера.
    public let sampleRate: Double
    /// Байт на секунду стема (оценка места).
    public let bytesPerSecond: Int64
    public let encode: @Sendable (_ source: URL, _ destination: URL) throws -> Void

    public init(codec: String, sampleRate: Double, bytesPerSecond: Int64,
                encode: @escaping @Sendable (_ source: URL, _ destination: URL) throws -> Void) {
        self.codec = codec
        self.sampleRate = sampleRate
        self.bytesPerSecond = bytesPerSecond
        self.encode = encode
    }
}

/// `manifest.json` папки стемов. `codec` нет — старые стемы float32 (до сжатия).
struct StemManifest: Codable, Equatable {
    var version = 1
    var model: String
    var checkpointSHA256: String
    var sampleRate: Double
    var frames: Int64
    var stems: [Stem]
    var codec: String? = nil
}
