import Library
import Mashup
import SwiftUI

/// Чип стиля (план 24): название, как его знают, и подпись по-русски. Общий для редактора и «Сделать версию…».
struct StyleChip: View {
    let title: String
    let subtitle: String
    let selected: Bool
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(subtitle).font(.caption2).lineLimit(1)
                    .foregroundStyle(selected ? Color.black.opacity(0.7) : Color.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(minWidth: 96, alignment: .leading)
            .foregroundStyle(selected ? Color.black : Color.primary)
            .background(selected ? Color.accentColor : Color.secondary.opacity(0.14),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .opacity(enabled ? 1 : 0.4)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(subtitle)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Подписи стилей.
enum StyleText {
    static func percent(_ intensity: Double) -> String { "\(Int((intensity * 100).rounded())) %" }

    /// «Nightcore · 50 %».
    static func short(_ setting: StyleSetting) -> String { "\(setting.preset.title) · \(percent(setting.intensity))" }

    /// Что делают Swift-звенья и подложка (без скорости, реверба и среза — их подписывает место вызова).
    static func processing(_ params: StyleParams) -> [String] {
        var parts: [String] = []
        if params.lowShelfDB > 0 { parts.append("бас +\(Int(params.lowShelfDB.rounded())) дБ") }
        if params.saturationDrive != nil { parts.append("перегруз") }
        if let crush = params.crush { parts.append("\(crush.bits) бит") }
        if params.wow != nil { parts.append("плёнка плывёт") }
        if let chorus = params.chorus { parts.append("хорус \(Int((chorus.mix * 100).rounded())) %") }
        if let crackle = params.crackle { parts.append("треск \(Int(crackle.levelDB.rounded())) дБ") }
        if params.pan8D != nil { parts.append("оборот вокруг головы около 10 с") }
        if let mix = params.stemMix {
            if mix.vocals < 1 { parts.append(mix.vocals == 0 ? "вокал убран" : "вокал \(Int((mix.vocals * 100).rounded())) %") }
            if mix.music < 1 { parts.append(mix.music == 0 ? "музыка убрана" : "музыка \(Int((mix.music * 100).rounded())) %") }
        }
        if let chop = params.chop {
            let bars = (2...4).contains(chop.everyBars % 10) && !(12...14).contains(chop.everyBars % 100) ? "такта" : "тактов"
            parts.append("рубка раз в \(chop.everyBars) \(bars)" + (chop.stutter ? ", с заиканием" : ""))
        }
        return parts
    }

    /// Совет к пресету: как его слушать.
    static func hint(_ preset: StylePreset) -> String? {
        switch preset {
        case .eightD: "слушать в наушниках — в колонках вращения почти не слышно"
        default: nil
        }
    }
}

/// Строка «Стиль» редактора миксапа (план 24): область (весь миксап, дорожка выделенного клипа, клип), чипы пресетов
/// и «Сила». Стиль всего миксапа меняется на ходу; стиль клипа и дорожки «запекается» в клипы — превью готовит
/// правку в фоне и продолжает с того же такта. «Сила» применяется, когда палец отпущен.
/// «Минус» и «Акапелла» — из стемов: неразделённые треки разделяются по очереди (ход и «Отменить», только пока
/// приложение открыто), превью подхватывает стиль, когда стемы готовы.
struct MashupStyleBar: View {
    let editor: MashupEditor
    let model: MashupsModel
    let onChange: () -> Void
    @State private var kind: Kind = .project
    @State private var dragging: Double?
    /// Почему последний нажатый пресет недоступен (честная подпись вместо молчаливого отказа).
    @State private var blocked: String?

    enum Kind: Hashable { case project, lane, clip }

    /// Область с учётом выделения: без клипа — весь миксап.
    private var scope: StyleScope {
        guard let clipID = editor.selectedClipID, let lane = editor.lane(ofClip: clipID) else { return .project }
        switch kind {
        case .project: return .project
        case .lane: return .lane(lane.id)
        case .clip: return .clip(clipID)
        }
    }

    private var current: StyleSetting? { editor.style(for: scope) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                scopeMenu
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        StyleChip(title: "Без стиля", subtitle: "как есть", selected: current == nil) { set(nil) }
                        ForEach(StylePreset.allCases) { preset in
                            let reason = unavailable(preset)
                            StyleChip(title: preset.title, subtitle: preset.subtitle, selected: current?.preset == preset,
                                      enabled: reason == nil) {
                                guard current?.preset != preset else { return }
                                if let reason {
                                    blocked = reason
                                    return
                                }
                                blocked = nil
                                set(StyleSetting(preset))
                            }
                        }
                    }
                }
            }
            if let current {
                HStack(spacing: 10) {
                    Text("Сила").font(.caption)
                    Slider(value: Binding(get: { dragging ?? current.intensity }, set: { dragging = $0 }), in: 0...1,
                           onEditingChanged: { editing in
                               guard !editing, let value = dragging else { return }
                               dragging = nil
                               set(StyleSetting(current.preset, intensity: (value * 20).rounded() / 20))
                           })
                    Text(StyleText.percent(dragging ?? current.intensity)).font(.caption.monospacedDigit())
                        .frame(width: 44, alignment: .trailing)
                }
                .accessibilityElement(children: .combine)
            }
            if let note = blocked ?? note {
                Text(note).font(.caption2).foregroundStyle(.secondary)
            }
            stemsStatus
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
        .onChange(of: editor.selectedClipID) { _, selected in
            if selected == nil { kind = .project }
            blocked = nil
        }
        .onChange(of: kind) { blocked = nil }
    }

