import SwiftUI
import Presentation

/// «Переезд»: Яндекс Музыка — вход и импорт (план 09).
struct YandexSection: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Section {
            NavigationLink {
                YandexScreen()
            } label: {
                LabeledContent("Яндекс Музыка", value: caption)
            }
        } header: {
            Text("Переезд")
        }
        .task { await app.yandex.reload() }
    }

    private var caption: String {
        let yandex = app.yandex
        if yandex.phase.isBusy { return "импорт идёт" }
        if yandex.summary.hasImported { return "треков: \(yandex.summary.tracks)" }
        return yandex.isSignedIn ? "вход выполнен" : "не подключена"
    }
}
