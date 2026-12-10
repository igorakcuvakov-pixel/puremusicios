import Library
import Mashup
import Presentation
import Settings
import SwiftUI

/// Список проектов: «Новый миксап», проекты (свайп — удалить; треки-рендеры остаются), место под стемы.
struct MashupsListView: View {
    @Environment(AppModel.self) private var app
    @State private var editing: MashupProject?

    var body: some View {
        let model = app.mashups
        List {
            Section {
                Button {
                    editing = model.createProject()
                } label: {
                    Label("Новый миксап", systemImage: "plus.circle.fill")
                }
            } footer: {
                Text("Эксперимент: склейка новых треков из кусков библиотеки — цепочкой и слоями, с подгонкой темпа и тона. Может работать медленно и с ошибками.")
            }
            if let error = model.listError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            if !model.projects.isEmpty {
                Section("Проекты") {
                    ForEach(model.projects) { summary in
                        Button {
                            editing = model.project(id: summary.id)
                        } label: {
                            MashupProjectRow(summary: summary)
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets { model.delete(model.projects[index].id) }
                    }
                }
            }
            if !model.separations.isEmpty {
                Section("Разделение на стемы") {
                    ForEach(model.separations.keys.sorted(), id: \.self) { id in
                        if let job = model.separations[id] {
                            SeparationRow(fileVersionID: id, job: job)
                        }
                    }
                }
            }
            if model.stemsBytes > 0 {
                Section {
                    LabeledContent("Стемы", value: model.stemsBytes.formatted(.byteCount(style: .file)))
                    Button("Удалить стемы, которые не нужны проектам") { model.pruneUnusedStems() }
                } footer: {
                    Text("Стемы хранятся в Opus 128 (≈ 15 МБ на 4 минуты) в кэше не больше 2 ГБ: сверх лимита давно не нужные удаляются сами, стемы клипов проектов остаются. Система может очистить кэш — тогда трек разделится заново.")
                }
            }
        }
        .navigationTitle("Миксапы")
        .task {
            model.observe()
            model.refreshStemsSize()
        }
        .fullScreenCover(item: $editing) { project in
            MashupEditorView(project: project, model: model)
        }
    }
}

private struct MashupProjectRow: View {
    let summary: MashupProjectSummary

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(summary.title).foregroundStyle(Color.primary)
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if summary.renderCount > 0 {
                Text("В библиотеке")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.green.opacity(0.2), in: Capsule())
                    .foregroundStyle(.green)
            }
        }
        .contentShape(Rectangle())
    }

    private var caption: String {
        var parts: [String] = []
        if summary.clipCount > 0 { parts.append(Formatting.duration(Int(summary.lengthSeconds.rounded()))) }
        parts.append("\(MashupBPM.text(summary.bpm)) BPM")
        parts.append(MashupWords.lanes(summary.laneCount))
        parts.append(summary.updatedAt.formatted(.relative(presentation: .named).locale(Locale(identifier: "ru_RU"))))
        return parts.joined(separator: " · ")
    }
}

/// Строка задачи разделения: доля, отмена; ошибка — честный текст разделителя.
struct SeparationRow: View {
    let fileVersionID: String
    let job: MashupsModel.SeparationJob
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(job.title).lineLimit(1)
                Spacer()
                if job.error == nil {
                    Button("Отменить", role: .cancel) { app.mashups.cancelSeparation(fileVersionID) }
                        .font(.callout)
                } else {
                    Button("Скрыть") { app.mashups.dismissSeparationError(fileVersionID) }
                        .font(.callout)
                }
            }
            if let error = job.error {
                Text(error).font(.caption).foregroundStyle(.red)
            } else {
                ProgressView(value: job.fraction) {
                    Text(job.fraction == 0 ? "Загружаю модель…" : "Разделяю: \(Int(job.fraction * 100)) %")
                        .font(.caption)
                }
            }
        }
        .buttonStyle(.borderless)
    }
}

/// Подписи: темп и падежи.
enum MashupBPM {
    static func text(_ bpm: Double) -> String {
        bpm == bpm.rounded() ? String(Int(bpm)) : String(format: "%.1f", bpm).replacingOccurrences(of: ".", with: ",")
    }
}

enum MashupWords {
    static func lanes(_ n: Int) -> String {
        "\(n) " + plural(n, "дорожка", "дорожки", "дорожек")
    }

    static func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        let m10 = n % 10, m100 = n % 100
        if m10 == 1 && m100 != 11 { return one }
        if (2...4).contains(m10) && !(12...14).contains(m100) { return few }
        return many
    }
}
