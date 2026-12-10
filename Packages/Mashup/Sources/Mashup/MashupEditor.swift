import Analysis
import Foundation
import Library
import Observation

/// Трек библиотеки, из которого берут кусок.
public struct MashupSourceTrack: Equatable, Sendable {
    public var trackID: String
    public var fileVersionID: String
    public var title: String
    public var artist: String?

    public init(trackID: String, fileVersionID: String, title: String, artist: String?) {
        self.trackID = trackID
        self.fileVersionID = fileVersionID
        self.title = title
        self.artist = artist
    }
}

/// Где действует стиль (план 24): весь миксап (мастер), дорожка (каждый её клип) или клип.
public enum StyleScope: Equatable, Hashable, Sendable {
    case project
    case lane(String)
    case clip(String)
}

/// Правка проекта миксапа: каждое действие — новый снимок (отмена/повтор), раскладка и сохранение после.
/// Анализы источников (`analyses`) экран подгружает сам; правки, которым нужна сетка, без неё работают
/// по секундам. Стили (план 24) — в том же снимке: отмена возвращает и их.
@MainActor @Observable
public final class MashupEditor {
    public private(set) var project: MashupProject
    public private(set) var styles: MashupStyles
    public var selectedClipID: String?
    /// Анализы источников по id версии файла.
    public var analyses: [String: TrackAnalysis] = [:]
    public private(set) var canUndo = false
    public private(set) var canRedo = false

    struct Snapshot {
        var project: MashupProject
        var styles: MashupStyles
    }

    @ObservationIgnored private var undoStack: [Snapshot] = []
    @ObservationIgnored private var redoStack: [Snapshot] = []
    @ObservationIgnored private let save: @MainActor (MashupProject) -> Void
    @ObservationIgnored private let saveStyles: @MainActor (MashupStyles) -> Void
    static let historyLimit = 50

    public init(project: MashupProject, styles: MashupStyles = .none,
                save: @escaping @MainActor (MashupProject) -> Void = { _ in },
                saveStyles: @escaping @MainActor (MashupStyles) -> Void = { _ in }) {
        self.project = MashupTimeline.layout(project)
        self.styles = styles.pruned(to: project)
        self.save = save
        self.saveStyles = saveStyles
    }

    // MARK: - Чтение

    public var lengthBeats: Double { MashupTimeline.lengthBeats(of: project) }
    public var lengthSeconds: Double { MashupTimeline.lengthSeconds(of: project) }
    public var isEmpty: Bool { project.lanes.allSatisfy(\.clips.isEmpty) }

    public var selectedClip: MashupClip? {
        guard let id = selectedClipID else { return nil }
        return clip(id)
    }

    public func clip(_ id: String) -> MashupClip? {
        project.lanes.lazy.flatMap(\.clips).first { $0.id == id }
    }

    public func lane(ofClip id: String) -> MashupLane? {
        project.lanes.first { $0.clips.contains { $0.id == id } }
    }

    public func analysis(for clip: MashupClip) -> TrackAnalysis? { analyses[clip.sourceFileVersionID] }

    /// Последний клип первой цепочки — от него «Что дальше».
    public var chainTail: MashupClip? { project.lanes.first { $0.kind == .chain }?.clips.last }

    // MARK: - Правки

    /// Применить правку: снимок для отмены → правка → раскладка → сохранение.
    public func edit(_ change: (inout MashupProject) -> Void) {
        var next = project
        change(&next)
        next = MashupTimeline.layout(next)
        guard next != project else { return }
        next.updatedAt = .now
        commit(next, styles.pruned(to: next))
    }

    private func commit(_ nextProject: MashupProject, _ nextStyles: MashupStyles) {
        undoStack.append(Snapshot(project: project, styles: styles))
        if undoStack.count > Self.historyLimit { undoStack.removeFirst() }
        redoStack.removeAll()
        apply(Snapshot(project: nextProject, styles: nextStyles))
    }

    private func apply(_ snapshot: Snapshot) {
        let projectChanged = snapshot.project != project
        let stylesChanged = snapshot.styles != styles
        project = snapshot.project
        styles = snapshot.styles
        if let id = selectedClipID, clip(id) == nil { selectedClipID = nil }
        syncHistoryFlags()
        if projectChanged { save(project) }
        if stylesChanged { saveStyles(styles) }
    }

