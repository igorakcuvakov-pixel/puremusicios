import Core
import Foundation
import Library

/// Стили проекта миксапа (план 24): на весь миксап (мастер), на дорожку и на клип. Стиль клипа — свой, иначе дорожки.
public struct MashupStyles: Codable, Equatable, Sendable {
    public var project: StyleSetting?
    public var lanes: [String: StyleSetting]
    public var clips: [String: StyleSetting]
    /// Сетка мастера вместо тактов проекта (версия трека — сильные доли анализа). Не сохраняется.
    public var grid: StyleGrid?

    public init(project: StyleSetting? = nil, lanes: [String: StyleSetting] = [:], clips: [String: StyleSetting] = [:],
                grid: StyleGrid? = nil) {
        self.project = project
        self.lanes = lanes
        self.clips = clips
        self.grid = grid
    }

    public static let none = MashupStyles()

    public var isEmpty: Bool { project == nil && lanes.isEmpty && clips.isEmpty }

    /// Стиль, «запекаемый» в клип: свой, иначе дорожки. Стемовые пресеты — отдельное измерение (`stemStyle`):
    /// «Минус» на дорожке и Nightcore на клипе звучат вместе.
    public func clipStyle(_ clipID: String, lane laneID: String) -> StyleSetting? {
        [clips[clipID], lanes[laneID]].compactMap { $0 }.first { !$0.preset.needsStems }
    }

    /// Стемовый пресет клипа («Минус», «Акапелла»): свой, иначе дорожки, иначе всего миксапа — в мастере стемов нет,
    /// поэтому стиль всего миксапа тоже ложится в каждый клип.
    public func stemStyle(_ clipID: String, lane laneID: String) -> StyleSetting? {
        [clips[clipID], lanes[laneID], project].compactMap { $0 }.first { $0.preset.needsStems }
    }

    /// Клипы, которым нужны стемы (по стемовому пресету), — по одному на версию файла: что разделить до превью и рендера.
    public func stemsNeeded(in project: MashupProject) -> [MashupClip] {
        var seen: Set<String> = []
        var result: [MashupClip] = []
        for lane in project.lanes {
            for clip in lane.clips where stemStyle(clip.id, lane: lane.id) != nil {
                if seen.insert(clip.sourceFileVersionID).inserted { result.append(clip) }
            }
        }
        return result
    }

    /// Без записей о клипах и дорожках, которых в проекте больше нет.
    public func pruned(to project: MashupProject) -> MashupStyles {
        let laneIDs = Set(project.lanes.map(\.id))
        let clipIDs = Set(project.lanes.flatMap(\.clips).map(\.id))
        return MashupStyles(project: self.project, lanes: lanes.filter { laneIDs.contains($0.key) },
                            clips: clips.filter { clipIDs.contains($0.key) }, grid: grid)
    }

    /// Параметры мастера; nil — стиля на весь миксап нет.
    public var projectParams: StyleParams? { project?.params }

    private enum CodingKeys: String, CodingKey { case project, lanes, clips }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        project = try c.decodeIfPresent(StyleSetting.self, forKey: .project)
        lanes = try c.decodeIfPresent([String: StyleSetting].self, forKey: .lanes) ?? [:]
        clips = try c.decodeIfPresent([String: StyleSetting].self, forKey: .clips) ?? [:]
    }
}

/// Стили проектов на диске — без миграции базы: `Application Support/MashupStyles/<id проекта>.json`.
/// Пустые стили — файла нет.
public struct MashupStyleStore: Sendable {
    public let directory: URL

    public init(paths: StoragePaths) {
        directory = paths.applicationSupport.appending(path: "MashupStyles", directoryHint: .isDirectory)
    }

    func url(_ projectID: String) -> URL { directory.appending(path: "\(projectID).json") }

    /// Стили проекта; файла нет или он не читается — без стилей.
    public func styles(projectID: String) -> MashupStyles {
        guard let data = try? Data(contentsOf: url(projectID)),
              let styles = try? JSONDecoder().decode(MashupStyles.self, from: data) else { return .none }
        return styles
    }

    public func save(_ styles: MashupStyles, projectID: String) throws {
        let fm = FileManager.default
        if styles.isEmpty {
            try? fm.removeItem(at: url(projectID))
            return
        }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(styles).write(to: url(projectID), options: .atomic)
    }

    public func delete(projectID: String) {
        try? FileManager.default.removeItem(at: url(projectID))
    }
}
