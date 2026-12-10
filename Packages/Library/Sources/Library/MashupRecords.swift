import Foundation
import GRDB
import Core

/// Проект миксапа (v5): дорожки → клипы. Позиции клипов — в долях проекта: смена темпа оставляет клипы на тактах.
public struct MashupProject: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var bpm: Double
    public var meter: Int
    public var masterGainDB: Double
    public var renderCount: Int
    public var lastRenderTrackID: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var lanes: [MashupLane]

    public init(id: String = UUID().uuidString.lowercased(), title: String, bpm: Double, meter: Int = 4,
                masterGainDB: Double = 0, renderCount: Int = 0, lastRenderTrackID: String? = nil,
                createdAt: Date = .now, updatedAt: Date = .now, lanes: [MashupLane] = []) {
        self.id = id
        self.title = title
        self.bpm = bpm
        self.meter = meter
        self.masterGainDB = masterGainDB
        self.renderCount = renderCount
        self.lastRenderTrackID = lastRenderTrackID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lanes = lanes
    }
}

public struct MashupLane: Equatable, Sendable, Identifiable {
    public enum Kind: String, Sendable {
        /// Цепочка: клипы идут друг за другом, вход каждого — переход из предыдущего.
        case chain
        /// Слой: клипы стоят где поставлены и звучат вместе с цепочкой.
        case layer
    }

    public var id: String
    public var kind: Kind
    public var name: String
    public var gainDB: Double
    public var mute: Bool
    public var solo: Bool
    public var clips: [MashupClip]

    public init(id: String = UUID().uuidString.lowercased(), kind: Kind, name: String, gainDB: Double = 0,
                mute: Bool = false, solo: Bool = false, clips: [MashupClip] = []) {
        self.id = id
        self.kind = kind
        self.name = name
        self.gainDB = gainDB
        self.mute = mute
        self.solo = solo
        self.clips = clips
    }
}

/// Кусок трека библиотеки на дорожке.
public struct MashupClip: Equatable, Sendable, Identifiable {
    /// Как клип входит после предыдущего в цепочке.
    public enum Transition: String, Sendable, CaseIterable {
        /// Срез на сильной доле (анти-щелчок 20 мс).
        case cut
        /// Кроссфейд с равной мощностью на `transitionBeats`.
        case crossfade
        /// Кроссфейд с фильтром: уходящий — ФНЧ 20 кГц → 300 Гц, входящий — ФВЧ 300 → 20 Гц.
        case filter
        /// Обмен баса: верха — кроссфейд с равной мощностью на всё окно, низы (ниже 150 Гц) передаются за 1 долю
        /// на средней сильной доле окна.
        case bassSwap
        /// Эхо: уходящий срезается в начале окна, хвост его последней доли повторяется (1 доля, обратная связь
        /// 0,55, ФВЧ 200 Гц в петле) до конца окна; входящий — сразу в полный уровень.
        case echo
    }

    public var id: String
    public var sourceTrackID: String
    public var sourceFileVersionID: String
    public var sourceTitle: String
    public var sourceArtist: String?
    /// Отрезок источника, с.
    public var inSeconds: Double
    public var outSeconds: Double
    /// Начало клипа в долях проекта (0 = такт 1, доля 1).
    public var atBeat: Double
    public var gainDB: Double
    public var fadeInBeats: Double
    public var fadeOutBeats: Double
    /// Стемы источника; nil — весь трек.
    public var stems: [String]?
    /// Темп источника (с правками пользователя); nil — у источника нет сетки.
    public var sourceBPM: Double?
    /// Скорость: кадры источника на кадр проекта (темп проекта / темп источника). Высота тона не меняется.
    public var rate: Double
    /// Скорость подгоняется под темп проекта сама.
    public var rateAuto: Bool
    /// Сдвиг тона, полутоны.
    public var pitchSemitones: Int
    public var transition: Transition
    /// Длина перехода в долях (перекрытие с предыдущим клипом цепочки).
    public var transitionBeats: Double

    public init(id: String = UUID().uuidString.lowercased(), sourceTrackID: String, sourceFileVersionID: String,
                sourceTitle: String, sourceArtist: String?, inSeconds: Double, outSeconds: Double, atBeat: Double,
                gainDB: Double = 0, fadeInBeats: Double = 0, fadeOutBeats: Double = 0, stems: [String]? = nil,
                sourceBPM: Double?, rate: Double = 1, rateAuto: Bool = true, pitchSemitones: Int = 0,
                transition: Transition = .cut, transitionBeats: Double = 0) {
        self.id = id
        self.sourceTrackID = sourceTrackID
        self.sourceFileVersionID = sourceFileVersionID
        self.sourceTitle = sourceTitle
        self.sourceArtist = sourceArtist
        self.inSeconds = inSeconds
        self.outSeconds = outSeconds
        self.atBeat = atBeat
        self.gainDB = gainDB
        self.fadeInBeats = fadeInBeats
        self.fadeOutBeats = fadeOutBeats
        self.stems = stems
        self.sourceBPM = sourceBPM
        self.rate = rate
        self.rateAuto = rateAuto
        self.pitchSemitones = pitchSemitones
        self.transition = transition
        self.transitionBeats = transitionBeats
    }
}

