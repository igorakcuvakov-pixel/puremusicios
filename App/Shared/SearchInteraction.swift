import SwiftUI
import Sourcing

/// Событие взаимодействия с треком из выдачи поиска (тап, скачивание, лайк):
/// используется для записи в историю выбранных треков соответствующего поиска.
enum SearchInteraction {
    case online(Candidate)
    case library(String)
}

extension EnvironmentValues {
    @Entry var onSearchInteract: ((SearchInteraction) -> Void)? = nil
}
