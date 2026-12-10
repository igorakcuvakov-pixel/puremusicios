import Foundation
import Downloader
import Library
import Sourcing

/// Одна честная причина по-русски для любой ошибки, которая доходит до экрана (поиск, ссылки, альбом, поток,
/// библиотека, удаление). Английский `localizedDescription` системы на экран не попадает: неизвестное — «ошибка
/// <домен> <код>», по нему хотя бы можно найти причину.
public enum ErrorText {
    /// Сетевой сбой — только причина и совет («Нет сети»); остальное — «<что не вышло>: <причина>».
    public static func describe(_ error: Error, failed action: String) -> String {
        if let network = networkReason(error) { return network }
        return "\(action): \(reason(error))"
    }

    /// Поток для прослушки: те же слова, что у сохранения (сеть/VPN, защита YouTube, нет дорожки).
    public static func stream(_ error: Error) -> String {
        if let access = error as? SourceAccessError { return access.messageRU }
        if let code = (error as? URLError)?.code, code == .notConnectedToInternet || code == .dataNotAllowed {
            return "Нет сети"
        }
        if error is URLError || error is SourceError { return DownloadFailure(error).messageRU }
        return describe(error, failed: "Не удалось включить")
    }

    /// Текст песни (план 13): сеть — своими словами (не «YouTube не отвечает»), LRCLIB — его причиной.
    public static func lyrics(_ error: Error) -> String {
        if let lyrics = error as? LyricsError { return lyrics.messageRU }
        if let code = (error as? URLError)?.code, code == .notConnectedToInternet || code == .dataNotAllowed {
            return "Нет сети — текст не загрузился"
        }
        return describe(error, failed: "Текст не загрузился")
    }

    /// Причина сетевого сбоя или nil, если сбой не сетевой.
    public static func networkReason(_ error: Error) -> String? {
        guard let urlError = error as? URLError else { return nil }
        switch urlError.code {
        case .notConnectedToInternet, .dataNotAllowed:
            return "Нет сети"
        case .timedOut, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return "YouTube не отвечает — проверь сеть или VPN"
        default:
            return nil
        }
    }

    /// Причина со строчной буквы — для «<что не вышло>: <причина>».
    public static func reason(_ error: Error) -> String {
        switch error {
        case let source as SourceError:
            switch source {
            case .searchFailed(let reason): return reason
            case .youtubeExtraction: return "YouTube изменил защиту — нужно обновить YouTubeKit"
            case .youtubeBlocked: return DownloadFailure.blockedMessageRU
            case .youtubeNoAudioStream: return "у этой песни нет подходящей звуковой дорожки"
            }
        case let library as LibraryError:
            switch library {
            case .trackNotFound: return "этого трека уже нет в библиотеке"
            case .corruptRow: return "в базе библиотеки повреждена запись"
            case .fileExists: return "файл с таким именем уже есть"
            case .notTemporary, .outsideDocuments: return "сбой хранения файлов"
            case .playlistNotFound: return "этого плейлиста уже нет"
            case .albumNotFound: return "этого альбома уже нет в библиотеке"
            case .emptyPlaylistName: return "у плейлиста нет названия"
            case .versionChanged: return "файл трека сменился, пока шла перепаковка"
            case .sourceTaken: return "эта версия уже есть в библиотеке отдельным треком"
            case .emptyTitle: return "у трека нет названия"
            }
        case let access as SourceAccessError:
            return access.messageRU
        case let url as URLError:
            return "сбой сети (код \(url.code.rawValue))"
        case is CancellationError:
            return "отменено"
        default:
            let ns = error as NSError
            if (ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError)
                || (ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOSPC)) {
                return "не хватает места на iPhone"
            }
            if (ns.domain == NSCocoaErrorDomain && [NSFileReadNoSuchFileError, NSFileNoSuchFileError].contains(ns.code))
                || (ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOENT)) {
                return "файл не найден"
            }
            if (ns.domain == NSCocoaErrorDomain && [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(ns.code))
                || (ns.domain == NSPOSIXErrorDomain && ns.code == Int(EACCES)) {
                return "нет доступа к файлу"
            }
            if ns.domain.hasSuffix("DatabaseError") { return "ошибка базы данных (код \(ns.code))" }
            return "ошибка \(ns.domain) \(ns.code)"
        }
    }
}
