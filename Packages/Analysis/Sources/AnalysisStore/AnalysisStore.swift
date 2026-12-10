import Analysis
import Core
import Foundation
import Library
import Packer

extension TrackAnalysis {
    /// Из строки `track_analysis`.
    public init(record: AnalysisRecord) throws {
        try self.init(analyzer: record.analyzer, analyzerVersion: record.analyzerVersion, tempoBPM: record.tempoBPM,
                      tempoConfidence: record.tempoConfidence, downbeatConfidence: record.downbeatConfidence,
                      keyPitchClass: record.keyPitchClass, keyMode: record.keyMode, keyConfidence: record.keyConfidence,
                      userTempoFix: record.userTempoFix, userDownbeatShift: record.userDownbeatShift,
                      features: record.features)
    }

    /// Строка `track_analysis` для версии файла.
    public func record(fileVersionID: String, trackID: String) -> AnalysisRecord {
        AnalysisRecord(fileVersionID: fileVersionID, trackID: trackID, analyzer: analyzer,
                       analyzerVersion: analyzerVersion, tempoBPM: tempo?.bpm, tempoConfidence: tempo?.confidence,
                       firstDownbeatSeconds: tempo == nil ? nil : firstDownbeatSeconds, meter: meter,
                       downbeatConfidence: tempo == nil ? nil : downbeatConfidence, keyPitchClass: key?.pitchClass,
                       keyMode: key?.mode.rawValue, keyConfidence: key == nil ? nil : keyConfidence,
                       userTempoFix: userTempoFix?.rawValue, userDownbeatShift: userDownbeatShift,
                       features: encodedFeatures())
    }
}

extension LibraryStore {
    /// Записать анализ версии (ручные правки прежней строки сохраняются, см. `saveAnalysis`).
    public func save(_ analysis: TrackAnalysis, fileVersionID: String, trackID: String) throws {
        try saveAnalysis(analysis.record(fileVersionID: fileVersionID, trackID: trackID))
    }

    /// Анализ версии из базы; nil — нет. Нечитаемый BLOB — ошибка кодека.
    public func trackAnalysis(fileVersionID: String) throws -> TrackAnalysis? {
        try analysis(fileVersionID: fileVersionID).map(TrackAnalysis.init(record:))
    }
}
