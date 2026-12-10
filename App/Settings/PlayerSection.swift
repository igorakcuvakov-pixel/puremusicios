import Settings
import SwiftUI

extension SettingsKey where Value == PlayerScreenLayout {
    /// Раскладка «Сейчас играет» (план 11): ряды, плитки, мелочи. По умолчанию — экран редизайна A.
    static var playerLayout: Self { .init("player.layout", default: .standard) }
}

/// «Плеер» в «Настройках» (план 11): экран «Сейчас играет» — какие элементы и в каком порядке; «живая обложка».
struct PlayerSection: View {
    @Environment(SettingsStore.self) private var settings

    var body: some View {
        let layout = settings[.playerLayout]
        let live = settings[.liveCover]
        Section {
            NavigationLink {
                PlayerLayoutScreen()
            } label: {
                LabeledContent("Экран «Сейчас играет»", value: layout == .standard ? "Обычная" : "Своя")
            }
            NavigationLink {
                LiveCoverScreen()
            } label: {
                LabeledContent("Живая обложка", value: live.isOn ? live.style.title : "Выключена")
            }
        } header: {
            Text("Плеер")
        } footer: {
            Text("Включай, выключай и переставляй ряды и плитки экрана «Сейчас играет»; обложка может двигаться под музыку.")
        }
    }
}
