import Library
import Presentation
import Settings
import SwiftUI
import UniformTypeIdentifiers

/// «Настройки → Резервные копии → Импорт» (план 23): выбрать копию (library.json, папка или zip), посмотреть, что
/// изменится, «Объединить» или «Заменить всё» (сначала — снимок базы). Треки без файла качаются очередью «Загрузок».
struct LibraryImportScreen: View {
    @Environment(AppModel.self) private var app
    @State private var picking = false
    @State private var confirmReplace = false

    var body: some View {
        let model = app.backup
        List {
            switch model.importState {
            case .idle:
                Section {
                    Button("Выбрать копию…") { picking = true }
                } footer: {
                    Text("Папка «Plastinka-…» из экспорта, архив .zip или один library.json. Своя библиотека не пропадёт: «Объединить» только добавляет недостающее.")
                }
            case .opening:
                Section {
                    HStack {
                        ProgressView()
                        Text("Открываю копию…").foregroundStyle(.secondary)
                    }
                }
            case .preview(let preview):
                previewSections(preview, model: model)
            case .running(let progress):
                Section {
                    if progress.totalFiles > 0, progress.doneFiles < progress.totalFiles {
                        ProgressView(value: progress.fraction) {
                            Text("Копирую файлы: \(progress.doneFiles) из \(progress.totalFiles)")
                        } currentValueLabel: {
                            Text("\(Formatting.storage(bytes: progress.doneBytes)) из \(Formatting.storage(bytes: progress.totalBytes))")
                        }
                        Button("Отменить", role: .destructive) { app.cancelBackupWork() }
                    } else {
                        HStack {
                            ProgressView()
                            Text("Записываю библиотеку…").foregroundStyle(.secondary)
                        }
                    }
                }
            case .done(let outcome):
                doneSections(outcome)
            case .failed(let message):
                Section {
                    Text(message).foregroundStyle(.red)
                    Button("Выбрать копию…") { picking = true }
                }
            }
        }
        .navigationTitle("Импорт")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder, .zip, .json]) { result in
            switch result {
            case .success(let url): app.openBackup(url)
            case .failure(let error):
                app.backup.importState = .failed(BackupModel.describe(error, failed: "Копия не выбралась"))
            }
        }
        .confirmationDialog("Заменить всю библиотеку копией?", isPresented: $confirmReplace, titleVisibility: .visible) {
            Button("Заменить всё", role: .destructive) { app.runImport() }
        } message: {
            Text("Сначала будет сделана копия базы «Перед импортом» — её можно восстановить в «Резервных копиях». Затем библиотека станет как в копии: треки, которых в ней нет, уйдут, их файлы переедут в «Н.Музыка» → Recovered. Настройки и эквалайзер — из копии.")
        }
    }

    // MARK: - Предпросмотр

    @ViewBuilder
    private func previewSections(_ preview: BackupModel.Preview, model: BackupModel) -> some View {
        let summary = preview.summary
        let copy = preview.package.backup
        Section {
            LabeledContent("Сделана", value: Self.date(copy.exportedAt))
            LabeledContent("Уровень", value: LibraryExportScreen.title(copy.level))
            if let version = copy.appVersion {
                LabeledContent("Приложение", value: copy.appBuild.map { "\(version) (\($0))" } ?? version)
            }
        } header: {
            Text("Копия")
        }
        Section {
            Picker("Режим", selection: Binding(get: { model.mode }, set: { app.setImportMode($0) })) {
                Text("Объединить").tag(ImportMode.merge)
                Text("Заменить всё").tag(ImportMode.replace)
            }
            .pickerStyle(.segmented)
            .disabled(model.isBusy)
        } footer: {
            Text(model.mode == .merge
                 ? "Добавится то, чего нет: треки, лайки, строки плейлистов, история. Своё не пропадёт и не задвоится; у совпавших треков поля возьмутся из копии, если она новее."
                 : "Библиотека станет как в копии. Перед заменой — снимок базы «Перед импортом».")
        }
        Section {
            countRow("Новых треков", summary.restoredWithFiles + summary.queuedForDownload)
            countRow("— с файлом из копии", summary.restoredWithFiles)
            countRow("— перекачаются из источников", summary.queuedForDownload)
            countRow("Уже в библиотеке", summary.matched)
            countRow("Обновятся по копии", summary.metadataUpdated)
            countRow("Уйдут из библиотеки", summary.removedTracks)
            countRow("Новых плейлистов", summary.newPlaylists)
            countRow("Плейлистов дополнится", summary.mergedPlaylists)
            countRow("Лайков", summary.newLikes)
            countRow("Прослушиваний", summary.newPlays)
            countRow("Правок темпа и долей", summary.analysisEdits)
            countRow("Миксапов", summary.newMashups)
            countRow("Подписок на артистов", summary.newFollows)
            countRow("Из Яндекс Музыки", summary.newYandex)
            ForEach(summary.otherTables.sorted(by: { $0.key < $1.key }), id: \.key) { table, count in
                countRow(Self.tableTitle(table), count)
            }
            if let diff = preview.settings, diff.count > 0 {
                LabeledContent("Настройки", value: AppModel.settingsText(diff))
            }
            ForEach(preview.notes, id: \.self) { note in
                Text(note).font(.footnote).foregroundStyle(.orange)
            }
            if !summary.unknownTables.isEmpty {
                Text("Пропущено — из более новой версии приложения: \(summary.unknownTables.joined(separator: ", "))")
                    .font(.footnote).foregroundStyle(.orange)
            }
            if summary.skippedRows > 0 {
                Text("Строк, которые не лягут: \(summary.skippedRows)").font(.footnote).foregroundStyle(.orange)
            }
        } header: {
            Text("Что изменится")
        }
        unsourcedSection(summary.unsourced)
        Section {
            if model.mode == .merge {
                Button("Импортировать") { app.runImport() }
                    .disabled(model.isBusy)
            } else {
                Button("Заменить всё…", role: .destructive) { confirmReplace = true }
                    .disabled(model.isBusy)
            }
            Button("Выбрать другую копию…") { picking = true }
                .disabled(model.isBusy)
        }
    }

    // MARK: - Итог

    @ViewBuilder
    private func doneSections(_ outcome: BackupModel.Outcome) -> some View {
        let summary = outcome.report.summary
        Section {
            countRow("Восстановлено с файлами", summary.restoredWithFiles)
            countRow("Поставлено в загрузки", summary.queuedForDownload)
            countRow("Уже были", summary.matched)
            countRow("Обновлено по копии", summary.metadataUpdated)
            countRow("Ушло из библиотеки", summary.removedTracks)
            countRow("Новых плейлистов", summary.newPlaylists)
            countRow("Прослушиваний", summary.newPlays)
            if outcome.report.bytesCopied > 0 {
                LabeledContent("Скопировано", value: Formatting.storage(bytes: outcome.report.bytesCopied))
            }
            if outcome.report.setAside > 0 {
                Text("Файлов, которых нет в копии, перенесено в «Н.Музыка» → Recovered: \(outcome.report.setAside)")
                    .font(.footnote)
            }
            if outcome.report.snapshot != nil {
                Text("Прежняя база сохранена копией «Перед импортом».").font(.footnote).foregroundStyle(.secondary)
            }
            if outcome.report.playlistCoverFailures > 0 {
                Text("Своих обложек плейлистов не скопировалось: \(outcome.report.playlistCoverFailures)")
                    .font(.footnote).foregroundStyle(.orange)
            }
            ForEach(outcome.notes, id: \.self) { note in
                Text(note).font(.footnote)
            }
            Button("Готово") { app.closeImport() }
        } header: {
            Text("Импорт завершён")
        }
        DownloadJobsSection()
        unsourcedSection(summary.unsourced)
    }

    @ViewBuilder
    private func unsourcedSection(_ titles: [String]) -> some View {
        if !titles.isEmpty {
            Section {
                ForEach(Array(titles.enumerated()), id: \.offset) { _, title in
                    Text(title)
                }
            } header: {
                Text("Нет источника — нужен полный бэкап")
            } footer: {
                Text("Свои файлы и рендеры миксапов нельзя перекачать: их музыка есть только в копии уровня «Полный, с музыкой».")
            }
        }
    }

    @ViewBuilder
    private func countRow(_ title: String, _ count: Int) -> some View {
        if count > 0 { LabeledContent(title, value: "\(count)") }
    }

    private static func date(_ stamp: String) -> String {
        let date = (try? Date(stamp, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
            ?? (try? Date(stamp, strategy: .iso8601))
        return date?.formatted(.dateTime.day().month(.wide).year().hour().minute()) ?? stamp
    }

    private static func tableTitle(_ table: String) -> String {
        switch table {
        case "stat_event": "Событий «Итогов»"
        case "daily_mix": "Строк «Плейлиста дня»"
        case "recognized_song": "Распознанных песен"
        default: "Прочее (\(table))"
        }
    }
}
