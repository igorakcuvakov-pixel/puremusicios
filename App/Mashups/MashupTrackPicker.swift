import Analysis
import Library
import Mashup
import Presentation
import SwiftUI

/// Выбор куска: трек библиотеки (поиск) → анализ (готовый или сейчас) → свой кусок с любой секунды, секция
/// или 8-тактовая фраза. Для нового клипа и для замены трека клипа («Заменить трек»).
struct MashupTrackPicker: View {
    let model: MashupsModel
    /// Прилипание краёв своего куска — как в транспорте редактора.
    var snap: MashupSnap = .bar
    var replacing = false
    let onPick: (MashupSourceTrack, TrackAnalysis, MashupRegion) -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List {
                if app.tracks.isEmpty {
                    Text("В библиотеке пока нет треков").foregroundStyle(.secondary)
                }
                ForEach(filtered) { track in
                    NavigationLink {
                        MashupRegionPicker(model: model, track: track, snap: snap, onPick: onPick)
                    } label: {
                        HStack(spacing: 10) {
                            ArtworkSquare(artwork: track.coverSHA256.map { .library(sha256: $0) },
                                          variant: .thumbnail, cornerRadius: 4)
                                .frame(width: 40)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title).lineLimit(1)
                                Text(track.artistName ?? "Неизвестный исполнитель")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: "Трек или исполнитель")
            .navigationTitle(replacing ? "Заменить на…" : "Кусок трека")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
            }
        }
    }

    private var filtered: [LibraryTrack] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return app.tracks }
        return app.tracks.filter {
            $0.title.lowercased().contains(q) || ($0.artistName?.lowercased().contains(q) ?? false)
        }
    }
}

/// Куски трека: свой кусок (с любой секунды), секции (границы новизны) и фразы по 8 тактов, с энергией; «Весь трек».
struct MashupRegionPicker: View {
    let model: MashupsModel
    let track: LibraryTrack
    let snap: MashupSnap
    let onPick: (MashupSourceTrack, TrackAnalysis, MashupRegion) -> Void
    @State private var loaded: (MashupSourceTrack, TrackAnalysis)?
    @State private var error: String?

    var body: some View {
        List {
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            } else if let (source, analysis) = loaded {
                Section {
                    LabeledContent("Темп", value: tempoText(analysis))
                    LabeledContent("Тональность", value: keyText(analysis))
                }
                Section {
                    MashupCustomPiece(analysis: analysis, snap: snap) { region in onPick(source, analysis, region) }
                } header: {
                    Text("Свой кусок")
                } footer: {
                    Text(analysis.grid == nil
                         ? "С любой секунды: ритм трека не найден, края — как выставлены."
                         : "С любой секунды: края прилипают к сетке трека — «\(snap.title)», как в редакторе.")
                }
                Section("Секции") {
                    ForEach(MashupRegion.sections(of: analysis)) { region in
                        regionRow(region, source: source, analysis: analysis)
                    }
                }
                let phrases = MashupRegion.phrases(of: analysis)
                if !phrases.isEmpty {
                    Section("Фразы по 8 тактов") {
                        ForEach(phrases) { region in regionRow(region, source: source, analysis: analysis) }
                    }
                }
                Section {
                    let whole = MashupRegion(title: "Весь трек", startSeconds: 0, endSeconds: analysis.durationSeconds,
                                             energyDB: analysis.meanEnergyDB(from: 0, to: analysis.durationSeconds))
                    regionRow(whole, source: source, analysis: analysis)
                }
            } else {
                HStack {
                    ProgressView()
                    Text("Анализирую трек: темп, доли, секции…").foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(track.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard loaded == nil else { return }
            do {
                loaded = try await model.analysis(for: track)
            } catch {
                self.error = "Не получилось проанализировать трек: \(error.localizedDescription)"
            }
        }
    }

    private func regionRow(_ region: MashupRegion, source: MashupSourceTrack, analysis: TrackAnalysis) -> some View {
        Button {
            onPick(source, analysis, region)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(region.title).foregroundStyle(Color.primary)
                    Text("\(Formatting.duration(Int(region.startSeconds))) – \(Formatting.duration(Int(region.endSeconds))) · \(Formatting.duration(Int(region.durationSeconds.rounded())))")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
                // энергия куска: −60…0 dBFS → полоска
                Capsule()
                    .fill(Color.accentColor.opacity(0.8))
                    .frame(width: max(4, CGFloat((region.energyDB + 60) / 60) * 60), height: 6)
                    .frame(width: 60, alignment: .leading)
                    .accessibilityLabel("Громкость куска")
            }
        }
    }

    private func tempoText(_ analysis: TrackAnalysis) -> String {
        guard let grid = analysis.grid else { return "не найден — клип не подгоняется" }
        let text = "\(MashupBPM.text((grid.bpm * 10).rounded() / 10)) BPM"
        return analysis.tempoIsUncertain ? "\(text), неуверенно" : text
    }

    private func keyText(_ analysis: TrackAnalysis) -> String {
        guard let key = analysis.key else { return "не определена" }
        let text = "\(key.name) (\(key.camelot.code))"
        return analysis.keyIsUncertain ? "\(text), неуверенно" : text
    }
}

/// Свой кусок трека: начало и конец ползунками (края прилипают к сетке, как обрезка), подпись — время и такт.
struct MashupCustomPiece: View {
    let analysis: TrackAnalysis
    let snap: MashupSnap
    let onPick: (MashupRegion) -> Void
    @State private var from: Double = 0
    @State private var to: Double

    init(analysis: TrackAnalysis, snap: MashupSnap, onPick: @escaping (MashupRegion) -> Void) {
        self.analysis = analysis
        self.snap = snap
        self.onPick = onPick
        _to = State(initialValue: analysis.durationSeconds)
    }

    private var region: MashupRegion { MashupRegion.custom(of: analysis, from: from, to: to, snap: snap) }

    var body: some View {
        let region = region
        let duration = max(analysis.durationSeconds, 0.01)
        VStack(alignment: .leading, spacing: 4) {
            Text("Начало: \(pointText(region.startSeconds))").monospacedDigit()
            Slider(value: $from, in: 0...duration)
                .accessibilityLabel("Начало куска")
                .accessibilityValue(pointText(region.startSeconds))
        }
        VStack(alignment: .leading, spacing: 4) {
            Text("Конец: \(pointText(region.endSeconds))").monospacedDigit()
            Slider(value: $to, in: 0...duration)
                .accessibilityLabel("Конец куска")
                .accessibilityValue(pointText(region.endSeconds))
        }
        Button {
            onPick(region)
        } label: {
            Text("Взять \(Formatting.duration(Int(region.startSeconds)))–\(Formatting.duration(Int(region.endSeconds.rounded()))) · \(Formatting.duration(Int(region.durationSeconds.rounded())))")
                .monospacedDigit()
        }
    }

    /// «1:23 · такт 42»; край трека — «начало трека» / «конец трека».
    private func pointText(_ t: Double) -> String {
        let time = Formatting.duration(Int(t.rounded(.down)))
        if t <= 0 { return "\(time) · начало трека" }
        if t >= analysis.durationSeconds - 1e-6 { return "\(Formatting.duration(Int(t.rounded()))) · конец трека" }
        guard let downbeats = analysis.grid?.downbeats, !downbeats.isEmpty else { return time }
        let bar = (downbeats.lastIndex { $0 <= t + 0.05 } ?? -1) + 1
        return bar == 0 ? "\(time) · до первого такта" : "\(time) · такт \(bar)"
    }
}
