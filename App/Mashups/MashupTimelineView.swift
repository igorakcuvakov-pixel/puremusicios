import Analysis
import Library
import Mashup
import SwiftUI

/// Таймлайн: линейка тактов (тап или ведение пальцем — курсор сюда), дорожки с закреплёнными шапками слева,
/// клипы с волной энергии. Тап по пустому месту дорожки — тоже курсор. Перетаскивание выделенного клипа —
/// переставить (цепочка) или сдвинуть (слой); ручки по краям — обрезка по сетке источника. Щипок — масштаб.
struct MashupTimelineView: View {
    let editor: MashupEditor
    /// Масштаб, который просит экран; рисуется не шире `maxWidth` (слои Canvas — в памяти целиком).
    @Binding var requestedPointsPerBeat: CGFloat
    let snap: MashupSnap
    /// Курсор, пока палец ведёт по линейке (nil — не ведёт); отпустили — `onSeek`.
    @Binding var scrubBeats: Double?
    /// Плейхед: при звуке — позиция превью, без звука — курсор, при ведении по линейке — палец.
    let playheadBeats: Double
    let onSeek: (Double) -> Void
    let onAddClip: (MashupLane) -> Void
    var onEdited: () -> Void = {}

    @State private var drag: DragState?
    @State private var zoomBase: CGFloat?

    struct DragState: Equatable {
        enum Kind { case move, trimStart, trimEnd }
        var clipID: String
        var kind: Kind
        var dx: CGFloat
    }

    static let laneHeight: CGFloat = 78
    static let headerWidth: CGFloat = 70
    static let rulerHeight: CGFloat = 26
    static let palette: [Color] = [.orange, .teal, .purple, .pink, .green, .blue]
    static let maxWidth: CGFloat = 6_000
    /// Пространство содержимого шкалы: ручки обрезки меряют перетаскивание в нём. В своём (`.local`) жест
    /// уезжает вместе с ручкой, и перевод скачет около половины пути пальца — край не встаёт, куда тянули.
    static let space = "mashup.timeline"

    private var totalBeats: Double { max(MashupTimeline.lengthBeats(of: editor.project) + 32, 64) }

    /// Действующий масштаб: не мельче 3 pt на долю и не шире `maxWidth`.
    private var pointsPerBeat: CGFloat {
        min(requestedPointsPerBeat, max(3, Self.maxWidth / CGFloat(totalBeats)))
    }

