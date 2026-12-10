import Separation
import Settings
import SwiftUI

/// «Эксперименты» (спека миксапов §9.2): переключатель «Экспериментальные функции» — строка «Миксапы» в «Моё».
/// Модель разделения на стемы — в приложении: ни загрузки, ни импорта; нет её в сборке — честная ошибка.
struct ExperimentsSection: View {
    @Environment(SettingsStore.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Section {
            Toggle("Экспериментальные функции", isOn: $settings[.experimentsEnabled])
            if settings[.experimentsEnabled] {
                let store = ModelStore()
                if store.isInstalled {
                    LabeledContent("Модель разделения",
                                   value: "в приложении, \(store.sizeBytes.formatted(.byteCount(style: .file)))")
                } else {
                    Text(SeparationError.modelMissing.localizedDescription)
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            }
        } header: {
            Text("Эксперименты")
        } footer: {
            Text("Миксапы: склейка новых треков из библиотеки. Может работать медленно и с ошибками.")
        }
    }
}
