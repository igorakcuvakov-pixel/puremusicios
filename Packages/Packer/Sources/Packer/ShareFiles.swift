import Foundation

/// Временные файлы «Поделиться» (план 28): `Caches/Share/<uuid>/<имя>` — у каждого файла своя папка, чтобы имя
/// было человеческим («Radiohead — Airbag.m4a») и не сталкивалось с соседним. Системный лист закрыт — `discard`
/// удаляет папку целиком; оставшееся после сбоя или выгрузки приложения убирает `sweep` при следующем листе.
public struct ShareFiles: Sendable {
    public let root: URL

    public init(caches: URL) {
        root = caches.appending(path: "Share", directoryHint: .isDirectory)
    }

    /// Путь под новый файл (сам файл не создаётся, его папка — да). Имя приводится к безопасному.
    public func prepare(fileName: String) throws -> URL {
        let folder = root.appending(path: UUID().uuidString.lowercased(), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ext = (fileName as NSString).pathExtension
        let base = Self.safeName((fileName as NSString).deletingPathExtension)
        return folder.appending(path: ext.isEmpty ? base : "\(base).\(ext)")
    }

    /// Удалить файл вместе с его папкой. Путь не из `Caches/Share` — не трогается.
    public func discard(_ url: URL) {
        let folder = url.deletingLastPathComponent().standardizedFileURL
        guard folder.deletingLastPathComponent().path == root.standardizedFileURL.path else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// Убрать всё, что осталось от прошлых листов.
    public func sweep() {
        try? FileManager.default.removeItem(at: root)
    }

    /// Имя файла без «/», «:», «\» и управляющих символов, без точек и пробелов по краям, не длиннее 120 символов;
    /// пустое — «Трек».
    public static func safeName(_ name: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\").union(.controlCharacters)
        let replaced = String(String.UnicodeScalarView(name.unicodeScalars.map { forbidden.contains($0) ? "-" : $0 }))
        let trimmed = replaced.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        let short = String(trimmed.prefix(120)).trimmingCharacters(in: .whitespacesAndNewlines)
        return short.isEmpty ? "Трек" : short
    }
}