    public func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(Snapshot(project: project, styles: styles))
        apply(previous)
    }

    public func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(Snapshot(project: project, styles: styles))
        apply(next)
    }

    // MARK: - Стили (план 24)

    /// Стиль области; у клипа — свой (стиль дорожки показывает `inheritedStyle`).
    public func style(for scope: StyleScope) -> StyleSetting? {
        switch scope {
        case .project: styles.project
        case .lane(let id): styles.lanes[id]
        case .clip(let id): styles.clips[id]
        }
    }

    /// Стиль, который клип берёт у своей дорожки (своего нет).
    public func inheritedStyle(clipID: String) -> StyleSetting? {
        guard styles.clips[clipID] == nil, let lane = lane(ofClip: clipID) else { return nil }
        return styles.lanes[lane.id]
    }

    /// Поставить или снять (nil) стиль области — одна правка в истории.
    public func setStyle(_ setting: StyleSetting?, for scope: StyleScope) {
        var next = styles
        switch scope {
        case .project: next.project = setting
        case .lane(let id): next.lanes[id] = setting
        case .clip(let id): next.clips[id] = setting
        }
        next = next.pruned(to: project)
        guard next != styles else { return }
        commit(project, next)
    }

    private func syncHistoryFlags() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
    }

    public func rename(_ title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        edit { $0.title = trimmed }
    }

    /// Темп проекта (40–220 BPM). Авто-клипы подгоняются, позиции в долях остаются.
    public func setBPM(_ bpm: Double) {
        let value = min(220, max(40, (bpm * 2).rounded() / 2))
        edit { $0.bpm = value }
    }

    /// Добавить кусок трека. Без дорожки — в первую цепочку (нет — создаётся). Первый клип проекта задаёт темп.
    /// В цепочке клип встаёт в конец с советованным переходом; в слое — на такт `atBeat`.
    @discardableResult
    public func addClip(_ source: MashupSourceTrack, analysis: TrackAnalysis?, region: MashupRegion,
                        laneID: String? = nil, atBeat: Double = 0, pitchSemitones: Int = 0) -> String {
        if let analysis { analyses[source.fileVersionID] = analysis }
        var clip = MashupClip(sourceTrackID: source.trackID, sourceFileVersionID: source.fileVersionID,
                              sourceTitle: source.title, sourceArtist: source.artist,
                              inSeconds: max(0, region.startSeconds),
                              outSeconds: min(region.endSeconds, analysis?.durationSeconds ?? region.endSeconds),
                              atBeat: atBeat, sourceBPM: analysis?.grid?.bpm, pitchSemitones: pitchSemitones)
        let id = clip.id
        edit { project in
            if project.lanes.allSatisfy(\.clips.isEmpty) {
                project.bpm = MashupTimeline.initialBPM(analysis?.grid?.bpm)
            }
            var index = laneID.flatMap { id in project.lanes.firstIndex { $0.id == id } }
            if index == nil {
                index = project.lanes.firstIndex { $0.kind == .chain }
                if index == nil {
                    project.lanes.insert(MashupLane(kind: .chain, name: "Цепочка"), at: 0)
                    index = 0
                }
            }
            guard let l = index else { return }
            clip.rate = MashupTimeline.autoRate(sourceBPM: clip.sourceBPM, projectBPM: project.bpm)
            if project.lanes[l].kind == .chain, let previous = project.lanes[l].clips.last {
                let advice = MashupMatcher.adviseTransition(previous: previous, previousAnalysis: analyses[previous.sourceFileVersionID],
                                                            incoming: clip, incomingAnalysis: analysis,
                                                            projectBPM: project.bpm)
                clip.transition = advice.kind
                clip.transitionBeats = advice.beats
            }
            project.lanes[l].clips.append(clip)
        }
        selectedClipID = id
        return id
    }

    public func removeClip(_ id: String) {
        edit { project in
            for l in project.lanes.indices { project.lanes[l].clips.removeAll { $0.id == id } }
        }
        if selectedClipID == id { selectedClipID = nil }
    }

    /// Дублировать клип: в цепочке — следом, в слое — сразу после него. Стиль клипа копируется.
    public func duplicateClip(_ id: String) {
        let copyID = UUID().uuidString.lowercased()
        var next = project
        for l in next.lanes.indices {
            guard let c = next.lanes[l].clips.firstIndex(where: { $0.id == id }) else { continue }
            var copy = next.lanes[l].clips[c]
            copy.id = copyID
            copy.atBeat = MashupTimeline.endBeat(copy, bpm: next.bpm)
            next.lanes[l].clips.insert(copy, at: c + 1)
        }
        next = MashupTimeline.layout(next)
        guard next != project else { return }
        next.updatedAt = .now
        var nextStyles = styles
        if let style = styles.clips[id] { nextStyles.clips[copyID] = style }
        commit(next, nextStyles.pruned(to: next))
    }

    /// Переставить клип цепочки на место `index` (0…count−1).
    public func moveClip(_ id: String, to index: Int) {
        edit { project in
            for l in project.lanes.indices where project.lanes[l].kind == .chain {
                guard let from = project.lanes[l].clips.firstIndex(where: { $0.id == id }) else { continue }
                let clip = project.lanes[l].clips.remove(at: from)
                let to = max(0, min(index, project.lanes[l].clips.count))
                project.lanes[l].clips.insert(clip, at: to)
                if to == 0 { project.lanes[l].clips[0].atBeat = 0 }
            }
        }
    }

    /// Сдвинуть клип слоя на `beats` долей (прилипание: такт / доля / без), не раньше начала.
    public func shiftClip(_ id: String, byBeats beats: Double, snap: MashupSnap) {
        edit { project in
            for l in project.lanes.indices where project.lanes[l].kind == .layer {
                guard let c = project.lanes[l].clips.firstIndex(where: { $0.id == id }) else { continue }
                var at = project.lanes[l].clips[c].atBeat + beats
                switch snap {
                case .bar: at = (at / Double(project.meter)).rounded() * Double(project.meter)
                case .beat: at = at.rounded()
                case .off: break
                }
                project.lanes[l].clips[c].atBeat = max(0, at)
            }
        }
    }

    public enum Edge: Sendable { case start, end }

    /// Обрезать край клипа на `beats` долей проекта (+ — вправо). Край прилипает к сетке источника;
    /// клип не короче доли и не выходит за трек. В слое начало клипа остаётся под тем же звуком.
    public func trim(_ id: String, edge: Edge, byBeats beats: Double, snap: MashupSnap) {
        guard let clip = clip(id) else { return }
        let analysis = analysis(for: clip)
        let grid = analysis?.grid
        let duration = analysis?.durationSeconds ?? .greatestFiniteMagnitude
        let sourceBeat = 60 / (clip.sourceBPM ?? project.bpm)
        let delta = beats * 60 / project.bpm * clip.rate
        edit { project in
            for l in project.lanes.indices {
                guard let c = project.lanes[l].clips.firstIndex(where: { $0.id == id }) else { continue }
                var item = project.lanes[l].clips[c]
                switch edge {
                case .start:
                    var t = snap.snap(item.inSeconds + delta, grid: grid)
                    t = max(0, min(t, item.outSeconds - sourceBeat))
                    if project.lanes[l].kind == .layer {
                        item.atBeat += (t - item.inSeconds) / item.rate * project.bpm / 60
                    }
                    item.inSeconds = t
                case .end:
                    var t = snap.snap(item.outSeconds + delta, grid: grid)
                    t = min(duration, max(t, item.inSeconds + sourceBeat))
                    item.outSeconds = t
                }
                project.lanes[l].clips[c] = item
            }
        }
    }

    /// Где разрезать клип `id` курсором на доле проекта `beat`: время источника, прилипшее к сетке источника
    /// (как обрезка). nil — курсор не внутри клипа или одна из частей вышла бы короче доли источника.
    public func splitPoint(_ id: String, atBeat beat: Double, snap: MashupSnap) -> Double? {
        guard let clip = clip(id) else { return nil }
        let bpm = project.bpm
        guard beat > clip.atBeat, beat < MashupTimeline.endBeat(clip, bpm: bpm) else { return nil }
        let raw = clip.inSeconds + (beat - clip.atBeat) * 60 / bpm * clip.rate
        let t = snap.snap(raw, grid: analysis(for: clip)?.grid)
        let sourceBeat = 60 / (clip.sourceBPM ?? bpm)
        guard t >= clip.inSeconds + sourceBeat - 1e-9, t <= clip.outSeconds - sourceBeat + 1e-9 else { return nil }
        return t
    }

    /// Разрезать клип по курсору (`splitPoint`): левая часть — тот же клип до точки, правая — новый клип с точки,
    /// встык (срез, без фейда на стыке); фейд-ин остаётся слева, фейд-аут уходит направо, стиль клипа — обеим.
    /// Выделяется правая часть: её удобно заменить другим треком или удалить. nil — резать негде.
    @discardableResult
    public func split(_ id: String, atBeat beat: Double, snap: MashupSnap) -> String? {
        guard let t = splitPoint(id, atBeat: beat, snap: snap) else { return nil }
        let rightID = UUID().uuidString.lowercased()
        var next = project
        for l in next.lanes.indices {
            guard let c = next.lanes[l].clips.firstIndex(where: { $0.id == id }) else { continue }
            var left = next.lanes[l].clips[c]
            var right = left
            left.outSeconds = t
            left.fadeOutBeats = 0
            right.id = rightID
            right.inSeconds = t
            right.atBeat = MashupTimeline.endBeat(left, bpm: next.bpm)
            right.fadeInBeats = 0
            right.transition = .cut
            right.transitionBeats = 0
            next.lanes[l].clips[c] = left
            next.lanes[l].clips.insert(right, at: c + 1)
        }
        next = MashupTimeline.layout(next)
        guard next != project else { return nil }
        next.updatedAt = .now
        var nextStyles = styles
        if let style = styles.clips[id] { nextStyles.clips[rightID] = style }
        commit(next, nextStyles.pruned(to: next))
        selectedClipID = rightID
        return rightID
    }

    /// Заменить трек клипа куском другого трека: место в цепочке (или такт в слое), гейн, фейды и переход
    /// остаются; темп — авто под проект, тон 0, весь трек вместо стемов (стемы — свои у каждого трека).
    public func replaceSource(_ id: String, with source: MashupSourceTrack, analysis: TrackAnalysis?,
                              region: MashupRegion) {
        if let analysis { analyses[source.fileVersionID] = analysis }
        edit { project in
            for l in project.lanes.indices {
                guard let c = project.lanes[l].clips.firstIndex(where: { $0.id == id }) else { continue }
                var clip = project.lanes[l].clips[c]
                clip.sourceTrackID = source.trackID
                clip.sourceFileVersionID = source.fileVersionID
                clip.sourceTitle = source.title
                clip.sourceArtist = source.artist
                clip.inSeconds = max(0, region.startSeconds)
                clip.outSeconds = min(region.endSeconds, analysis?.durationSeconds ?? region.endSeconds)
                clip.sourceBPM = analysis?.grid?.bpm
                clip.rateAuto = true
                clip.rate = MashupTimeline.autoRate(sourceBPM: clip.sourceBPM, projectBPM: project.bpm)
                clip.pitchSemitones = 0
                clip.stems = nil
                project.lanes[l].clips[c] = clip
            }
        }
        selectedClipID = id
    }

    /// Любая правка полей клипа (гейн, фейды, переход, тон, скорость, стемы).
    public func updateClip(_ id: String, _ change: (inout MashupClip) -> Void) {
        edit { project in
            for l in project.lanes.indices {
                guard let c = project.lanes[l].clips.firstIndex(where: { $0.id == id }) else { continue }
                change(&project.lanes[l].clips[c])
            }
        }
    }

    /// Ручная скорость в пределах ±16 % или назад к авто.
    public func setRate(_ id: String, rate: Double?) {
        updateClip(id) { clip in
            if let rate {
                clip.rateAuto = false
                clip.rate = min(1 + MashupConstants.manualTempoLimit, max(1 - MashupConstants.manualTempoLimit, rate))
            } else {
                clip.rateAuto = true
            }
        }
    }

    public func setPitch(_ id: String, semitones: Int) {
        let limit = MashupConstants.manualPitchLimit
        updateClip(id) { $0.pitchSemitones = max(-limit, min(limit, semitones)) }
    }

    public func addLane(_ kind: MashupLane.Kind) {
        guard project.lanes.count < MashupConstants.maxLanes else { return }
        edit { project in
            let number = project.lanes.filter { $0.kind == kind }.count + 1
            let name = kind == .chain ? "Цепочка \(number)" : "Слой \(number)"
            project.lanes.append(MashupLane(kind: kind, name: name))
        }
    }

    public func removeLane(_ id: String) {
        edit { $0.lanes.removeAll { $0.id == id } }
        if let selected = selectedClipID, clip(selected) == nil { selectedClipID = nil }
    }

    public func updateLane(_ id: String, _ change: (inout MashupLane) -> Void) {
        edit { project in
            guard let l = project.lanes.firstIndex(where: { $0.id == id }) else { return }
            change(&project.lanes[l])
        }
    }

    /// Взять подсказку «Что дальше»: кусок в конец цепочки с подгонкой тона.
    @discardableResult
    public func take(_ suggestion: MashupSuggestion, analysis: TrackAnalysis) -> String {
        addClip(MashupSourceTrack(trackID: suggestion.trackID, fileVersionID: suggestion.fileVersionID,
                                  title: suggestion.title, artist: suggestion.artist),
                analysis: analysis, region: suggestion.region, pitchSemitones: suggestion.pitchSemitones)
    }
}
