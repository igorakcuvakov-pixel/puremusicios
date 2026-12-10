import Testing
import Library
@testable import Presentation

struct ErrorTextListsTests {
    @Test func playlistErrorsHaveRussianReasons() {
        #expect(ErrorText.describe(LibraryError.playlistNotFound("p1"), failed: "Не удалось добавить в плейлист")
                == "Не удалось добавить в плейлист: этого плейлиста уже нет")
        #expect(ErrorText.describe(LibraryError.emptyPlaylistName, failed: "Не удалось создать плейлист")
                == "Не удалось создать плейлист: у плейлиста нет названия")
    }
}
