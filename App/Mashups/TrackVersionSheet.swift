import Library
import Mashup
import Presentation
import SwiftUI

/// «Сделать версию…» из меню трека (план 24): чипы стилей, «Сила», короткое превью с громкого места трека,
/// «Сохранить в библиотеку» — новый трек «Название (nightcore)» того же исполнителя с обложкой источника и меткой стиля.
/// Превью и рендер — движок миксапов (библиотека на паузе, пока звучит превью).
struct TrackVersionSheet: View {
    let track: LibraryTrack
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var source: TrackVersionSource?
    /// Проект превью собирается один раз: темп не меняется под звучащим превью, когда догоняет анализ.
    @State private var previewProject: MashupProject?
    @State private var failure: String?
    @State private var setting = StyleSetting(.nightcore)
    @State private var dragging: Double?
    @State private var analyzing = false
    @State private var savedTitle = ""

    private var model: MashupsModel { app.mashups }
    private var preview: MashupPreview { model.preview }

    var body: some View {
        NavigationStack {
            List {
                header
                if let failure {
                    Section { Text(failure).foregroundStyle(.red) }
                } else if let source {
                    stylesSection
                    listenSection(source)
                    saveSection(source)
                } else {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                }
            }
            .navigationTitle("Сделать версию")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .task(id: track.id) { await load() }
        .onDisappear {
            preview.stop()
            model.clearVersionRender()
        }
    }

    // MARK: - Шапка

    private var header: some View {
        Section {
            HStack(spacing: 14) {
                CoverImage(sha256: track.coverSHA256, size: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title).font(.headline).lineLimit(2)
                    Text(track.artistName ?? "Неизвестный исполнитель")
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .padding(.vertical, 4)
        } footer: {
            Text("Получится новый трек «\(TrackVersion.title(track.title, preset: setting.preset))» — оригинал останется как есть.")
        }
    }

    // MARK: - Стиль

    private var stylesSection: some View {
        Section {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], alignment: .leading, spacing: 8) {
                ForEach(StylePreset.allCases) { preset in
                    let available = (source.map { TrackVersion.isAvailable(preset, source: $0) } ?? false)
                        && !(preset.needsStems && model.modelError != nil && !stemsReady)
                    StyleChip(title: preset.title, subtitle: preset.subtitle, selected: setting.preset == preset,
                              enabled: available) {
                        guard setting.preset != preset, available else { return }
                        setting = StyleSetting(preset)
                        if preset.needsStems, !stemsReady {
                            separate()   // превью подхватит, когда стемы будут готовы
                        } else {
                            applyToPreview()
                        }
                    }
                }
            }
            .padding(.vertical, 4)
            HStack(spacing: 10) {
                Text("Сила")
                Slider(value: Binding(get: { dragging ?? setting.intensity }, set: { dragging = $0 }), in: 0...1,
                       onEditingChanged: { editing in
                           guard !editing, let value = dragging else { return }
                           dragging = nil
                           setting = StyleSetting(setting.preset, intensity: (value * 20).rounded() / 20)
                           applyToPreview()
                       })
                Text(StyleText.percent(dragging ?? setting.intensity)).monospacedDigit().frame(width: 48, alignment: .trailing)
            }
        } header: {
            Text("Стиль")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text(detail)
                if let gridNote { Text(gridNote) }
                if setting.preset.needsStems { stemsStatus }
            }
        }
    }

    // MARK: - Стемы («Минус», «Акапелла»)

    private var stemsReady: Bool { source.map { model.hasStems($0.fileVersionID) } ?? false }

    /// Ждём стемы: превью и сохранение подождут.
    private var waitingForStems: Bool { setting.preset.needsStems && !stemsReady }

    private func separate() {
        guard let source, model.modelError == nil else { return }
        model.separate(fileVersionID: source.fileVersionID, title: source.title) { applyToPreview() }
    }

    /// Разделение трека для стемового пресета: ход и «Отменить», ошибка и «Ещё раз», не начато — «Разделить».
    @ViewBuilder
    private var stemsStatus: some View {
        if let source, !stemsReady {
            if let error = model.modelError {
                Text(error).foregroundStyle(.red)
            } else if let job = model.separations[source.fileVersionID] {
                if let error = job.error {
                    Text(error).foregroundStyle(.red)
                    Button("Ещё раз") {
                        model.dismissSeparationError(source.fileVersionID)
                        separate()
                    }
                } else {
                    HStack {
                        ProgressView(value: job.fraction) {
                            Text(job.fraction == 0 ? "Загружаю модель…" : "Разделяю трек: \(Int(job.fraction * 100)) %")
                        }
                        Button("Отменить") { model.cancelSeparation(source.fileVersionID) }.buttonStyle(.borderless)
                    }
                }
            } else {
                Text("\(setting.preset.title) делается из стемов: трек нужно разделить (примерно минута на минуту звука, держите приложение открытым).")
                Button("Разделить") { separate() }
            }
        }
    }

    /// Почему недоступны пресеты, которым нужна сетка.
    private var gridNote: String? {
        guard let source, !TrackVersion.isAvailable(.choppedScrewed, source: source) else { return nil }
        if analyzing { return "Chopped & Screwed рубит по тактам — станет доступен, когда найдётся ритм трека." }
        return "Chopped & Screwed рубит по тактам, а ритм этого трека не нашёлся — этот стиль недоступен."
    }

    /// Что делает пресет с этим треком: скорость и длина.
    private var detail: String {
        let params = setting.params
        var parts: [String] = []
        if abs(params.speed - 1) > 1e-9, let source {
            let speed = String(format: "%.2f", params.speed).replacingOccurrences(of: ".", with: ",")
            let length = Formatting.duration(Int(StyleTiming.outputSeconds(contentSeconds: source.durationSeconds,
                                                                           speed: params.speed).rounded()))
            parts.append("×\(speed): темп и тон вместе, длина \(length)")
        }
        if let reverb = params.reverb { parts.append("реверб \(Int(reverb.wetPercent.rounded())) %") }
        if let hz = params.lowPassHz { parts.append("срез верхов \(Int((hz / 100).rounded()) * 100) Гц") }
        if params.highShelfDB > 0 { parts.append("верха +\(String(format: "%.1f", params.highShelfDB).replacingOccurrences(of: ".", with: ",")) дБ") }
        parts += StyleText.processing(params)
        if let hint = StyleText.hint(setting.preset) { parts.append(hint) }
        return parts.isEmpty ? setting.preset.subtitle : parts.joined(separator: " · ")
    }

    // MARK: - Превью

    private func listenSection(_ source: TrackVersionSource) -> some View {
        Section {
            Button {
                if preview.isBusy {
                    preview.stop()
                } else {
                    let project = previewProject ?? TrackVersion.project(source)
                    previewProject = project
                    preview.play(project, styles: TrackVersion.styles(setting, source: source),
                                 fromSeconds: TrackVersion.previewStartSeconds(source))
                }
            } label: {
                Label(preview.isBusy ? "Стоп" : "Слушать", systemImage: preview.isBusy ? "stop.fill" : "play.fill")
            }
            .disabled(isRendering || (waitingForStems && !preview.isBusy))
            if let status = previewStatus {
                Text(status).font(.caption).foregroundStyle(previewFailed ? .red : .secondary)
            }
            if analyzing {
                Text("Ищу ритм трека — для сетки новой версии…").font(.caption).foregroundStyle(.secondary)
            }
        } footer: {
            Text("Превью начинается с громкого места трека; стиль и «Силу» можно менять на ходу.")
        }
    }

    private var previewStatus: String? {
        switch preview.state {
        case .idle: return nil
        case .preparing: return "Готовлю трек…"
        case .playing:
            let speed = setting.params.speed
            return "Играет: \(Formatting.duration(Int((preview.positionSeconds / speed).rounded(.down))))"
        case .failed(let message): return message
        }
    }

    private var previewFailed: Bool {
        if case .failed = preview.state { return true }
        return false
    }

    private func applyToPreview() {
        guard preview.isBusy, let project = previewProject, let source else { return }
        preview.update(project, styles: TrackVersion.styles(setting, source: source))
    }

    // MARK: - Сохранение

    private var isRendering: Bool {
        if case .running = model.versionRender { return true }
        return false
    }

    @ViewBuilder
    private func saveSection(_ source: TrackVersionSource) -> some View {
        Section {
            switch model.versionRender {
            case .idle:
                Button {
                    savedTitle = TrackVersion.title(source.title, preset: setting.preset)
                    model.startVersionRender(source, setting: setting)
                } label: {
                    Label("Сохранить в библиотеку", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .foregroundStyle(.black)
                .disabled(waitingForStems)
                .listRowBackground(Color.clear)
            case .running(let fraction):
                HStack {
                    ProgressView(value: fraction) {
                        Text("Сохраняю: \(Int(fraction * 100)) %").font(.caption)
                    }
                    Button("Отменить", role: .cancel) { model.cancelVersionRender() }
                        .buttonStyle(.borderless)
                }
            case .done:
                Label("Готово: «\(savedTitle)» в библиотеке", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Button("Сделать ещё версию") { model.clearVersionRender() }
            case .failed(let message):
                Text(message).foregroundStyle(.red)
                Button("OK") { model.clearVersionRender() }
            }
        } footer: {
            Text("Тот же путь, что у миксапов: ступень качества из «Качества и памяти», громкость и лимитер −1 dBFS.")
        }
    }

    // MARK: - Загрузка

    private func load() async {
        do {
            var loaded = try await model.versionSource(for: track)
            source = loaded
            if loaded.analysis == nil {
                analyzing = true
                loaded.analysis = await model.versionAnalysis(loaded)
                source = loaded
                analyzing = false
            }
        } catch {
            failure = ErrorText.describe(error, failed: "Трек не открылся")
        }
    }
}
