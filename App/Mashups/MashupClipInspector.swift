import Analysis
import Library
import Mashup
import Separation
import SwiftUI

/// Инспектор клипа (шторка): громкость и фейды, переход с советом и причиной, темп (авто / вручную ±16 %),
/// тон (с подгонкой к соседу по Камелоту), стемы (модель в приложении), правка анализа, порядок, удалить.
struct MashupClipInspector: View {
    let editor: MashupEditor
    let model: MashupsModel
    let clipID: String
    let onChange: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            if let clip = editor.clip(clipID), let lane = editor.lane(ofClip: clipID) {
                form(clip, lane: lane)
                    .navigationTitle(clip.sourceTitle)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
            } else {
                ContentUnavailableView("Клип удалён", systemImage: "trash")
            }
        }
    }

    private func change(_ body: @escaping (inout MashupClip) -> Void) {
        editor.updateClip(clipID, body)
        onChange()
    }

    private func form(_ clip: MashupClip, lane: MashupLane) -> some View {
        let analysis = editor.analysis(for: clip)
        let index = lane.clips.firstIndex { $0.id == clip.id } ?? 0
        let previous = lane.kind == .chain && index > 0 ? lane.clips[index - 1] : nil
        return Form {
            Section {
                LabeledContent("Трек", value: clip.sourceArtist.map { "\(clip.sourceTitle) — \($0)" } ?? clip.sourceTitle)
                LabeledContent("Кусок", value: regionText(clip, analysis: analysis))
                LabeledContent("Длина", value: MashupClipText.summary(clip, bpm: editor.project.bpm))
            }
            Section("Громкость") {
                VStack(alignment: .leading) {
                    Text("\(Int(clip.gainDB.rounded())) дБ").monospacedDigit()
                    Slider(value: Binding(get: { clip.gainDB }, set: { v in change { $0.gainDB = v.rounded() } }),
                           in: -24...6, step: 1)
                }
                Stepper("Нарастание: \(beatsText(clip.fadeInBeats))", value: Binding(
                    get: { clip.fadeInBeats }, set: { v in change { $0.fadeInBeats = max(0, v) } }), in: 0...32, step: 4)
                Stepper("Затухание: \(beatsText(clip.fadeOutBeats))", value: Binding(
                    get: { clip.fadeOutBeats }, set: { v in change { $0.fadeOutBeats = max(0, v) } }), in: 0...32, step: 4)
            }
            if let previous {
                transitionSection(clip, previous: previous)
            }
            tempoSection(clip, analysis: analysis)
            keySection(clip, analysis: analysis, previous: previous)
            stemsSection(clip)
            if analysis != nil {
                analysisSection(clip, analysis: analysis!)
            }
            Section {
                if lane.kind == .chain {
                    HStack {
                        Button("← Раньше") { editor.moveClip(clip.id, to: index - 1); onChange() }
                            .disabled(index == 0)
                        Spacer()
                        Button("Позже →") { editor.moveClip(clip.id, to: index + 1); onChange() }
                            .disabled(index == lane.clips.count - 1)
                    }
                    .buttonStyle(.borderless)
                }
                Button("Дублировать") { editor.duplicateClip(clip.id); onChange() }
                Button("Удалить клип", role: .destructive) {
                    editor.removeClip(clip.id)
                    onChange()
                    dismiss()
                }
            }
        }
    }

    // MARK: - Переход

    private func transitionSection(_ clip: MashupClip, previous: MashupClip) -> some View {
        let advice = MashupMatcher.adviseTransition(previous: previous, previousAnalysis: editor.analysis(for: previous),
                                                    incoming: clip, incomingAnalysis: editor.analysis(for: clip),
                                                    projectBPM: editor.project.bpm)
        let meter = Double(editor.project.meter)
        return Section {
            Picker("Вид", selection: Binding(get: { clip.transition }, set: { kind in
                change { c in
                    c.transition = kind
                    if kind != .cut, c.transitionBeats == 0 {
                        c.transitionBeats = kind == .echo ? MashupConstants.echoTailBeats : 4 * meter
                    }
                }
            })) {
                ForEach(MashupClip.Transition.allCases, id: \.self) { kind in
                    Text(MashupTransitionText.title(kind)).tag(kind)
                }
            }
            .pickerStyle(.menu)
            if clip.transition != .cut {
                Text(MashupTransitionText.detail(clip.transition)).font(.caption).foregroundStyle(.secondary)
            }
            if clip.transition != .cut {
                Stepper("Длина: \(barsText(clip.transitionBeats / meter))", value: Binding(
                    get: { clip.transitionBeats / meter }, set: { v in change { $0.transitionBeats = max(1, v) * meter } }),
                        in: 1...8)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Совет: \(advice.reason)").font(.callout)
                if advice.kind != clip.transition || (advice.kind != .cut && advice.beats != clip.transitionBeats) {
                    Button("Применить совет") {
                        change { c in
                            c.transition = advice.kind
                            c.transitionBeats = advice.beats
                        }
                    }
                    .buttonStyle(.borderless)
                }
            }
        } header: {
            Text("Переход из «\(previous.sourceTitle)»")
        } footer: {
            Text("Вход — на сильной доле: окно перехода кончается там, где начинается этот клип.")
        }
    }

    // MARK: - Темп и тон

    private func tempoSection(_ clip: MashupClip, analysis: TrackAnalysis?) -> some View {
        let bpm = editor.project.bpm
        return Section {
            if let source = clip.sourceBPM {
                LabeledContent("Темп", value: "\(MashupBPM.text((source * 10).rounded() / 10)) → \(MashupBPM.text(bpm)) BPM")
            }
            LabeledContent("Подгонка", value: MashupClipText.tempo(clip, bpm: bpm))
            Toggle("Авто", isOn: Binding(get: { clip.rateAuto }, set: { auto in
                editor.setRate(clip.id, rate: auto ? nil : clip.rate)
                onChange()
            }))
            if !clip.rateAuto {
                VStack(alignment: .leading) {
                    Text("Скорость \(MashupClipText.percent((clip.rate - 1) * 100))").monospacedDigit()
                    Slider(value: Binding(get: { clip.rate }, set: { v in
                        editor.setRate(clip.id, rate: (v * 1_000).rounded() / 1_000)
                        onChange()
                    }), in: (1 - MashupConstants.manualTempoLimit)...(1 + MashupConstants.manualTempoLimit))
                    if abs(clip.rate - 1) > MashupConstants.autoTempoLimit {
                        Text("Сильное растяжение — возможны артефакты").font(.caption).foregroundStyle(.yellow)
                    }
                }
            }
        } header: {
            Text("Темп")
        } footer: {
            Text("Авто подгоняет кусок под темп проекта (×2 и ÷2 тоже); дальше ±16 % кусок играет в родном темпе.")
        }
    }

    private func keySection(_ clip: MashupClip, analysis: TrackAnalysis?, previous: MashupClip?) -> some View {
        let key = analysis.flatMap { $0.keyIsUncertain ? nil : $0.key }
        let previousKey = previous.flatMap { p in
            editor.analysis(for: p).flatMap { $0.keyIsUncertain ? nil : $0.key?.shifted(by: p.pitchSemitones) }
        }
        return Section {
            Stepper("Тон: \(clip.pitchSemitones == 0 ? "0" : MashupClipText.signed(clip.pitchSemitones)) пт",
                    value: Binding(get: { clip.pitchSemitones }, set: { v in
                        editor.setPitch(clip.id, semitones: v)
                        onChange()
                    }), in: -MashupConstants.manualPitchLimit...MashupConstants.manualPitchLimit)
            if let key {
                let shifted = key.shifted(by: clip.pitchSemitones)
                LabeledContent("Тональность", value: clip.pitchSemitones == 0
                               ? "\(key.name) (\(key.camelot.code))"
                               : "\(key.name) → \(shifted.name) (\(shifted.camelot.code))")
                if let previousKey {
                    if shifted.isCompatible(with: previousKey) {
                        Text("Совместимо с предыдущим (\(previousKey.camelot.code))").font(.callout).foregroundStyle(.green)
                    } else {
                        let s = key.smallestCompatibleShift(to: previousKey)
                        Text("Не совместимо с предыдущим (\(previousKey.camelot.code))").font(.callout)
                            .foregroundStyle(.yellow)
                        if abs(s) <= MashupConstants.autoPitchLimit {
                            Button("Подогнать: тон \(MashupClipText.signed(s))") {
                                editor.setPitch(clip.id, semitones: s)
                                onChange()
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            } else {
                Text("Тональность не определена").foregroundStyle(.secondary)
            }
        } header: {
            Text("Тон")
        } footer: {
            Text("Сдвиг тона без смены темпа. Больше ±3 полутонов голос звучит неестественно.")
        }
    }

    // MARK: - Стемы

    private func stemsSection(_ clip: MashupClip) -> some View {
        let fv = clip.sourceFileVersionID
        let job = model.separations[fv]
        let ready = model.hasStems(fv)
        let selected = Set(clip.stems ?? [])
        return Section {
            Picker("Звучит", selection: Binding<String>(get: {
                guard let stems = clip.stems else { return "mix" }
                return Set(stems) == ["vocals"] ? "vocals" : Set(stems) == ["drums", "bass", "other"] ? "instrumental" : "custom"
            }, set: { choice in
                switch choice {
                case "vocals": applyStems(["vocals"], clip: clip, ready: ready)
                case "instrumental": applyStems(["drums", "bass", "other"], clip: clip, ready: ready)
                case "mix": change { $0.stems = nil }
                default: break
                }
            })) {
                Text("Весь трек").tag("mix")
                Text("Вокал").tag("vocals")
                Text("Без вокала").tag("instrumental")
                if clip.stems != nil, !["vocals", "instrumental"].contains(stemsTag(clip)) {
                    Text("Свой набор").tag("custom")
                }
            }
            ForEach(Stem.allCases, id: \.self) { stem in
                Toggle(stem.title, isOn: Binding(get: { selected.contains(stem.rawValue) }, set: { on in
                    var next = selected
                    if on { next.insert(stem.rawValue) } else { next.remove(stem.rawValue) }
                    if next.isEmpty || next.count == Stem.allCases.count {
                        change { $0.stems = nil }
                    } else {
                        applyStems(Array(next).sorted(), clip: clip, ready: ready)
                    }
                }))
            }
            if let error = model.modelError {
                Text(error).font(.callout).foregroundStyle(.red)
            } else if let job {
                if let error = job.error {
                    Text(error).font(.callout).foregroundStyle(.red)
                } else {
                    HStack {
                        ProgressView(value: job.fraction) {
                            Text(job.fraction == 0 ? "Загружаю модель…" : "Разделяю: \(Int(job.fraction * 100)) %")
                                .font(.caption)
                        }
                        Button("Отменить") { model.cancelSeparation(fv) }.buttonStyle(.borderless)
                    }
                }
            } else if !ready {
                Text("Трек ещё не разделён: выбор стема запустит разделение (примерно минута на минуту звука, держите приложение открытым).")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text("Стемы")
        }
        .disabled(model.modelError != nil)
    }

    private func stemsTag(_ clip: MashupClip) -> String {
        guard let stems = clip.stems else { return "mix" }
        let set = Set(stems)
        return set == ["vocals"] ? "vocals" : set == ["drums", "bass", "other"] ? "instrumental" : "custom"
    }

    /// Стемы готовы — сразу; нет — разделение, по готовности клип переключится сам.
    private func applyStems(_ stems: [String], clip: MashupClip, ready: Bool) {
        if ready {
            change { $0.stems = stems }
            return
        }
        let editor = editor
        let id = clip.id
        let onChange = onChange
        model.separate(fileVersionID: clip.sourceFileVersionID, title: clip.sourceTitle) {
            editor.updateClip(id) { $0.stems = stems }
            onChange()
        }
    }

    // MARK: - Анализ

    private func analysisSection(_ clip: MashupClip, analysis: TrackAnalysis) -> some View {
        Section {
            HStack {
                Button("Темп ×2") { fix(clip, tempo: analysis.userTempoFix == .double ? nil : .double,
                                        shift: analysis.userDownbeatShift) }
                Spacer()
                Button("Темп ÷2") { fix(clip, tempo: analysis.userTempoFix == .half ? nil : .half,
                                        shift: analysis.userDownbeatShift) }
            }
            HStack {
                Button("Сильная доля ←") { fix(clip, tempo: analysis.userTempoFix, shift: analysis.userDownbeatShift - 1) }
                Spacer()
                Button("→") { fix(clip, tempo: analysis.userTempoFix, shift: analysis.userDownbeatShift + 1) }
            }
            if analysis.tempoIsUncertain || analysis.downbeatIsUncertain {
                Text("Анализ не уверен в сетке этого трека — проверьте на слух.").font(.caption).foregroundStyle(.yellow)
            }
        } header: {
            Text("Сетка трека")
        } footer: {
            Text("Если такты не совпадают на слух: анализ мог ошибиться вдвое или сдвинуть сильную долю.")
        }
        .buttonStyle(.borderless)
    }

    private func fix(_ clip: MashupClip, tempo: TrackAnalysis.TempoFix?, shift: Int) {
        let fv = clip.sourceFileVersionID
        guard let updated = model.setAnalysisFix(fileVersionID: fv, tempoFix: tempo, downbeatShift: max(-3, min(3, shift)))
        else { return }
        editor.analyses[fv] = updated
        editor.edit { project in
            for l in project.lanes.indices {
                for c in project.lanes[l].clips.indices where project.lanes[l].clips[c].sourceFileVersionID == fv {
                    project.lanes[l].clips[c].sourceBPM = updated.grid?.bpm
                }
            }
        }
        onChange()
    }

    // MARK: - Подписи

    private func regionText(_ clip: MashupClip, analysis: TrackAnalysis?) -> String {
        let seconds = "\(formatTime(clip.inSeconds))–\(formatTime(clip.outSeconds))"
        guard let downbeats = analysis?.grid?.downbeats, !downbeats.isEmpty else { return seconds }
        let first = (downbeats.firstIndex { $0 >= clip.inSeconds - 0.05 } ?? 0) + 1
        let last = max(first, downbeats.lastIndex { $0 < clip.outSeconds - 0.05 }.map { $0 + 1 } ?? first)
        return "такты \(first)–\(last) · \(seconds)"
    }

    private func formatTime(_ t: Double) -> String {
        let s = Int(t)
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private func beatsText(_ beats: Double) -> String {
        beats == 0 ? "нет" : barsText(beats / Double(editor.project.meter))
    }

    private func barsText(_ bars: Double) -> String {
        let n = Int(bars.rounded())
        return "\(n) " + MashupWords.plural(n, "такт", "такта", "тактов")
    }
}

/// Подписи переходов.
enum MashupTransitionText {
    static func title(_ kind: MashupClip.Transition) -> String {
        switch kind {
        case .cut: "Срез"
        case .crossfade: "Кроссфейд"
        case .filter: "Фильтр"
        case .bassSwap: "Обмен баса"
        case .echo: "Эхо"
        }
    }

    static func detail(_ kind: MashupClip.Transition) -> String {
        switch kind {
        case .cut: "Стык на сильной доле, анти-щелчок 20 мс."
        case .crossfade: "Кроссфейд с равной мощностью на всё окно."
        case .filter: "Уходящий — ФНЧ 20 кГц → 300 Гц, входящий — ФВЧ 300 → 20 Гц."
        case .bassSwap: "Верха — кроссфейд на всё окно, бас ниже 150 Гц передаётся за долю на средней сильной доле."
        case .echo: "Уходящий срезается в начале окна, его последняя доля повторяется эхом (−5 дБ на повтор); входящий — сразу в полный уровень."
        }
    }

    static func icon(_ kind: MashupClip.Transition) -> String {
        switch kind {
        case .cut, .crossfade: "diamond.fill"
        case .filter: "camera.filters"
        case .bassSwap: "speaker.wave.1.fill"
        case .echo: "dot.radiowaves.right"
        }
    }
}
