import Foundation

public enum PackError: Error, Equatable, Sendable {
    case badOpusHead
    case emptyPacket
    case noOpusTrack
    case unsupportedLacing
    case malformedContainer(String)
    case unsupportedChannels(Int)
    case unsupportedCodec(String)
    case coreAudio(status: Int32, call: String)
    case verificationFailed(expected: Double, actual: Double)
    /// Диск заполнен (ENOSPC, NSFileWriteOutOfSpaceError, dskFulErr −34).
    case outOfSpace
    /// Исходный файл не читается или не открывается; строка — «<домен> <код>» исходной ошибки.
    case sourceUnreadable(String)
    /// Пользователь остановил сохранение посреди упаковки (план 05): недописанный файл удалён.
    case cancelled
}

extension PackError {
    /// Единая точка нормализации: любая ошибка внутри `Packer.pack` становится `PackError`.
    static func normalize(_ error: Error) -> PackError {
        if let e = error as? PackError {
            if case .coreAudio(let status, _) = e, status == -34 { return .outOfSpace }
            return e
        }
        let ns = error as NSError
        switch (ns.domain, ns.code) {
        case (NSCocoaErrorDomain, NSFileWriteOutOfSpaceError),
             (NSPOSIXErrorDomain, Int(ENOSPC)),
             (NSOSStatusErrorDomain, -34):
            return .outOfSpace
        default:
            return .sourceUnreadable("\(ns.domain) \(ns.code)")
        }
    }
}

/// Бросает `PackError.coreAudio`, если вызов CoreAudio вернул не 0.
func check(_ status: Int32, _ call: String) throws {
    guard status == 0 else { throw PackError.coreAudio(status: status, call: call) }
}