    private var scopeMenu: some View {
        Menu {
            Picker("Куда", selection: $kind) {
                Text("Весь миксап").tag(Kind.project)
                if let clip = editor.selectedClip, let lane = editor.lane(ofClip: clip.id) {
                    Text("Дорожка «\(lane.name)»").tag(Kind.lane)
                    Text("Клип «\(clip.sourceTitle)»").tag(Kind.clip)
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                Label("Стиль", systemImage: "wand.and.stars").font(.caption.weight(.semibold))
                Text(scopeTitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(width: 92, alignment: .leading)
        }
        .accessibilityLabel("Стиль: \(scopeTitle)")
    }

    private var scopeTitle: String {
        switch scope {
        case .project: "весь миксап"
        case .lane: "дорожка"
        case .clip: "клип"
        }
    }

    /// Пояснение к области: что делает скорость в клипе, что наследуется от дорожки.
    private var note: String? {
        switch scope {
        case .project:
            guard let current else { return nil }
            if current.preset.needsStems {
                let what = StyleText.processing(current.params)
                return "\(current.preset.title) собирается из стемов каждого клипа"
                    + (what.isEmpty ? " (на «Силе» 0 — как есть)." : ": \(what.joined(separator: ", ")).")
            }
            let speed = current.params.speed
            if abs(speed - 1) > 1e-9 {
                return "Весь миксап ×\(String(format: "%.2f", speed).replacingOccurrences(of: ".", with: ",")): темп и тон вместе, сетка тоже."
            }
            return StyleText.hint(current.preset).map { "\(current.preset.title): \($0)." }
        case .lane:
            return current == nil ? nil : "Стиль ляжет на каждый клип дорожки (у клипа со своим стилем — его)."
        case .clip(let id):
            if current == nil, let inherited = editor.inheritedStyle(clipID: id) {
                return "Клип звучит стилем дорожки: \(StyleText.short(inherited))."
            }
            if let current, abs(current.params.speed - 1) > 1e-9 {
                return "Темп в миксе держит проект: скорость стиля у клипа — сдвиг тона."
            }
            if current?.preset == .eightD { return "8D в клипе вращается от его начала, оборот 10 с; в наушниках." }
            return nil
        }
    }

    /// Почему пресет недоступен; nil — доступен. Стемовому нужна модель разделения. Сетке (Chopped & Screwed рубит
    /// по тактам): весь миксап — хоть у одного клипа известен ритм (такты проекта — его), дорожка — у всех её клипов,
    /// клип — у него.
    private func unavailable(_ preset: StylePreset) -> String? {
        if preset.needsStems, let error = model.modelError { return "\(preset.title) делается из стемов: \(error)" }
        guard preset.needsGrid else { return nil }
        let clips: [MashupClip]
        switch scope {
        case .project:
            let all = editor.project.lanes.flatMap(\.clips)
            if all.contains(where: { $0.sourceBPM != nil }) { return nil }
            return "\(preset.title) рубит по тактам — у клипов миксапа не найден ритм (анализ)."
        case .lane(let id):
            clips = editor.project.lanes.first { $0.id == id }?.clips ?? []
        case .clip(let id):
            clips = editor.project.lanes.flatMap(\.clips).filter { $0.id == id }
        }
        if !clips.isEmpty, clips.allSatisfy({ $0.sourceBPM != nil }) { return nil }
        return "\(preset.title) рубит по тактам — нужен ритм трека (анализ), а его нет."
    }

    /// Клипы под стемовым пресетом, чьи треки ещё не разделены.
    private var missingStems: [MashupClip] {
        editor.styles.stemsNeeded(in: editor.project).filter { !model.hasStems($0.sourceFileVersionID) }
    }

    /// Ход разделения для «Минуса»/«Акапеллы»: идёт — доля и «Отменить», ошибка — текст и «Ещё раз», не начато —
    /// «Разделить».
    @ViewBuilder
    private var stemsStatus: some View {
        let missing = missingStems
        if !missing.isEmpty {
            if let error = model.modelError {
                Text(error).font(.caption2).foregroundStyle(.red)
            } else if let clip = missing.first(where: { model.separations[$0.sourceFileVersionID] != nil }),
                      let job = model.separations[clip.sourceFileVersionID] {
                if let error = job.error {
                    HStack(spacing: 8) {
                        Text(error).font(.caption2).foregroundStyle(.red)
                        Button("Ещё раз") {
                            model.dismissSeparationError(clip.sourceFileVersionID)
                            separateMissing()
                        }
                        .font(.caption)
                    }
                } else {
                    HStack(spacing: 8) {
                        ProgressView(value: job.fraction) {
                            Text(job.fraction == 0 ? "Загружаю модель…"
                                 : "Разделяю «\(clip.sourceTitle)»: \(Int(job.fraction * 100)) %")
                                .font(.caption2)
                        }
                        Button("Отменить") { model.cancelSeparation(clip.sourceFileVersionID) }
                            .buttonStyle(.borderless).font(.caption)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    Text("Минусу и акапелле нужны стемы: не разделено треков — \(missing.count). Примерно минута на минуту звука, держите приложение открытым.")
                        .font(.caption2).foregroundStyle(.secondary)
                    Button("Разделить") { separateMissing() }.font(.caption)
                }
            }
        }
    }

    private func separateMissing() {
        let onChange = onChange
        model.separateAll(missingStems) { onChange() }
    }

    private func set(_ setting: StyleSetting?) {
        editor.setStyle(setting, for: scope)
        // стемовому пресету нужны стемы: превью подхватит стиль, когда разделение закончится
        if setting?.preset.needsStems == true, !missingStems.isEmpty, model.modelError == nil {
            separateMissing()
            return
        }
        onChange()
    }
}
