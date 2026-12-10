import Equalizer
import SwiftUI
import UniformTypeIdentifiers

/// Импорт коррекции AutoEQ: вставить текст ParametricEQ или выбрать файл. Ошибка — профиль не меняется.
struct EQImportSheet: View {
    @Environment(EQController.self) private var eq
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var text = ""
    @State private var error: String?
    @State private var showsFile = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Название") {
                    TextField("Например, AirPods Pro 2", text: $name)
                }
                Section {
                    TextEditor(text: $text)
                        .font(.system(.footnote, design: .monospaced))
                        .frame(minHeight: 200)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } header: {
                    Text("Текст ParametricEQ")
                } footer: {
                    Text("На autoeq.app выбери «Parametric EQ» (Equalizer APO) и вставь текст целиком.")
                }
                Section {
                    Button("Выбрать файл…") { showsFile = true }
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Коррекция AutoEQ")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Применить") { apply(text, name: name) }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .fileImporter(isPresented: $showsFile, allowedContentTypes: [.plainText, .text, .data]) { result in
                switch result {
                case .success(let url):
                    readFile(url)
                case .failure(let failure):
                    error = EQErrorText.describe(failure, failed: "Файл не открылся")
                }
            }
        }
    }

    private func readFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let content = try AutoEQ.decodeFile(try Data(contentsOf: url))
            text = content
            if name.isEmpty { name = url.deletingPathExtension().lastPathComponent }
            apply(content, name: name)
        } catch {
            self.error = EQErrorText.describe(error, failed: "Файл не прочитался")
        }
    }

    private func apply(_ text: String, name: String) {
        do {
            try eq.importCorrection(text: text, name: name.isEmpty ? "Импорт" : name)
            dismiss()
        } catch {
            self.error = EQErrorText.describe(error, failed: "Коррекция не применилась")
        }
    }
}
