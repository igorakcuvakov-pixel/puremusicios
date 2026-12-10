import Analysis
import Library
import Mashup
import Presentation
import SwiftUI

/// Редактор миксапа (спека §9.2, упрощённо для v1): шапка (Готово, название, отмена/повтор), транспорт
/// (▶/■, время, темп, прилипание, масштаб), «В библиотеку», таймлайн «такт.доля» с дорожками-цепочками
/// и слоями. Тап по клипу — выделить, перетаскивание — переставить (цепочка) или сдвинуть (слой),
/// ручки по краям — обрезать по долям источника, «Инспектор» — всё остальное.
///
/// Курсор ставят тапом или ведением пальца по линейке (и тапом по пустому месту дорожки); при звуке это
/// перемотка. Звук остановился сам (конец, ошибка) — курсор остаётся там, где кончилось, а не прыгает назад.
/// «С момента T — другой трек»: курсор на T → «Разрезать по курсору» → правая часть → «Заменить трек».
struct MashupEditorView: View {
    let model: MashupsModel
    @State private var editor: MashupEditor
    @Environment(\.dismiss) private var dismiss
    @State private var pointsPerBeat: CGFloat = 10
    @State private var snap: MashupSnap = .bar
    @State private var cursorBeats: Double = 0
    /// Палец ведёт по линейке: плейхед показывает его, звук — где был; отпустили — перемотка.
    @State private var scrubBeats: Double?
    @State private var picking: PickTarget?
    @State private var inspecting = false
    @State private var suggesting = false
    @State private var renaming = false
    @State private var title = ""

    /// Зачем открыт выбор куска: добавить в дорожку (в слой — на такт курсора в момент «+») или заменить трек клипа.
    struct PickTarget: Identifiable {
        enum Purpose {
            case add(laneID: String, atBeat: Double)
            case replace(clipID: String)
        }

        let id = UUID()
        var purpose: Purpose

        var isReplacing: Bool {
            if case .replace = purpose { return true }
            return false
        }
    }

    init(project: MashupProject, model: MashupsModel) {
        self.model = model
        _editor = State(initialValue: MashupEditor(project: project, styles: model.styles(projectID: project.id),
                                                   save: { model.save($0) },
                                                   saveStyles: { model.saveStyles($0, projectID: project.id) }))
    }

