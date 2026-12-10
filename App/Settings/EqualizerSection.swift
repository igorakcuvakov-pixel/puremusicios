import Equalizer
import SwiftUI

/// «Эквалайзер» в «Настройках»: переключатель, выход, активный профиль и переход на экран эквалайзера.
/// Своих ключей `SettingsStore` нет: всё — в `equalizer.json` (решение 11 плана 10).
struct EqualizerSection: View {
    @Environment(EQController.self) private var eq

    var body: some View {
        Section("Эквалайзер") {
            Toggle("Эквалайзер", isOn: Binding(get: { eq.isEnabled }, set: { eq.setEnabled($0) }))
            NavigationLink {
                EQScreen()
            } label: {
                LabeledContent("Профиль", value: eq.activeProfile.name)
            }
            LabeledContent("Выход", value: eq.outputTitle)
        }
    }
}
