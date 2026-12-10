import Analysis
import AnalysisStore
import Core
import Library

/// Анализ нового трека — в `track_analysis` сразу после `commitVersion`. Сбой записи трек не отменяет:
/// версию без анализа подберёт фоновый догон (`AnalysisService.backfill`), причина — в debug.log.
func saveAnalysis(_ analysis: TrackAnalysis?, versionID: String, trackID: String, store: LibraryStore) {
    guard let analysis else {
        DebugLog.append("analysis \(versionID) stage=pack error=не посчитался — догонит фон", paths: store.paths)
        return
    }
    do {
        try store.save(analysis, fileVersionID: versionID, trackID: trackID)
    } catch {
        DebugLog.append("analysis \(versionID) stage=save error=\(String(reflecting: error))", paths: store.paths)
    }
}