    var body: some View {
        let project = editor.project
        let totalBeats = self.totalBeats
        let width = CGFloat(totalBeats) * pointsPerBeat
        ScrollView(.vertical) {
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 0) {
                    Color.clear.frame(height: Self.rulerHeight)
                    ForEach(Array(project.lanes.enumerated()), id: \.element.id) { index, lane in
                        MashupLaneHeader(editor: editor, lane: lane, color: Self.palette[index % Self.palette.count],
                                         onEdited: onEdited)
                            .frame(width: Self.headerWidth, height: Self.laneHeight)
                    }
                }
                .background(Color(white: 0.08))
                ScrollView(.horizontal) {
                    ZStack(alignment: .topLeading) {
                        VStack(alignment: .leading, spacing: 0) {
                            MashupRuler(beats: totalBeats, meter: project.meter, pointsPerBeat: pointsPerBeat)
                                .frame(width: width, height: Self.rulerHeight)
                                .contentShape(Rectangle())
                                .highPriorityGesture(scrubGesture(totalBeats: totalBeats))
                                .accessibilityElement()
                                .accessibilityLabel("Линейка тактов")
                                .accessibilityValue("такт \(Int(playheadBeats / Double(project.meter)) + 1)")
                                .accessibilityHint("Тап или ведите пальцем — курсор сюда")
                                .accessibilityAdjustableAction { direction in
                                    let bar = Double(project.meter)
                                    switch direction {
                                    case .increment: onSeek(min(totalBeats, playheadBeats + bar))
                                    case .decrement: onSeek(max(0, playheadBeats - bar))
                                    @unknown default: break
                                    }
                                }
                            ForEach(Array(project.lanes.enumerated()), id: \.element.id) { index, lane in
                                laneRow(lane, color: Self.palette[index % Self.palette.count], width: width)
                            }
                        }
                        Rectangle()
                            .fill(Color.white)
                            .frame(width: 1.5, height: Self.rulerHeight + Self.laneHeight * CGFloat(project.lanes.count))
                            .offset(x: CGFloat(playheadBeats) * pointsPerBeat)
                            .allowsHitTesting(false)
                    }
                    .coordinateSpace(.named(Self.space))
                }
            }
        }
        .simultaneousGesture(
            MagnifyGesture()
                .onChanged { value in
                    let base = zoomBase ?? pointsPerBeat
                    zoomBase = base
                    requestedPointsPerBeat = min(60, max(3, base * value.magnification))
                }
                .onEnded { _ in zoomBase = nil }
        )
    }

    private func laneRow(_ lane: MashupLane, color: Color, width: CGFloat) -> some View {
        let bpm = editor.project.bpm
        let laneEnd = lane.clips.map { MashupTimeline.endBeat($0, bpm: bpm) }.max() ?? 0
        return ZStack(alignment: .topLeading) {
            MashupBarLines(meter: editor.project.meter, pointsPerBeat: pointsPerBeat)
                .frame(width: width, height: Self.laneHeight)
                .contentShape(Rectangle())
                .onTapGesture { location in
                    editor.selectedClipID = nil
                    onSeek(Double(location.x / pointsPerBeat))
                }
            ForEach(Array(lane.clips.enumerated()), id: \.element.id) { index, clip in
                clipView(clip, lane: lane, index: index, color: color)
            }
            Button {
                onAddClip(lane)
            } label: {
                Image(systemName: "plus")
                    .font(.headline)
                    .frame(width: 44, height: 44)
                    .background(Color(white: 0.18), in: RoundedRectangle(cornerRadius: 8))
            }
            .offset(x: (lane.kind == .chain ? CGFloat(laneEnd) * pointsPerBeat : CGFloat(playheadBeats) * pointsPerBeat) + 6,
                    y: (Self.laneHeight - 44) / 2)
            .accessibilityLabel(lane.kind == .chain ? "Добавить кусок в цепочку" : "Добавить кусок в слой у плейхеда")
        }
        .frame(width: width, height: Self.laneHeight, alignment: .topLeading)
        .overlay(alignment: .bottom) { Divider() }
    }

    @ViewBuilder
    private func clipView(_ clip: MashupClip, lane: MashupLane, index: Int, color: Color) -> some View {
        let bpm = editor.project.bpm
        let selected = editor.selectedClipID == clip.id
        let baseX = CGFloat(clip.atBeat) * pointsPerBeat
        let baseWidth = max(8, CGFloat(MashupTimeline.lengthBeats(clip, bpm: bpm)) * pointsPerBeat)
        let current = drag?.clipID == clip.id ? drag : nil
        let x = baseX + (current.map { $0.kind == .move || $0.kind == .trimStart ? $0.dx : 0 } ?? 0)
        let w = baseWidth + (current.map { $0.kind == .trimEnd ? $0.dx : $0.kind == .trimStart ? -$0.dx : 0 } ?? 0)
        let overlap = index > 0 && lane.kind == .chain
            ? MashupTimeline.overlapBeats(incoming: clip, previous: lane.clips[index - 1], bpm: bpm) : 0
        MashupClipBlock(clip: clip, analysis: editor.analysis(for: clip), color: color, selected: selected,
                        overlapWidth: CGFloat(overlap) * pointsPerBeat, bpm: bpm)
            .frame(width: max(8, w), height: Self.laneHeight - 8)
            .offset(x: x, y: 4)
            .zIndex(selected ? 1 : 0)
            .onTapGesture { editor.selectedClipID = selected ? nil : clip.id }
            .highPriorityGesture(selected ? moveGesture(clip, lane: lane) : nil)
            .overlay(alignment: .topLeading) {
                if selected {
                    handle(clip, kind: .trimStart).offset(x: x - 11, y: 4)
                    handle(clip, kind: .trimEnd).offset(x: x + w - 11, y: 4)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(clip.sourceTitle), \(MashupClipText.summary(clip, bpm: bpm))")
            .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
            .accessibilityAction(named: "Раньше") { nudge(clip, lane: lane, by: -1) }
            .accessibilityAction(named: "Позже") { nudge(clip, lane: lane, by: 1) }
            .accessibilityAction(named: "Разрезать по курсору") {
                if editor.split(clip.id, atBeat: playheadBeats, snap: snap) != nil { onEdited() }
            }
    }

    private func handle(_ clip: MashupClip, kind: DragState.Kind) -> some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(Color.white)
            .frame(width: 6, height: Self.laneHeight - 24)
            .frame(width: 22, height: Self.laneHeight - 8)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.space))
                    .onChanged { value in drag = DragState(clipID: clip.id, kind: kind, dx: value.translation.width) }
                    .onEnded { value in
                        drag = nil
                        let beats = Double(value.translation.width / pointsPerBeat)
                        editor.trim(clip.id, edge: kind == .trimStart ? .start : .end, byBeats: beats, snap: snap)
                        onEdited()
                    }
            )
            .accessibilityLabel(kind == .trimStart ? "Начало клипа" : "Конец клипа")
    }

    private func moveGesture(_ clip: MashupClip, lane: MashupLane) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in drag = DragState(clipID: clip.id, kind: .move, dx: value.translation.width) }
            .onEnded { value in
                drag = nil
                let beats = Double(value.translation.width / pointsPerBeat)
                if lane.kind == .chain {
                    let bpm = editor.project.bpm
                    let center = clip.atBeat + MashupTimeline.lengthBeats(clip, bpm: bpm) / 2 + beats
                    let index = lane.clips.filter {
                        $0.id != clip.id && $0.atBeat + MashupTimeline.lengthBeats($0, bpm: bpm) / 2 < center
                    }.count
                    editor.moveClip(clip.id, to: index)
                } else {
                    editor.shiftClip(clip.id, byBeats: beats, snap: snap)
                }
                onEdited()
            }
    }

    /// Линейка: палец ведёт курсор (звук идёт где шёл), отпустили — перемотка сюда; тап — то же сразу.
    /// Произвольный момент, без прилипания: прилипание — у правок (разрез, обрезка).
    private func scrubGesture(totalBeats: Double) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in scrubBeats = beats(atX: value.location.x, total: totalBeats) }
            .onEnded { value in
                scrubBeats = nil
                onSeek(beats(atX: value.location.x, total: totalBeats))
            }
    }

    private func beats(atX x: CGFloat, total: Double) -> Double {
        min(total, max(0, Double(x / pointsPerBeat)))
    }

    /// VoiceOver: на место раньше/позже (цепочка) или на такт (слой).
    private func nudge(_ clip: MashupClip, lane: MashupLane, by step: Int) {
        if lane.kind == .chain, let index = lane.clips.firstIndex(where: { $0.id == clip.id }) {
            editor.moveClip(clip.id, to: index + step)
        } else {
            editor.shiftClip(clip.id, byBeats: Double(step * editor.project.meter), snap: .bar)
        }
        onEdited()
    }
}

