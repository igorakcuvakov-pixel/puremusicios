import Analysis
import AnalysisStore
import Core
import Foundation
import Library
import Mashup
import Observation
import Player
import Separation
import Settings
import UIKit

extension SettingsKey where Value == Bool {
    /// «Экспериментальные функции» (спека миксапов §9.2): строка «Миксапы» в «Моё». По умолчанию выключено.
    static var experimentsEnabled: Self { .init("experiments.enabled", default: false) }
}

extension SettingsKey where Value == String {
    /// Плейлист «Мои миксапы» (решение 6): id первого созданного; удалили — следующий рендер заведёт новый.
    static var mashupsPlaylistID: Self { .init("mashups.playlistID", default: "") }
}

/// Миксапы на уровне приложения: список проектов, превью (свой движок, библиотека на паузе), рендер в библиотеку,
/// анализ источников по требованию, разделение на стемы (модель в бандле, только на переднем плане).
@MainActor @Observable
final class MashupsModel {
    private(set) var projects: [MashupProjectSummary] = []
    private(set) var listError: String?
    private(set) var saveError: String?
    /// Разделения по id версии файла: доля готовности; ошибка — честный текст разделителя.
    private(set) var separations: [String: SeparationJob] = [:]
    private(set) var stemsBytes: Int64 = 0
    private(set) var render: RenderState = .idle
    /// «Сделать версию…» (план 24): рендер версии трека.
    private(set) var versionRender: RenderState = .idle

    struct SeparationJob: Equatable {
        var title: String
        var fraction: Double
        var error: String?
    }

    enum RenderState: Equatable {
        case idle
        case running(Double)
        case done(trackID: String)
        case failed(String)
    }

    let store: LibraryStore
    let workspace: MashupWorkspace
    let preview: MashupPreview
    let exporter: MashupExporter
    let separator: StemSeparator
    /// Стили проектов (план 24) — файлы рядом с базой.
    let styleStore: MashupStyleStore
    @ObservationIgnored private let analysis: AnalysisService
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private var observeTask: Task<Void, Never>?
    @ObservationIgnored private var separationTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var renderTask: Task<Void, Never>?
    @ObservationIgnored private var versionTask: Task<Void, Never>?
    @ObservationIgnored private var resignObserver: NSObjectProtocol?
    @ObservationIgnored private var compactedLegacyStems = false

