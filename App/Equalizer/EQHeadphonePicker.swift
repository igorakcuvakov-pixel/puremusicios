import Equalizer
import SwiftUI

/// Выбор модели наушников из каталога Rtings (AutoEQ): поиск и разделы по брендам.
/// Выбор работает так же, как у встроенных AirPods: коррекция ложится на активный профиль.
struct EQHeadphonePicker: View {
    /// Применить встроенную коррекцию по id; бросает, если не вышло.
    let apply: (String) throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var catalog: RtingsCatalog?
    @State private var loadError: String?
    @State private var query = ""
    @State private var applyError: String?

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Модель наушников")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } }
                }
        }
        .task { await load() }
    }

    @ViewBuilder
    private var content: some View {
        if let loadError {
            ContentUnavailableView("Каталог не открылся", systemImage: "exclamationmark.triangle",
                                   description: Text(loadError))
        } else if let catalog {
            list(catalog)
                .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                            prompt: "Бренд или модель")
        } else {
            ProgressView("Загружаю каталог…")
        }
    }

    private func list(_ catalog: RtingsCatalog) -> some View {
        let groups = sections(catalog)
        return List {
            if let applyError {
                Section { Text(applyError).foregroundStyle(.red) }
            }
            ForEach(groups, id: \.brand) { group in
                Section(group.brand) {
                    ForEach(group.entries) { entry in
                        Button { choose(entry.id) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.title).foregroundStyle(.primary)
                                Text("\(entry.typeLabel) · Rtings \(entry.rig)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            if groups.isEmpty {
                ContentUnavailableView.search(text: query)
            }
            Section {
            } footer: {
                Text(RtingsCatalog.attributionText + ". Моделей: \(catalog.entries.count)")
            }
        }
    }

    private func sections(_ catalog: RtingsCatalog) -> [(brand: String, entries: [RtingsEntry])] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        let hits = needle.isEmpty ? catalog.entries : catalog.entries.filter {
            $0.fullTitle.localizedCaseInsensitiveContains(needle)
        }
        // Каталог уже отсортирован по бренду и имени.
        var result: [(brand: String, entries: [RtingsEntry])] = []
        for entry in hits {
            if let last = result.last, last.brand == entry.brand {
                result[result.count - 1].entries.append(entry)
            } else {
                result.append((entry.brand, [entry]))
            }
        }
        return result
    }

    private func load() async {
        do {
            catalog = try await RtingsCatalog.load()
        } catch {
            loadError = EQErrorText.describe(error, failed: "Не удалось прочитать каталог наушников")
        }
    }

    private func choose(_ id: String) {
        do {
            try apply(id)
            dismiss()
        } catch {
            applyError = EQErrorText.describe(error, failed: "Коррекция не применилась")
        }
    }
}