    private var preview: MashupPreview { model.preview }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                transport
                if !editor.isEmpty {
                    MashupStyleBar(editor: editor, model: model, onChange: applyEditToPreview)
                }
                Divider()
                if editor.isEmpty {
                    emptyState
                } else {
                    MashupTimelineView(editor: editor, requestedPointsPerBeat: $pointsPerBeat, snap: snap,
                                       scrubBeats: $scrubBeats, playheadBeats: playheadBeats,
                                       onSeek: seek,
                                       onAddClip: { lane in picking = addTarget(lane) },
                                       onEdited: applyEditToPreview)
                }
                if let error = model.saveError ?? previewError {
                    Text(error).font(.caption).foregroundStyle(.red).padding(8)
                }
                selectionBar
                renderBar
            }
            .navigationTitle(editor.project.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .task { await loadAnalyses() }
            .onDisappear { preview.stop() }
            .onChange(of: preview.isPlaying) { wasPlaying, isPlaying in
                // звук кончился или упал — курсор там, где он был, а не там, откуда начинали
                if wasPlaying, !isPlaying { cursorBeats = preview.positionBeats }
            }
            .sheet(item: $picking) { target in
                MashupTrackPicker(model: model, snap: snap, replacing: target.isReplacing) { source, analysis, region in
                    switch target.purpose {
                    case .add(let laneID, let atBeat):
                        editor.addClip(source, analysis: analysis, region: region, laneID: laneID, atBeat: atBeat)
                    case .replace(let clipID):
                        editor.replaceSource(clipID, with: source, analysis: analysis, region: region)
                    }
                    picking = nil
                    applyEditToPreview()
                }
            }
            .sheet(isPresented: $inspecting) {
                if let id = editor.selectedClipID {
                    MashupClipInspector(editor: editor, model: model, clipID: id, onChange: applyEditToPreview)
                        .presentationDetents([.medium, .large])
                }
            }
            .sheet(isPresented: $suggesting) {
                MashupSuggestionsView(editor: editor, model: model) { applyEditToPreview() }
                    .presentationDetents([.medium, .large])
            }
            .alert("Название миксапа", isPresented: $renaming) {
                TextField("Название", text: $title)
                Button("Готово") { editor.rename(title) }
                Button("Отмена", role: .cancel) {}
            }
        }
    }

    // MARK: - Шапка

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("Готово") {
                preview.stop()
                dismiss()
            }
        }
        ToolbarItem(placement: .principal) {
            Button {
                title = editor.project.title
                renaming = true
            } label: {
                VStack(spacing: 0) {
                    Text(editor.project.title).font(.headline).lineLimit(1)
                    Text("миксап · эксперимент").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .foregroundStyle(Color.primary)
            .accessibilityHint("Переименовать")
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { editor.undo(); applyEditToPreview() } label: { Image(systemName: "arrow.uturn.backward") }
                .disabled(!editor.canUndo)
                .accessibilityLabel("Отменить")
            Button { editor.redo(); applyEditToPreview() } label: { Image(systemName: "arrow.uturn.forward") }
                .disabled(!editor.canRedo)
                .accessibilityLabel("Повторить")
        }
    }

    // MARK: - Транспорт

    private var transport: some View {
        HStack(spacing: 14) {
            Button {
                if preview.isBusy {
                    cursorBeats = playheadBeats
                    preview.stop()
                } else {
                    // курсор в конце миксапа или за ним — играем сначала
                    if cursorBeats >= editor.lengthBeats - 1e-6 { cursorBeats = 0 }
                    play(fromBeats: cursorBeats)
                }
            } label: {
                Image(systemName: preview.isBusy ? "stop.fill" : "play.fill")
                    .font(.title2)
                    .frame(width: 44, height: 44)
            }
            .disabled(editor.isEmpty)
            .accessibilityLabel(preview.isBusy ? "Стоп" : "Играть")
            VStack(alignment: .leading, spacing: 2) {
                Text(timeText).font(.callout.monospacedDigit())
                if case .preparing(let done, let total) = preview.state {
                    Text(total == 0 ? "Готовлю клипы…" : "Готовлю клипы: \(done) из \(total)")
                        .font(.caption2).foregroundStyle(.secondary)
                } else if preview.isApplyingEdit {
                    Text("Готовлю правку…").font(.caption2).foregroundStyle(.secondary)
                } else {
                    Text("такт \(Int(playheadBeats / Double(editor.project.meter)) + 1)")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Menu {
                ForEach([-4.0, -1, -0.5, 0.5, 1, 4], id: \.self) { step in
                    Button(step > 0 ? "+\(MashupBPM.text(step)) BPM" : "\(MashupBPM.text(step)) BPM") {
                        editor.setBPM(editor.project.bpm + step)
                        applyEditToPreview()
                    }
                }
                let sources = Set(editor.project.lanes.flatMap(\.clips).compactMap(\.sourceBPM))
                if !sources.isEmpty {
                    Section("Темп трека") {
                        ForEach(sources.sorted(), id: \.self) { bpm in
                            Button("\(MashupBPM.text((bpm * 2).rounded() / 2)) BPM") {
                                editor.setBPM(bpm)
                                applyEditToPreview()
                            }
                        }
                    }
                }
            } label: {
                Text("\(MashupBPM.text(editor.project.bpm)) BPM").font(.callout.monospacedDigit())
            }
            .accessibilityLabel("Темп проекта")
            Picker("Прилипание", selection: $snap) {
                ForEach(MashupSnap.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            HStack(spacing: 4) {
                Button { pointsPerBeat = max(3, pointsPerBeat / 1.5) } label: { Image(systemName: "minus.magnifyingglass") }
                    .accessibilityLabel("Мельче")
                Button { pointsPerBeat = min(60, pointsPerBeat * 1.5) } label: { Image(systemName: "plus.magnifyingglass") }
                    .accessibilityLabel("Крупнее")
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
    }

    /// Плейхед в долях: палец на линейке; у превью — по темпу звучащего плана (после смены темпа остаётся на своём
    /// такте); без звука — курсор.
    private var playheadBeats: Double {
        if let scrubBeats { return scrubBeats }
        guard preview.isPlaying else { return cursorBeats }
        return preview.positionBeats
    }

    /// Время на слух: со стилем мастера — после varispeed (Nightcore ×1,25: 4:00 → 3:12).
    private var timeText: String {
        let speed = editor.styles.project?.params.speed ?? 1
        let now = Int((playheadBeats * 60 / editor.project.bpm / speed).rounded(.down))
        let total = Int((editor.lengthSeconds / speed).rounded())
        return "\(Formatting.duration(now)) / \(Formatting.duration(total))"
    }

    private var previewError: String? {
        if case .failed(let message) = preview.state { return message }
        return nil
    }

    private func play(fromBeats beats: Double) {
        preview.play(editor.project, styles: editor.styles, fromBeats: beats)
    }

    /// Курсор сюда; звучит или готовится — перемотка без повторной подготовки клипов.
    private func seek(_ beats: Double) {
        cursorBeats = max(0, beats)
        preview.seek(toBeats: cursorBeats)
    }

    /// «+» дорожки: цепочка — в конец, слой — на такт курсора (плейхеда при звуке) в момент нажатия.
    private func addTarget(_ lane: MashupLane) -> PickTarget {
        let meter = Double(editor.project.meter)
        let at = lane.kind == .layer ? (playheadBeats / meter).rounded(.down) * meter : 0
        return PickTarget(purpose: .add(laneID: lane.id, atBeat: at))
    }

    /// Разрезать выделенный клип по курсору (прилипание — как в транспорте); выделится правая часть.
    private func splitAtCursor(_ clip: MashupClip) {
        guard editor.split(clip.id, atBeat: playheadBeats, snap: snap) != nil else { return }
        applyEditToPreview()
    }

    /// Правка во время звучания: громкость, mute и solo дорожки — сразу; гейн, фейды и вид перехода — в следующие
    /// буферы; структура — клипы готовятся в фоне, звук продолжается с того же такта.
    private func applyEditToPreview() {
        guard preview.isBusy else { return }
        preview.update(editor.project, styles: editor.styles)
    }

    // MARK: - Пусто, выделение, рендер

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Пустой миксап", systemImage: "waveform.path")
        } description: {
            Text("Возьмите кусок трека из библиотеки — он встанет в цепочку. Темп проекта возьмётся у первого трека.")
        } actions: {
            Button("Добавить трек") {
                if editor.project.lanes.isEmpty { editor.addLane(.chain) }
                if let lane = editor.project.lanes.first { picking = addTarget(lane) }
            }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(.black)
        }
        .frame(maxHeight: .infinity)
    }

    @ViewBuilder
    private var selectionBar: some View {
        if let clip = editor.selectedClip {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(clip.sourceTitle).font(.callout.weight(.semibold)).lineLimit(1)
                    Text(selectionSummary(clip)).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Button { splitAtCursor(clip) } label: { Image(systemName: "scissors") }
                    .disabled(editor.splitPoint(clip.id, atBeat: playheadBeats, snap: snap) == nil)
                    .accessibilityLabel("Разрезать по курсору")
                    .accessibilityHint("Курсор — внутри клипа: тап или ведите пальцем по линейке тактов")
                Button { picking = PickTarget(purpose: .replace(clipID: clip.id)) } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                }
                .accessibilityLabel("Заменить трек")
                .accessibilityHint("Этот кусок — из другого трека, место и переход остаются")
                Button { inspecting = true } label: { Image(systemName: "slider.horizontal.3") }
                    .accessibilityLabel("Инспектор")
                Button(role: .destructive) {
                    editor.removeClip(clip.id)
                    applyEditToPreview()
                } label: { Image(systemName: "trash") }
                    .accessibilityLabel("Удалить клип")
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(.thinMaterial)
        } else if !editor.isEmpty {
            HStack {
                Button {
                    suggesting = true
                } label: {
                    Label("Что дальше?", systemImage: "sparkles")
                }
                Spacer()
                Menu {
                    Button("Слой (звучит вместе)") { editor.addLane(.layer) }
                    Button("Цепочка") { editor.addLane(.chain) }
                } label: {
                    Label("Дорожка", systemImage: "plus")
                }
                .disabled(editor.project.lanes.count >= MashupConstants.maxLanes)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder
    private var renderBar: some View {
        HStack {
            switch model.render {
            case .idle:
                Button {
                    model.startRender(editor.project, styles: editor.styles)
                } label: {
                    Label("Сохранить в библиотеку", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .foregroundStyle(.black)
                .disabled(editor.isEmpty)
            case .running(let fraction):
                ProgressView(value: fraction) {
                    Text("Сохраняю: \(Int(fraction * 100)) %").font(.caption)
                }
                Button("Отменить", role: .cancel) { model.cancelRender() }
            case .done:
                Label("Готово: трек в «Мои миксапы», исполнитель «Миксап»", systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.green)
                Spacer()
                Button("OK") { model.clearRender() }
            case .failed(let message):
                Text(message).font(.caption).foregroundStyle(.red)
                Spacer()
                Button("OK") { model.clearRender() }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    /// Подпись выделенного клипа со стилем клипа или его дорожки (и стемовым пресетом — «Минус», «Акапелла»).
    private func selectionSummary(_ clip: MashupClip) -> String {
        let base = MashupClipText.summary(clip, bpm: editor.project.bpm)
        guard let lane = editor.lane(ofClip: clip.id) else { return base }
        let stem = [editor.styles.clips[clip.id], editor.styles.lanes[lane.id]].compactMap { $0 }
            .first { $0.preset.needsStems }
        let titles = [editor.styles.clipStyle(clip.id, lane: lane.id), stem].compactMap { $0?.preset.title }
        return titles.isEmpty ? base : "\(base) · \(titles.joined(separator: " + "))"
    }

    /// Анализы источников проекта: из базы (готовые после упаковки или догона).
    private func loadAnalyses() async {
        for clip in editor.project.lanes.flatMap(\.clips) where editor.analyses[clip.sourceFileVersionID] == nil {
            if let analysis = model.storedAnalysis(fileVersionID: clip.sourceFileVersionID) {
                editor.analyses[clip.sourceFileVersionID] = analysis
            }
        }
    }
}

/// Подписи клипа.
enum MashupClipText {
    /// «Такты 17–32 · 0:32 · +4,3 % · тон +1 · вокал».
    static func summary(_ clip: MashupClip, bpm: Double) -> String {
        var parts: [String] = []
        let seconds = (clip.outSeconds - clip.inSeconds) / clip.rate
        parts.append(Formatting.duration(Int(seconds.rounded())))
        parts.append(tempo(clip, bpm: bpm))
        if clip.pitchSemitones != 0 { parts.append("тон \(signed(clip.pitchSemitones))") }
        if let stems = clip.stems { parts.append(stemsTitle(stems)) }
        return parts.joined(separator: " · ")
    }

    static func tempo(_ clip: MashupClip, bpm: Double) -> String {
        switch MashupTimeline.tempoFit(clip, projectBPM: bpm) {
        case .noGrid: "темп не найден"
        case .native: "родной темп"
        case .matched(let p): percent(p)
        case .strong(let p): "\(percent(p)) — сильно"
        case .unmatched(let source): "не подогнан (\(MashupBPM.text((source * 2).rounded() / 2)) BPM)"
        }
    }

    static func percent(_ p: Double) -> String {
        let text = String(format: "%+.1f %%", p).replacingOccurrences(of: ".", with: ",")
        return text
    }

    static func signed(_ n: Int) -> String { n > 0 ? "+\(n)" : "\(n)" }

    static func stemsTitle(_ stems: [String]) -> String {
        let set = Set(stems)
        if set == ["drums", "bass", "other"] { return "без вокала" }
        return ["vocals": "вокал", "drums": "ударные", "bass": "бас", "other": "остальное"]
            .filter { set.contains($0.key) }.map(\.value).sorted().joined(separator: " + ")
    }
}