    init(store: LibraryStore, player: PlayerEngine, analysis: AnalysisService, settings: SettingsStore) {
        self.store = store
        self.analysis = analysis
        self.settings = settings
        styleStore = MashupStyleStore(paths: store.paths)
        // Стемы сжимаются в Opus 128 сразу после разделения (спека §4.4), float32 удаляется.
        let separator = StemSeparator(encoding: MashupStems.opus)
        self.separator = separator
        let workspace = MashupWorkspace(store: store, stemCache: { separator.cachedStems(fileVersionID: $0) },
                                        stemUsed: { separator.markUsed(fileVersionID: $0) })
        self.workspace = workspace
        exporter = MashupExporter(workspace: workspace)
        preview = MashupPreview(workspace: workspace)
        preview.willStart = { [weak player] in player?.pause() }
        // GPU в фоне на iOS запрещён: разделение на переднем плане, уход в фон его останавливает.
        resignObserver = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopSeparationsForBackground() }
        }
    }

    // MARK: - Проекты

    /// Подписка на список; повторный вызов — не дублирует.
    func observe() {
        guard observeTask == nil else { return }
        let store = store
        observeTask = Task { [weak self] in
            do {
                for try await list in store.observeMashupProjects() {
                    self?.projects = list
                    self?.listError = nil
                }
            } catch {
                self?.listError = "Не получилось прочитать миксапы: \(error.localizedDescription)"
            }
            self?.observeTask = nil
        }
        refreshStemsSize()
        compactLegacyStemsOnce()
    }

    func createProject() -> MashupProject? {
        let taken = Set(projects.map(\.title))
        var n = projects.count + 1
        while taken.contains("Миксап \(n)") { n += 1 }
        let project = MashupProject(title: "Миксап \(n)", bpm: 120)
        do {
            try store.saveMashupProject(project)
            return project
        } catch {
            listError = "Не получилось создать миксап: \(error.localizedDescription)"
            return nil
        }
    }

    func project(id: String) -> MashupProject? {
        do {
            return try store.mashupProject(id: id)
        } catch {
            listError = "Не получилось открыть миксап: \(error.localizedDescription)"
            return nil
        }
    }

    func delete(_ id: String) {
        do {
            try store.deleteMashupProject(id: id)
            styleStore.delete(projectID: id)
        } catch {
            listError = "Не получилось удалить миксап: \(error.localizedDescription)"
        }
    }

    func save(_ project: MashupProject) {
        do {
            try store.saveMashupProject(project)
            saveError = nil
        } catch {
            saveError = "Правка не сохранилась: \(error.localizedDescription)"
        }
    }

    /// Стили проекта (план 24); файла нет — без стилей.
    func styles(projectID: String) -> MashupStyles {
        styleStore.styles(projectID: projectID)
    }

    func saveStyles(_ styles: MashupStyles, projectID: String) {
        do {
            try styleStore.save(styles, projectID: projectID)
            saveError = nil
        } catch {
            saveError = "Стиль не сохранился: \(error.localizedDescription)"
        }
    }

    // MARK: - Анализ

    /// Анализ текущей версии трека (готовый — из базы, нет — считается сейчас).
    func analysis(for track: LibraryTrack) async throws -> (MashupSourceTrack, TrackAnalysis) {
        guard let version = try store.currentFileVersion(trackID: track.id) else {
            throw MashupError.sourceMissing(title: track.title)
        }
        let result = try await analysis.analysis(fileVersionID: version.id, trackID: track.id)
        return (MashupSourceTrack(trackID: track.id, fileVersionID: version.id, title: track.title,
                                  artist: track.artistName), result)
    }

    /// Правка анализа пользователем (×2, ÷2, сдвиг сильной доли) → обновлённый анализ.
    func setAnalysisFix(fileVersionID: String, tempoFix: TrackAnalysis.TempoFix?, downbeatShift: Int) -> TrackAnalysis? {
        do {
            try store.setAnalysisUserFix(fileVersionID: fileVersionID, tempoFix: tempoFix?.rawValue,
                                         downbeatShift: downbeatShift)
            return try store.trackAnalysis(fileVersionID: fileVersionID)
        } catch {
            saveError = "Правка анализа не сохранилась: \(error.localizedDescription)"
            return nil
        }
    }

    /// Анализ версии из базы (без пересчёта).
    func storedAnalysis(fileVersionID: String) -> TrackAnalysis? {
        try? store.trackAnalysis(fileVersionID: fileVersionID)
    }

    // MARK: - Подсказки

    /// «Что дальше» для конца цепочки: отбор по сводкам, полная оценка лучших.
    func suggestions(after clip: MashupClip?, analysis: TrackAnalysis?, projectBPM: Double) async -> [MashupSuggestion] {
        let store = store
        let context = MashupMatcher.Context.after(clip, analysis: analysis, projectBPM: projectBPM)
        return await Task.detached(priority: .userInitiated) {
            guard let summaries = try? store.analysisSummaries() else { return [] }
            let short = MashupMatcher.shortlist(summaries, context: context, limit: 24)
            var result: [MashupSuggestion] = []
            for summary in short {
                guard let full = try? store.trackAnalysis(fileVersionID: summary.fileVersionID),
                      let s = MashupMatcher.suggestion(for: summary, analysis: full, context: context) else { continue }
                result.append(s)
            }
            return result.sorted { $0.score > $1.score }
        }.value
    }

    // MARK: - Стемы

    func hasStems(_ fileVersionID: String) -> Bool { separator.cachedStems(fileVersionID: fileVersionID) != nil }

    var modelError: String? {
        separator.modelStore.isInstalled ? nil : SeparationError.modelMissing.localizedDescription
    }

    /// Разделить трек (идёт по одному; уже идёт — ничего).
    func separate(fileVersionID: String, title: String, onDone: @escaping @MainActor () -> Void = {}) {
        guard separationTasks[fileVersionID] == nil else { return }
        let url: URL
        do {
            guard let path = try store.fileVersionPath(id: fileVersionID) else {
                separations[fileVersionID] = SeparationJob(title: title, fraction: 0,
                                                           error: MashupError.sourceMissing(title: title).localizedDescription)
                return
            }
            url = store.paths.url(forRelativePath: path)
        } catch {
            separations[fileVersionID] = SeparationJob(title: title, fraction: 0, error: error.localizedDescription)
            return
        }
        separations[fileVersionID] = SeparationJob(title: title, fraction: 0, error: nil)
        let separator = separator
        let report: @Sendable (SeparationProgress) -> Void = { [weak self] progress in
            let target = self
            Task { @MainActor in target?.separationProgress(fileVersionID, progress.fractionCompleted) }
        }
        separationTasks[fileVersionID] = Task { [weak self] in
            do {
                _ = try await separator.separate(fileURL: url, fileVersionID: fileVersionID, progress: report)
                self?.separations[fileVersionID] = nil
                onDone()
                self?.trimStems(alsoKeep: [fileVersionID])
            } catch is CancellationError {
                self?.separations[fileVersionID] = nil
            } catch {
                self?.separations[fileVersionID]?.error = error.localizedDescription
            }
            self?.separationTasks[fileVersionID] = nil
            self?.refreshStemsSize()
        }
    }

    /// Стемовый пресет стиля («Минус», «Акапелла»): неразделённые треки клипов — по очереди, по одному; когда
    /// готовы все — `onDone`. Отмена или ошибка останавливают очередь (честный текст — в `separations`).
    func separateAll(_ clips: [MashupClip], onDone: @escaping @MainActor () -> Void) {
        let missing = clips.filter { !hasStems($0.sourceFileVersionID) }
        guard let first = missing.first else { return onDone() }
        separate(fileVersionID: first.sourceFileVersionID, title: first.sourceTitle) { [weak self] in
            self?.separateAll(Array(missing.dropFirst()), onDone: onDone)
        }
    }

    private func separationProgress(_ fileVersionID: String, _ fraction: Double) {
        guard var job = separations[fileVersionID], job.error == nil else { return }
        job.fraction = fraction
        separations[fileVersionID] = job
    }

    func cancelSeparation(_ fileVersionID: String) {
        separationTasks[fileVersionID]?.cancel()
        separationTasks[fileVersionID] = nil
        separations[fileVersionID] = nil
    }

    func dismissSeparationError(_ fileVersionID: String) {
        if separations[fileVersionID]?.error != nil { separations[fileVersionID] = nil }
    }

    private func stopSeparationsForBackground() {
        for (id, task) in separationTasks {
            task.cancel()
            separations[id]?.error = "Разделение остановлено: приложение ушло в фон. Запустите снова."
        }
        separationTasks = [:]
    }

    func refreshStemsSize() {
        let separator = separator
        Task.detached(priority: .utility) {
            let size = separator.cacheSizeBytes()
            await MainActor.run { [weak self] in self?.stemsBytes = size }
        }
    }

    /// LRU кэша стемов (2 ГБ): давно не использованные уходят первыми; стемы клипов проектов, идущие
    /// разделения и `alsoKeep` (только что разделённый трек, клип которого ещё переключается) остаются.
    func trimStems(alsoKeep: Set<String> = []) {
        let separator = separator
        let store = store
        let keep = alsoKeep.union(separationTasks.keys)
        Task.detached(priority: .utility) {
            do {
                try MashupStems.trim(separator, store: store, alsoKeep: keep)
            } catch {
                // Проекты не прочитались — закреплённых не знаем, поэтому ничего не удаляем.
                DebugLog.append("mashup stems trim error=\(String(reflecting: error))", paths: store.paths)
            }
            await MainActor.run { [weak self] in self?.refreshStemsSize() }
        }
    }

    /// Стемы, разделённые до сжатия (float32, ≈ 340 МБ на 4 минуты), — в Opus 128 один раз за запуск, затем LRU.
    private func compactLegacyStemsOnce() {
        guard !compactedLegacyStems else { return }
        compactedLegacyStems = true
        let separator = separator
        Task(priority: .utility) { [weak self] in
            _ = await separator.compactLegacyStems()
            self?.trimStems()
        }
    }

    /// Стемы держим только для треков, клипы которых их используют (Opus 128: ≈ 15 МБ на 4-минутный трек).
    func pruneUnusedStems() {
        // клипы со стемами и под «Минусом»/«Акапеллой» стиля; проекты не прочитались — ничего не удаляем
        guard let used = try? MashupStems.pinnedFileVersionIDs(store: store) else { return }
        let separator = separator
        let running = Set(separationTasks.keys)
        let keep = used.union(running)
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            let directory = StemSeparator.defaultCacheDirectory
            let dirs = (try? fm.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
            for name in dirs where !name.hasPrefix(".") && !keep.contains(name) {
                try? separator.removeStems(fileVersionID: name)
            }
            await MainActor.run { [weak self] in self?.refreshStemsSize() }
        }
    }

    // MARK: - Рендер

    func startRender(_ project: MashupProject, styles: MashupStyles = .none) {
        guard renderTask == nil else { return }
        preview.stop()
        render = .running(0)
        let saved = settings[.mashupsPlaylistID]
        let exporter = exporter
        let report: @Sendable (Double) -> Void = { [weak self] fraction in
            let target = self
            Task { @MainActor in target?.renderProgress(fraction) }
        }
        renderTask = Task { [weak self] in
            do {
                let result = try await exporter.export(project, styles: styles, playlistID: saved.isEmpty ? nil : saved,
                                                       progress: report)
                self?.settings[.mashupsPlaylistID] = result.playlistID
                self?.render = .done(trackID: result.trackID)
            } catch MashupError.cancelled {
                self?.render = .idle
            } catch is CancellationError {
                self?.render = .idle
            } catch {
                self?.render = .failed(error.localizedDescription)
            }
            self?.renderTask = nil
        }
    }

    private func renderProgress(_ fraction: Double) {
        if case .running = render { render = .running(fraction) }
    }

    func cancelRender() {
        renderTask?.cancel()
    }

    func clearRender() {
        if renderTask == nil { render = .idle }
    }

    // MARK: - Версия трека (план 24)

    /// Источник версии: текущий файл трека, его длина и сохранённый анализ (может не быть).
    func versionSource(for track: LibraryTrack) async throws -> TrackVersionSource {
        guard let version = try store.currentFileVersion(trackID: track.id),
              let path = try store.fileVersionPath(id: version.id) else {
            throw MashupError.sourceMissing(title: track.title)
        }
        let url = store.paths.url(forRelativePath: path)
        let store = store
        let (duration, stored) = await Task.detached(priority: .userInitiated) {
            (TrackVersionSource.fileDuration(url), try? store.trackAnalysis(fileVersionID: version.id))
        }.value
        guard let duration, duration > 0 else {
            throw MashupError.unreadableSource(title: track.title, detail: "файл не открывается")
        }
        return TrackVersionSource(trackID: track.id, fileVersionID: version.id, title: track.title,
                                  artistName: track.artistName, artists: track.artists, coverSHA256: track.coverSHA256,
                                  durationSeconds: duration, analysis: stored)
    }

    /// Анализ трека версии (нет в базе — считается сейчас): сетка и секции для превью и рендера.
    func versionAnalysis(_ source: TrackVersionSource) async -> TrackAnalysis? {
        try? await analysis.analysis(fileVersionID: source.fileVersionID, trackID: source.trackID)
    }

    func startVersionRender(_ source: TrackVersionSource, setting: StyleSetting) {
        guard versionTask == nil else { return }
        preview.stop()
        versionRender = .running(0)
        let exporter = exporter
        let report: @Sendable (Double) -> Void = { [weak self] fraction in
            let target = self
            Task { @MainActor in
                if case .running = target?.versionRender { target?.versionRender = .running(fraction) }
            }
        }
        versionTask = Task { [weak self] in
            do {
                let result = try await exporter.exportVersion(source, setting: setting, progress: report)
                self?.versionRender = .done(trackID: result.trackID)
            } catch MashupError.cancelled {
                self?.versionRender = .idle
            } catch is CancellationError {
                self?.versionRender = .idle
            } catch {
                self?.versionRender = .failed(error.localizedDescription)
            }
            self?.versionTask = nil
        }
    }

    func cancelVersionRender() {
        versionTask?.cancel()
    }

    func clearVersionRender() {
        if versionTask == nil { versionRender = .idle }
    }
}
