import AVFoundation

public enum AudioDuration {
    /// Длительность по числу валидных кадров. Для CAF Opus учитывает priming и remainder из таблицы пакетов.
    public static func seconds(of url: URL) throws -> Double {
        let file = try AVAudioFile(forReading: url)
        return Double(file.length) / file.fileFormat.sampleRate
    }
}

enum FileSize {
    static func bytes(_ url: URL) throws -> Int64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        return (attributes[.size] as? NSNumber)?.int64Value ?? 0
    }
}
