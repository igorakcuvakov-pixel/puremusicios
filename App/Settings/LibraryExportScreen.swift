import Library
import Presentation
import SwiftUI

/// «Настройки → Резервные копии → Экспорт библиотеки» (план 23): уровень с размером до начала, ход и «Отменить»,
/// затем «Сохранить в Файлы» (папка `Plastinka-ГГГГ-ММ-ДД`) или «Поделиться архивом» (zip).
struct LibraryExportScreen: View {
    @Environment(AppModel.self) private var app
    @State private var level: BackupLevel = .data
    @State private var moving = false

    var body: some View {
        let model = app.backup
        List {
            Section {
                ForEach(BackupLevel.allCases, id: \.self) { option in
                    Button {
                        level = option
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(Self.title(option)).foregroundStyle(.primary)
                                Text(caption(option, estimate: model.estimate)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            if level == option {
                                Image(systemName: "checkmark").foregroundStyle(.tint)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(level == option ? .isSelected : [])
                }
                if let error = model.estimateError {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
                if let warning = spaceWarning(model) {
                    Text(warning).font(.footnote).foregroundStyle(.orange)
                }
            } header: {
                Text("Что сохранить")
            } footer: {
                Text("Копия — папка с library.json: треки и откуда они, лайки, плейлисты, история прослушиваний, правки темпа и долей, миксапы, Яндекс, подписки, «Итоги», «Распознанное», настройки и эквалайзер. Без музыки треки при импорте перекачаются из источников; свои файлы и рендеры миксапов есть только в полной копии.")
            }
            Section {
                switch model.export {
                case .idle:
                    Button("Сделать копию") { app.exportLibrary(level: level) }
                        .disabled(model.isBusy)
                case .running(let progress):
                    ProgressView(value: progress.fraction) {
                        Text(progress.totalFiles > 0
                             ? "Копирую файлы: \(progress.doneFiles) из \(progress.totalFiles)"
                             : "Собираю library.json…")
                    } currentValueLabel: {
                        if progress.totalBytes > 0 {
                            Text("\(Formatting.storage(bytes: progress.doneBytes)) из \(Formatting.storage(bytes: progress.totalBytes))")
                        }
                    }
                    Button("Отменить", role: .destructive) { app.cancelBackupWork() }
                case .done(let folder, let bytes):
                    LabeledContent("Готово", value: "\(folder.lastPathComponent) · \(Formatting.storage(bytes: bytes))")
                    Button("Сохранить в Файлы") { moving = true }
                        .disabled(model.isBusy)
                    zipRow(model)
                    Button("Убрать подготовленную копию", role: .destructive) { app.discardExport() }
                        .disabled(model.isBusy)
                case .failed(let message):
                    Text(message).foregroundStyle(.red)
                    Button("Сделать копию") { app.exportLibrary(level: level) }
                        .disabled(model.isBusy)
                }
                if let message = model.exportMessage {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                }
            } footer: {
                Text("Подготовленная копия лежит во временной папке приложения, пока её не сохранишь в «Файлы» или не отправишь. Новая копия заменяет прежнюю.")
            }
        }
        .navigationTitle("Экспорт библиотеки")
        .navigationBarTitleDisplayMode(.inline)
        .task { await app.estimateBackup() }
        .fileMover(isPresented: $moving, file: doneFolder(model)) { result in
            app.exportMoved(result)
        }
    }

    @ViewBuilder
    private func zipRow(_ model: BackupModel) -> some View {
        switch model.zip {
        case .none:
            Button("Поделиться архивом…") { app.zipExport() }
                .disabled(model.isBusy)
        case .making:
            HStack {
                ProgressView()
                Text("Упаковываю в zip…").foregroundStyle(.secondary)
            }
        case .ready(let url, let bytes):
            ShareLink(item: url) {
                Label("Поделиться архивом · \(Formatting.storage(bytes: bytes))", systemImage: "square.and.arrow.up")
            }
        case .failed(let message):
            Text(message).foregroundStyle(.red)
            Button("Собрать архив ещё раз") { app.zipExport() }
        }
    }

    private func doneFolder(_ model: BackupModel) -> URL? {
        if case .done(let folder, _) = model.export { return folder }
        return nil
    }

    static func title(_ level: BackupLevel) -> String {
        switch level {
        case .data: "Только данные"
        case .covers: "С обложками"
        case .full: "Полный, с музыкой"
        }
    }

    private func caption(_ level: BackupLevel, estimate: BackupEstimate?) -> String {
        let what = switch level {
        case .data: "library.json — музыка перекачается из источников"
        case .covers: "+ обложки альбомов, треков и плейлистов"
        case .full: "+ все файлы музыки, как есть"
        }
        guard let estimate else { return what + " · считаю размер…" }
        return "\(what) · ≈ \(Formatting.storage(bytes: estimate.total(level)))"
    }

    /// «Полный» больше свободного места — честно до начала.
    private func spaceWarning(_ model: BackupModel) -> String? {
        guard let estimate = model.estimate, let free = model.freeBytes else { return nil }
        let need = estimate.total(level)
        guard need > free else { return nil }
        return "Свободно \(Formatting.storage(bytes: free)), а копии нужно ≈ \(Formatting.storage(bytes: need)) — не поместится"
    }
}
