import Downloader
import Foundation
import Testing
import Library
import Sourcing
@testable import Presentation

/// Одна честная причина по-русски на всё приложение: английский localizedDescription на экран не попадает.
struct ErrorTextTests {
    struct Weird: Error {}

    @Test func networkIsJustTheReasonAndAdvice() {
        #expect(ErrorText.describe(URLError(.notConnectedToInternet), failed: "Поиск не удался") == "Нет сети")
        #expect(ErrorText.describe(URLError(.dataNotAllowed), failed: "Альбом не загрузился") == "Нет сети")
        #expect(ErrorText.describe(URLError(.timedOut), failed: "Поиск не удался")
                == "YouTube не отвечает — проверь сеть или VPN")
    }

    @Test(arguments: [
        (SourceError.searchFailed("HTTP 500") as any Error, "Поиск не удался: HTTP 500"),
        (SourceError.youtubeExtraction("x"), "Поиск не удался: YouTube изменил защиту — нужно обновить YouTubeKit"),
        (SourceError.youtubeBlocked, "Поиск не удался: YouTube временно не пускает эту сеть (проверка «не робот»). Попробуйте через сотовую сеть или VPN, либо позже"),
        (SourceError.youtubeNoAudioStream, "Поиск не удался: у этой песни нет подходящей звуковой дорожки"),
        (URLError(.badServerResponse), "Поиск не удался: сбой сети (код -1011)"),
        (LibraryError.trackNotFound("a"), "Поиск не удался: этого трека уже нет в библиотеке"),
        (LibraryError.corruptRow("codec=xx"), "Поиск не удался: в базе библиотеки повреждена запись"),
        (CocoaError(.fileWriteOutOfSpace), "Поиск не удался: не хватает места на iPhone"),
        (POSIXError(.ENOSPC), "Поиск не удался: не хватает места на iPhone"),
        (CocoaError(.fileReadNoSuchFile), "Поиск не удался: файл не найден"),
        (CocoaError(.fileReadNoPermission), "Поиск не удался: нет доступа к файлу"),
        (NSError(domain: "GRDB.DatabaseError", code: 11,
                 userInfo: [NSLocalizedDescriptionKey: "database disk image is malformed"]),
         "Поиск не удался: ошибка базы данных (код 11)"),
    ])
    func knownErrorsSpeakRussian(_ error: any Error, _ text: String) {
        #expect(ErrorText.describe(error, failed: "Поиск не удался") == text)
    }

    /// Неизвестное — домен и код, а не английский текст системы.
    @Test func unknownErrorHasNoEnglishText() {
        let english = NSError(domain: "AVFoundationErrorDomain", code: -11800,
                              userInfo: [NSLocalizedDescriptionKey: "The operation could not be completed"])
        #expect(ErrorText.describe(english, failed: "Не удалось включить")
                == "Не удалось включить: ошибка AVFoundationErrorDomain -11800")
        let weird = ErrorText.describe(Weird(), failed: "Библиотека")
        #expect(weird.hasPrefix("Библиотека: ошибка ") && !weird.contains("operation"))
    }

    /// Поток: те же слова, что у сохранения.
    @Test func streamErrorsUseTheSaveWording() {
        #expect(ErrorText.stream(URLError(.notConnectedToInternet)) == "Нет сети")
        #expect(ErrorText.stream(URLError(.timedOut)) == "YouTube не отвечает — проверь сеть или VPN")
        #expect(ErrorText.stream(SourceError.youtubeNoAudioStream) == "У этой песни нет подходящей звуковой дорожки")
        #expect(ErrorText.stream(SourceError.youtubeExtraction("x"))
                == "YouTube изменил защиту — нужно обновить YouTubeKit")
        // Бот-проверка — своя причина (не «обновить YouTubeKit»): сохранение, прослушка и задачи говорят одно.
        let blocked = "YouTube временно не пускает эту сеть (проверка «не робот»). Попробуйте через сотовую сеть или VPN, либо позже"
        #expect(ErrorText.stream(SourceError.youtubeBlocked) == blocked)
        #expect(DownloadFailure.youtubeBlocked.messageRU == blocked)
        #expect(ErrorText.reason(SourceError.youtubeBlocked) == blocked)
        #expect(!blocked.contains("YouTubeKit"))
        #expect(ErrorText.stream(CocoaError(.fileReadNoSuchFile)) == "Не удалось включить: файл не найден")
    }

    /// Прежние описатели поиска, ссылок и альбома — через него же.
    @Test func screensUseTheOneDescriber() {
        let odd = URLError(.badServerResponse)
        #expect(SearchModel.describe(odd) == "Поиск не удался: сбой сети (код -1011)")
        #expect(SearchModel.describeLink(odd) == "Ссылка не открылась: сбой сети (код -1011)")
        #expect(AlbumModel.describe(odd) == "Альбом не загрузился: сбой сети (код -1011)")
        #expect(AlbumModel.describe(URLError(.notConnectedToInternet)) == "Нет сети")
    }

    /// Раунд 5: исполнитель (страница и причины по релизам) и прослушка — через тот же описатель.
    @Test func artistAndListeningUseTheOneDescriber() {
        let odd = URLError(.badServerResponse)
        #expect(ArtistModel.describe(odd) == "Исполнитель не загрузился: сбой сети (код -1011)")
        #expect(ArtistModel.describe(URLError(.notConnectedToInternet)) == "Нет сети")
        #expect(ArtistModel.describe(odd, plain: true) == "сбой сети (код -1011)")
        #expect(ArtistModel.describe(URLError(.timedOut), plain: true) == "YouTube не отвечает — проверь сеть или VPN")
        #expect(ArtistModel.describe(SourceError.searchFailed("нет такого канала"), plain: true) == "нет такого канала")
        #expect(Listening.describe(CocoaError(.fileReadNoSuchFile)) == "Не удалось включить: файл не найден")
        #expect(Listening.describe(URLError(.notConnectedToInternet)) == "Нет сети")
    }
}
