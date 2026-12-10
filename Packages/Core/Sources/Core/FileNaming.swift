import Foundation

/// Единственное место с правилами имён (§4.1 спеки): версия — "Music/<file_version.id>.<ext>",
/// временный файл — "<base>.tmp.<ext>", исходник для перекодирования — "<base>.src.tmp.caf".
public enum FileNaming {
    public static let temporaryMarker = ".tmp."

    /// "Music/f001" + "caf" → "Music/f001.tmp.caf".
    public static func temporaryURL(base: URL, ext: String) -> URL {
        base.deletingLastPathComponent().appendingPathComponent(base.lastPathComponent + temporaryMarker + ext)
    }

    /// "Music/f001" → "Music/f001.src.tmp.caf".
    public static func sourceScratchURL(base: URL) -> URL {
        base.deletingLastPathComponent().appendingPathComponent(base.lastPathComponent + ".src" + temporaryMarker + "caf")
    }

    /// "Music/f001.tmp.caf" → "Music/f001.caf". nil, если имя не получено из temporaryURL (в том числе .src.tmp.).
    public static func finalURL(fromTemporary url: URL) -> URL? {
        let parts = url.lastPathComponent.components(separatedBy: temporaryMarker)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty, !parts[0].hasSuffix(".src") else { return nil }
        return url.deletingLastPathComponent().appendingPathComponent(parts[0] + "." + parts[1])
    }

    /// Маска "*.tmp.*": такие файлы удаляет StartupSweep.
    public static func isTemporary(_ fileName: String) -> Bool {
        fileName.contains(temporaryMarker)
    }
}