/// Строка списка проектов.
public struct MashupProjectSummary: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var bpm: Double
    public var laneCount: Int
    public var clipCount: Int
    /// Длина проекта в долях (конец последнего клипа).
    public var lengthBeats: Double
    public var renderCount: Int
    public var lastRenderTrackID: String?
    public var updatedAt: Date

    public var lengthSeconds: Double { bpm > 0 ? lengthBeats * 60 / bpm : 0 }
}

/// Источник трека-миксапа (`mashup_source`): что из чего склеено, для «Информации о треке».
public struct MashupSourceRecord: Equatable, Sendable {
    public var sourceTrackID: String
    public var sourceTitle: String
    public var sourceArtist: String?
    /// 'mix' | 'vocals' | 'drums+bass+other' …
    public var role: String
    public var fromSeconds: Double
    public var toSeconds: Double

    public init(sourceTrackID: String, sourceTitle: String, sourceArtist: String?, role: String, fromSeconds: Double,
                toSeconds: Double) {
        self.sourceTrackID = sourceTrackID
        self.sourceTitle = sourceTitle
        self.sourceArtist = sourceArtist
        self.role = role
        self.fromSeconds = fromSeconds
        self.toSeconds = toSeconds
    }
}

extension LibraryStore {
    /// Проекты миксапов, последние правленые сверху.
    public func mashupProjects() throws -> [MashupProjectSummary] {
        try db.read { db in try Self.fetchMashupSummaries(db) }
    }

    /// Поток списков проектов: сразу текущий, потом после каждой транзакции, которая его меняет.
    public func observeMashupProjects() -> AsyncThrowingStream<[MashupProjectSummary], Error> {
        let db = self.db
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let observation = ValueObservation.tracking { db in try LibraryStore.fetchMashupSummaries(db) }
                    for try await list in observation.values(in: db) {
                        continuation.yield(list)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Проект целиком; nil — удалён.
    public func mashupProject(id: String) throws -> MashupProject? {
        try db.read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM mashup_project WHERE id = ?", arguments: [id]) else {
                return nil
            }
            var clipsByLane: [String: [MashupClip]] = [:]
            for clip in try Row.fetchAll(db, sql: """
                SELECT c.* FROM mashup_clip c JOIN mashup_lane l ON l.id = c.lane_id
                WHERE l.project_id = ? ORDER BY c.position
                """, arguments: [id]) {
                let transition = MashupClip.Transition(rawValue: clip["transition_kind"]) ?? .cut
                let stems: String? = clip["stems"]
                clipsByLane[clip["lane_id"], default: []].append(MashupClip(
                    id: clip["id"], sourceTrackID: clip["source_track_id"],
                    sourceFileVersionID: clip["source_file_version_id"], sourceTitle: clip["source_title"],
                    sourceArtist: clip["source_artist"], inSeconds: clip["in_s"], outSeconds: clip["out_s"],
                    atBeat: clip["at_beat"], gainDB: clip["gain_db"], fadeInBeats: clip["fade_in_beats"],
                    fadeOutBeats: clip["fade_out_beats"],
                    stems: stems.map { $0.split(separator: ",").map(String.init) },
                    sourceBPM: clip["source_bpm"], rate: clip["rate"], rateAuto: clip["rate_auto"] as Bool,
                    pitchSemitones: clip["pitch_semitones"], transition: transition,
                    transitionBeats: clip["transition_beats"]))
            }
            let lanes = try Row.fetchAll(db, sql: "SELECT * FROM mashup_lane WHERE project_id = ? ORDER BY position",
                                         arguments: [id]).map { lane in
                MashupLane(id: lane["id"], kind: MashupLane.Kind(rawValue: lane["kind"]) ?? .layer, name: lane["name"],
                           gainDB: lane["gain_db"], mute: lane["mute"] as Bool, solo: lane["solo"] as Bool,
                           clips: clipsByLane[lane["id"]] ?? [])
            }
            return MashupProject(id: row["id"], title: row["title"], bpm: row["bpm"], meter: row["meter"],
                                 masterGainDB: row["master_gain_db"], renderCount: row["render_count"],
                                 lastRenderTrackID: row["last_render_track_id"],
                                 createdAt: Self.date(row["created_at"]), updatedAt: Self.date(row["updated_at"]),
                                 lanes: lanes)
        }
    }

