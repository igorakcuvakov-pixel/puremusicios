import SwiftUI

/// «Настройки»: список секций. Секция — свой файл `App/Settings/<Name>Section.swift` (View, отдающий `Section`)
/// и одна строка ниже. Настройки секции читает и пишет `@Environment(SettingsStore.self)`; свои ключи она объявляет
/// у себя (`extension SettingsKey where Value == …`).
struct SettingsView: View {
    var body: some View {
        NavigationStack {
            List {
                // Секции по порядку. Новые — выше «О приложении».
                EqualizerSection()
                PlaybackSection()
                PlayerSection()
                QualitySection()
                PodcastsSection()
                BackupsSection()
                SourcesSection()
                CoversSection()
                ExperimentsSection()
                YandexSection()
                ReleasesSection()
                AboutSection()
            }
            .navigationTitle("Настройки")
        }
    }
}
