import Core
import Settings
import SwiftUI

extension SettingsKey where Value == Bool {
    /// План 26: длинные видео YouTube сами становятся подкастами. Имя совпадает с `PodcastPolicy.autoKey`.
    static var podcastsAuto: Self { .init("podcasts.auto", default: PodcastPolicy.standard.isAuto) }
}

extension SettingsKey where Value == Int {
    /// План 26: порог, мин (10/15/20/30). Имя совпадает с `PodcastPolicy.thresholdKey`.
    static var podcastsThreshold: Self { .init("podcasts.threshold", default: PodcastPolicy.defaultThreshold) }
}

extension SettingsKey where Value == String {
    /// План 26: «Качество подкастов» — «Эконом» или как музыка. Имя совпадает с `PodcastPolicy.qualityKey`.
    static var podcastsQuality: Self { .init("podcasts.quality", default: PodcastPolicy.standard.quality.rawValue) }
}

/// «Подкасты» (план 26): авто-правило для новых загрузок. Очередь загрузок читает те же ключи (`PodcastPolicy.stored`).
struct PodcastsSection: View {
    @Environment(SettingsStore.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Section {
            Toggle("Автоматически", isOn: $settings[.podcastsAuto])
            Picker("Видео длиннее", selection: $settings[.podcastsThreshold]) {
                ForEach(PodcastPolicy.thresholds, id: \.self) { minutes in
                    Text("\(minutes) мин").tag(minutes)
                }
            }
            .disabled(!settings[.podcastsAuto])
        } header: {
            Text("Подкасты")
        } footer: {
            Text("Видео с YouTube длиннее порога сохраняются в «Моё» → «Подкасты»: играют с места остановки, со своей скоростью и не попадают в радио, «Мою волну», «Плейлист дня», «Перемешать всё» и топы «Итогов». Песни YouTube Music остаются музыкой при любой длине. Порог действует на новые загрузки; любой трек можно перевести вручную из меню «⋯».")
        }
    }
}