/// Шапка дорожки: имя, M (без звука), S (соло), меню — удалить дорожку.
struct MashupLaneHeader: View {
    let editor: MashupEditor
    let lane: MashupLane
    let color: Color
    var onEdited: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(lane.name).font(.caption2.weight(.semibold)).lineLimit(1)
            }
            HStack(spacing: 6) {
                toggle("M", on: lane.mute, tint: .yellow) { editor.updateLane(lane.id) { $0.mute.toggle() } }
                    .accessibilityLabel(lane.mute ? "Включить звук дорожки" : "Без звука")
                toggle("S", on: lane.solo, tint: .green) { editor.updateLane(lane.id) { $0.solo.toggle() } }
                    .accessibilityLabel(lane.solo ? "Снять соло" : "Соло")
            }
        }
        .padding(6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contextMenu {
            Button("Удалить дорожку", role: .destructive) {
                editor.removeLane(lane.id)
                onEdited()
            }
        }
        .overlay(alignment: .bottom) { Divider() }
    }

    private func toggle(_ title: String, on: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button {
            action()
            onEdited()
        } label: {
            Text(title)
                .font(.caption.weight(.bold))
                .frame(width: 26, height: 26)
                .background(on ? tint.opacity(0.8) : Color(white: 0.2), in: RoundedRectangle(cornerRadius: 5))
                .foregroundStyle(on ? Color.black : Color.secondary)
        }
        .buttonStyle(.plain)
    }
}

