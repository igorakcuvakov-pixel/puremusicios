import Equalizer
import SwiftUI

/// «Новый профиль» (план 10, часть 3): название, с чего начать, как выбирать.
struct EQNewProfileSheet: View {
    @Environment(EQController.self) private var eq
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var start: ProfileStart = .copyOfCurrent
    @State private var choice: ProfileBinding = .thisOutput

    var body: some View {
        NavigationStack {
            Form {
                Section("Название") {
                    TextField(eq.newProfileName, text: $name)
                        .submitLabel(.done)
                }
                Section {
                    Picker("Начать с", selection: $start) {
                        Text("Копия текущего").tag(ProfileStart.copyOfCurrent)
                        Text("Ровный").tag(ProfileStart.flat)
                    }
                    Picker("Выбирать", selection: $choice) {
                        Text("Для этого выхода").tag(ProfileBinding.thisOutput)
                        Text("Вручную").tag(ProfileBinding.manual)
                    }
                } footer: {
                    Text(footer)
                }
            }
            .navigationTitle("Новый профиль")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Создать") {
                        eq.createProfile(name: name, start: start, binding: choice)
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var footer: String {
        let copy = start == .copyOfCurrent
            ? "Вкус, ручные полосы, коррекция и тонкомпенсация — как у «\(eq.activeProfile.name)». "
            : "Всё по нулям. "
        let pick = choice == .thisOutput
            ? "«\(eq.output.portName)» будет включать этот профиль сам."
            : "Профиль включится сейчас, до отключения «\(eq.output.portName)»; потом — выбором в списке профилей."
        return copy + pick
    }
}

/// «⋯ → Эквалайзер: <профиль>» на «Сейчас играет»: быстрый выбор профиля для этого выхода и «Настроить…».
struct EQProfileMenu: View {
    @Environment(EQController.self) private var eq

    var body: some View {
        Menu {
            Picker("Профиль", selection: Binding(
                get: { eq.activeProfileID },
                set: { eq.selectProfile($0, onlyUntilDisconnect: eq.isPinned) }
            )) {
                ForEach(eq.document.profiles) { profile in
                    Text(profile.name).tag(profile.id)
                }
            }
            Button {
                eq.showsScreen = true
            } label: {
                Label("Настроить…", systemImage: "slider.horizontal.3")
            }
        } label: {
            Label("Эквалайзер: \(eq.activeProfile.name)", systemImage: "slider.vertical.3")
        }
    }
}
