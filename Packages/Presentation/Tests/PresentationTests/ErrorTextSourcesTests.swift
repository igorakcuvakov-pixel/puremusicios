import Foundation
import Testing
import Sourcing
@testable import Presentation

struct ErrorTextSourcesTests {
    @Test func sourceErrorsSpeakRussian() {
        #expect(ErrorText.describe(SourceAccessError.unreachable(.archive), failed: "Поиск не удался")
                == "Поиск не удался: Internet Archive не отвечает — проверь сеть")
        #expect(ErrorText.describe(SourceAccessError.allDisabled, failed: "Поиск не удался")
                == "Поиск не удался: Все источники выключены — включи хотя бы один в Настройках")
        #expect(ErrorText.stream(SourceAccessError.disabled(.youtube)) == "YouTube Music выключен — включи его в Настройках")
        #expect(ErrorText.stream(SourceAccessError.unreachable(.jamendo)) == "Jamendo не отвечает — проверь сеть")
        // Проверка ключа Jamendo в Настройках (`JamendoKeyCheck.failed`).
        #expect(ErrorText.describe(SourceAccessError.badResponse(.jamendo, "HTTP 503"), failed: "Ключ не проверен")
                == "Ключ не проверен: Jamendo ответил непонятно: HTTP 503")
    }
}