/// Клип: цвет дорожки, волна энергии источника на отрезке, название, темп и тон; переход — штриховка входа.
struct MashupClipBlock: View {
    let clip: MashupClip
    let analysis: TrackAnalysis?
    let color: Color
    let selected: Bool
    let overlapWidth: CGFloat
    let bpm: Double

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 6).fill(color.opacity(selected ? 0.6 : 0.38))
            if let analysis {
                MashupWaveform(analysis: analysis, from: clip.inSeconds, to: clip.outSeconds)
                    .fill(Color.white.opacity(0.35))
                    .padding(.top, 26)
                    .padding(.bottom, 4)
            }
            if overlapWidth > 0 {
                LinearGradient(colors: [Color.black.opacity(0.45), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: overlapWidth)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                Image(systemName: MashupTransitionText.icon(clip.transition))
                    .font(.system(size: 9))
                    .foregroundStyle(.white)
                    .offset(x: 3, y: 26)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(clip.sourceTitle).font(.caption2.weight(.bold)).lineLimit(1)
                Text(chips).font(.system(size: 9)).lineLimit(1).foregroundStyle(.white.opacity(0.8))
            }
            .padding(.horizontal, 5)
            .padding(.top, 3)
            if selected {
                RoundedRectangle(cornerRadius: 6).stroke(Color.white, lineWidth: 2)
            }
        }
        .clipped()
    }

    private var chips: String {
        var parts = [MashupClipText.tempo(clip, bpm: bpm)]
        if clip.pitchSemitones != 0 { parts.append("тон \(MashupClipText.signed(clip.pitchSemitones))") }
        if let stems = clip.stems { parts.append(MashupClipText.stemsTitle(stems)) }
        return parts.joined(separator: " · ")
    }
}

/// Волна из энергии анализа (кадры по 20 мс, dBFS −60…0), симметрично от середины.
struct MashupWaveform: Shape {
    let analysis: TrackAnalysis
    let from: Double
    let to: Double

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard to > from, rect.width > 1 else { return path }
        let columns = Int(rect.width / 2)
        let mid = rect.midY
        for c in 0..<columns {
            let a = from + (to - from) * Double(c) / Double(columns)
            let b = from + (to - from) * Double(c + 1) / Double(columns)
            let db = analysis.meanEnergyDB(from: a, to: max(b, a + TrackAnalysis.energyFrameSeconds))
            let h = max(1, CGFloat((db + 60) / 60) * rect.height)
            path.addRect(CGRect(x: rect.minX + CGFloat(c) * 2, y: mid - h / 2, width: 1.2, height: h))
        }
        return path
    }
}

/// Линейка: номер такта у каждой сильной доли (при мелком масштабе — через такт).
struct MashupRuler: View {
    let beats: Double
    let meter: Int
    let pointsPerBeat: CGFloat

    var body: some View {
        Canvas { context, size in
            let barWidth = CGFloat(meter) * pointsPerBeat
            let every = barWidth < 24 ? (barWidth < 12 ? 4 : 2) : 1
            var bar = 0
            while CGFloat(bar) * barWidth < size.width {
                let x = CGFloat(bar) * barWidth
                context.fill(Path(CGRect(x: x, y: size.height - 8, width: 1, height: 8)), with: .color(.secondary))
                if bar % every == 0 {
                    context.draw(Text("\(bar + 1)").font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary),
                                 at: CGPoint(x: x + 3, y: 2), anchor: .topLeading)
                }
                bar += 1
            }
        }
        .background(Color(white: 0.1))
    }
}

/// Сетка дорожки: линии тактов, ярче — каждые 4 такта.
struct MashupBarLines: View {
    let meter: Int
    let pointsPerBeat: CGFloat

    var body: some View {
        Canvas { context, size in
            let barWidth = CGFloat(meter) * pointsPerBeat
            var bar = 0
            while CGFloat(bar) * barWidth < size.width {
                let x = CGFloat(bar) * barWidth
                let opacity = bar % 4 == 0 ? 0.18 : 0.07
                context.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(.white.opacity(opacity)))
                bar += 1
            }
        }
    }
}
