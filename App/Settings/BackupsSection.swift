import Library
import Presentation
import SwiftUI

/// «Резервные копии» (план 07, спека G12): снимки базы — раз в неделю (последние 4), перед перепаковкой и
/// восстановлением (последние 3), вручную (последние 4), перед обновлением базы. «Восстановить» срабатывает при
/// следующем запуске: открытую базу не подменить.
struct BackupsSection: View {
    @Environment(AppModel.self) private var app
    @State private var restoring: SnapshotInfo?
    @State private var facts: (inCopy: Int?, now: Int?, missing: Int?)?

    var body: some View {
        let storage = app.storage
        Section {
            // План 23: вся библиотека одним документом — бэкап и переезд в новую установку.
            NavigationLink("Экспорт библиотеки") { LibraryExportScreen() }
            NavigationLink("Импорт") { LibraryImportScreen() }
            if let text = storage.launchRestoreText {
                Text(text).font(.footnote).foregroundStyle(restoreColor(storage))
            }
            if storage.pendingRestore {
                Text("Восстановление ждёт перезапуска: закройте приложение (смахните вверх) и откройте снова")
                    .font(.footnote)
                Button("Отменить восстановление", role: .destructive) { storage.cancelRestore() }
            }
            Button(storage.isSnapshotting ? "Делаю копию…" : "Сделать копию сейчас") {
                Task { await storage.snapshotNow() }
            }
            .disabled(storage.isSnapshotting)
            if let message = storage.backupMessage {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
            if let snapshots = storage.snapshots {
                if snapshots.isEmpty {
                    Text("Копий пока нет").foregroundStyle(.secondary)
                }
                ForEach(snapshots) { info in
                    row(info, storage: storage)
                }
            } else {
                ProgressView()
            }
        } header: {
            Text("Резервные копии")
        } footer: {
            Text("«Экспорт библиотеки» — перенос на другой телефон или в новую установку: library.json, по желанию с обложками и музыкой. Ниже — копии базы этого телефона: лежат в папке «Н.Музыка» → Backup и видны в «Файлах»; музыка в них не входит — только библиотека, плейлисты и история.")
        }
        .task { await storage.refreshSnapshots() }
        .confirmationDialog("Восстановить базу из копии?", isPresented: Binding(
            get: { restoring != nil }, set: { if !$0 { restoring = nil; facts = nil } }),
                            titleVisibility: .visible, presenting: restoring) { info in
            Button("Восстановить при следующем запуске", role: .destructive) { storage.stageRestore(info) }
        } message: { info in
            Text(restoreMessage(info))
        }
    }

    @ViewBuilder
    private func row(_ info: SnapshotInfo, storage: StorageModel) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(kindTitle(info.kind))
                Text(details(info)).font(.caption).foregroundStyle(info.trackCount == nil ? .red : .secondary)
            }
            Spacer()
            if info.trackCount != nil, !storage.pendingRestore {
                Button("Восстановить") {
                    Task {
                        facts = await storage.restoreFacts(info)
                        restoring = info
                    }
                }
                .buttonStyle(.borderless)
            }
        }
    }

    private func kindTitle(_ kind: SnapshotInfo.Kind) -> String {
        switch kind {
        case .weekly: "Раз в неделю"
        case .manual: "Вручную"
        case .beforeRepack: "Перед перепаковкой"
        case .beforeRestore: "Перед восстановлением"
        case .beforeImport: "Перед импортом"
        case .preMigration: "Перед обновлением базы"
        case .other: "Другая копия"
        }
    }

    private func details(_ info: SnapshotInfo) -> String {
        let date = info.date.formatted(.dateTime.day().month(.wide).year().hour().minute())
        guard let count = info.trackCount else { return "\(date) · Повреждён" }
        return "\(date) · \(count) \(tracksWord(count)) · \(Formatting.storage(bytes: info.sizeBytes))"
    }

    private func restoreMessage(_ info: SnapshotInfo) -> String {
        var parts: [String] = []
        let inCopy = facts?.inCopy ?? info.trackCount
        if let inCopy {
            parts.append("В копии \(inCopy) \(tracksWord(inCopy))" + (facts?.now.map { " (сейчас \($0))" } ?? "") + ".")
        }
        if let missing = facts?.missing, missing > 0 {
            parts.append("У \(missing) \(tracksWord(missing, genitive: true)) файлов не окажется (перепакованы или удалены после копии).")
        }
        parts.append("Треки, добавленные позже, пропадут из библиотеки, их файлы переедут в «Н.Музыка» → Recovered (видна в «Файлах»).")
        parts.append("Восстановление применится при следующем запуске; текущая база сохранится как копия.")
        return parts.joined(separator: " ")
    }

    private func restoreColor(_ storage: StorageModel) -> Color {
        if case .failed = storage.launchRestore { return .red }
        return .secondary
    }

    /// «1 трек», «3 трека», «12 треков»; родительный: «у 1 трека», «у 5 треков».
    private func tracksWord(_ n: Int, genitive: Bool = false) -> String {
        let (mod10, mod100) = (n % 10, n % 100)
        if genitive { return mod10 == 1 && mod100 != 11 ? "трека" : "треков" }
        if mod10 == 1 && mod100 != 11 { return "трек" }
        if (2...4).contains(mod10) && !(12...14).contains(mod100) { return "трека" }
        return "треков"
    }
}