    /// Записать проект целиком одной транзакцией: проект, дорожки и клипы заменяются.
    public func saveMashupProject(_ project: MashupProject) throws {
        try db.write { db in
            try db.execute(sql: """
                INSERT INTO mashup_project (id, title, bpm, meter, master_gain_db, render_count, last_render_track_id,
                  created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET title = excluded.title, bpm = excluded.bpm, meter = excluded.meter,
                  master_gain_db = excluded.master_gain_db, render_count = excluded.render_count,
                  last_render_track_id = excluded.last_render_track_id, updated_at = excluded.updated_at
                """, arguments: [project.id, project.title, project.bpm, project.meter, project.masterGainDB,
                                 project.renderCount, project.lastRenderTrackID, Self.likeStamp(project.createdAt),
                                 Self.likeStamp(project.updatedAt)])
            try db.execute(sql: "DELETE FROM mashup_lane WHERE project_id = ?", arguments: [project.id])
            for (lanePosition, lane) in project.lanes.enumerated() {
                try db.execute(sql: """
                    INSERT INTO mashup_lane (id, project_id, position, kind, name, gain_db, mute, solo)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [lane.id, project.id, lanePosition, lane.kind.rawValue, lane.name, lane.gainDB,
                                     lane.mute, lane.solo])
                for (clipPosition, clip) in lane.clips.enumerated() {
                    try db.execute(sql: """
                        INSERT INTO mashup_clip (id, lane_id, position, source_track_id, source_file_version_id,
                          source_title, source_artist, in_s, out_s, at_beat, gain_db, fade_in_beats, fade_out_beats,
                          stems, source_bpm, rate, rate_auto, pitch_semitones, transition_kind, transition_beats)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """, arguments: [clip.id, lane.id, clipPosition, clip.sourceTrackID, clip.sourceFileVersionID,
                                         clip.sourceTitle, clip.sourceArtist, clip.inSeconds, clip.outSeconds,
                                         clip.atBeat, clip.gainDB, clip.fadeInBeats, clip.fadeOutBeats,
                                         clip.stems?.joined(separator: ","), clip.sourceBPM, clip.rate, clip.rateAuto,
                                         clip.pitchSemitones, clip.transition.rawValue, clip.transitionBeats])
                }
            }
        }
    }

    /// Удалить проект (дорожки и клипы — каскадом). Треки-рендеры остаются в библиотеке.
    public func deleteMashupProject(id: String) throws {
        try db.write { db in
            try db.execute(sql: "DELETE FROM mashup_project WHERE id = ?", arguments: [id])
        }
    }

    /// После рендера: источники нового трека и счётчик рендеров проекта — одной транзакцией.
    public func recordMashupRender(projectID: String, trackID: String, sources: [MashupSourceRecord]) throws {
        try db.write { db in
            for s in sources {
                try db.execute(sql: """
                    INSERT OR REPLACE INTO mashup_source (track_id, source_track_id, source_title, source_artist, role,
                      from_s, to_s)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [trackID, s.sourceTrackID, s.sourceTitle, s.sourceArtist, s.role, s.fromSeconds,
                                     s.toSeconds])
            }
            try db.execute(sql: """
                UPDATE mashup_project SET render_count = render_count + 1, last_render_track_id = ? WHERE id = ?
                """, arguments: [trackID, projectID])
        }
    }

    /// Из чего склеен трек-миксап; пусто — не миксап.
    public func mashupSources(trackID: String) throws -> [MashupSourceRecord] {
        try db.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM mashup_source WHERE track_id = ? ORDER BY from_s",
                             arguments: [trackID]).map { row in
                MashupSourceRecord(sourceTrackID: row["source_track_id"], sourceTitle: row["source_title"],
                                   sourceArtist: row["source_artist"], role: row["role"], fromSeconds: row["from_s"],
                                   toSeconds: row["to_s"])
            }
        }
    }

    static func fetchMashupSummaries(_ db: Database) throws -> [MashupProjectSummary] {
        try Row.fetchAll(db, sql: """
            SELECT p.id, p.title, p.bpm, p.render_count, p.last_render_track_id, p.updated_at,
                   (SELECT COUNT(*) FROM mashup_lane l WHERE l.project_id = p.id) AS lanes,
                   (SELECT COUNT(*) FROM mashup_clip c JOIN mashup_lane l ON l.id = c.lane_id
                     WHERE l.project_id = p.id) AS clips,
                   (SELECT MAX(c.at_beat + (c.out_s - c.in_s) / c.rate * p.bpm / 60.0)
                      FROM mashup_clip c JOIN mashup_lane l ON l.id = c.lane_id WHERE l.project_id = p.id) AS length
            FROM mashup_project p
            ORDER BY p.updated_at DESC
            """).map { row in
            MashupProjectSummary(id: row["id"], title: row["title"], bpm: row["bpm"], laneCount: row["lanes"],
                                 clipCount: row["clips"], lengthBeats: row["length"] ?? 0,
                                 renderCount: row["render_count"], lastRenderTrackID: row["last_render_track_id"],
                                 updatedAt: date(row["updated_at"]))
        }
    }

    /// ISO-8601 с миллисекундами (`likeStamp`) → Date; нечитаемое — эпоха.
    static func date(_ stamp: String) -> Date {
        (try? Date(stamp, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
            ?? (try? Date(stamp, strategy: .iso8601)) ?? Date(timeIntervalSince1970: 0)
    }
}
