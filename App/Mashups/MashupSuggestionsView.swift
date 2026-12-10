import Analysis
import Library
import Mashup
import SwiftUI

/// «Что дальше?» (спека §3.7): куски библиотеки под конец цепочки — тон по Камелоту, темп ±8 %, энергия на стыке,
/// граница секции; у каждого — оценка и причина. «Взять» — в конец цепочки с подгонкой тона и советом перехода.
struct MashupSuggestionsView: View {
    let editor: MashupEditor
    let model: MashupsModel
    let onTake: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var suggestions: [MashupSuggestion]?
    @State private var backlog = 0

    var body: some View {
        NavigationStack {
            List {
                if let suggestions {
                    let fitting = suggestions.filter { !$0.outsideLimits }.prefix(10)
                    let outside = suggestions.filter(\.outsideLimits).prefix(5)
                    if suggestions.isEmpty {
                        Text("Подходящих кусков нет: у треков библиотеки ещё нет анализа или их мало.")
                            .foregroundStyle(.secondary)
                    }
                    if !fitting.isEmpty {
                        Section {
                            ForEach(Array(fitting)) { row($0) }
                        } header: {
                            Text(headerText)
                        }
                    }
                    if !outside.isEmpty {
                        Section {
                            ForEach(Array(outside)) { row($0) }
                        } header: {
                            Text("Вне авто-пределов")
                        } footer: {
                            Text("Темп дальше ±8 %: сильное растяжение или срез без наложения.")
                        }
                    }
                    if backlog > 0 {
                        Section {
                            Text("Ещё \(backlog) треков ждут анализа — он идёт в фоне, пока приложение открыто.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    HStack {
                        ProgressView()
                        Text("Подбираю…").foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Что дальше?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } } }
            .task {
                let tail = editor.chainTail
                let analysis = tail.flatMap { editor.analysis(for: $0) }
                suggestions = await model.suggestions(after: tail, analysis: analysis, projectBPM: editor.project.bpm)
                backlog = (try? model.store.analysisBacklogCount()) ?? 0
            }
        }
    }

    private var headerText: String {
        guard let tail = editor.chainTail else { return "Под темп проекта" }
        return "После «\(tail.sourceTitle)»"
    }

    private func row(_ s: MashupSuggestion) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(s.score)")
                .font(.headline.monospacedDigit())
                .frame(width: 36, height: 36)
                .background(scoreColor(s.score).opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 3) {
                Text(s.title).lineLimit(1)
                if let artist = s.artist {
                    Text(artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(s.reason).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Взять") {
                guard let analysis = model.storedAnalysis(fileVersionID: s.fileVersionID) else { return }
                editor.take(s, analysis: analysis)
                onTake()
                dismiss()
            }
            .buttonStyle(.bordered)
        }
    }

    private func scoreColor(_ score: Int) -> Color {
        score >= 75 ? .green : score >= 50 ? .yellow : .orange
    }
}
