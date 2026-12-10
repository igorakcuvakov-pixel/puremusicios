import Foundation

/// Строки журнала о resolve (Documents/Logs/debug.log, время ставит сам журнал): сколько на телефоне
/// ищется поток и каким путём. Ссылок не пишем: в ссылке googlevideo IP и подпись.
public enum ResolveLog {
    /// Откуда resolve: сохранение, прослушка потоком или пре-резолв верхних результатов (только VISIONOS).
    public enum Via: String, Sendable { case save, stream, visionosPre = "visionos-pre" }

    /// Чем добыта ссылка: VISIONOS (быстрый путь), YouTubeKit (фолбэк) или кэш ссылок.
    public enum Path: String, Sendable { case visionos, youtubekit, cache }

    /// «resolve ok youtube:<id> 0.3s itag=140 via=stream path=visionos»;
    /// с фолбэком — «… path=youtubekit fallback=status-LOGIN_REQUIRED».
    public static func ok(candidateID: String, elapsed: Duration, itag: String, via: Via, path: Path? = nil,
                          fallback: String? = nil) -> String {
        "resolve ok \(candidateID) \(seconds(elapsed))s itag=\(itag) via=\(via.rawValue)"
            + (path.map { " path=\($0.rawValue)" } ?? "") + (fallback.map { " fallback=\($0)" } ?? "")
    }

    /// «resolve failed youtube:<id> 30.0s via=stream error=…»; с причиной быстрого пути —
    /// «… error=… fallback=status-LOGIN_REQUIRED». У URLError только код: в userInfo бывает ссылка.
    public static func failed(candidateID: String, elapsed: Duration, error: Error, via: Via,
                              fallback: String? = nil) -> String {
        let reason: String
        if let url = error as? URLError {
            reason = "urlerror \(url.code.rawValue)"
        } else if let fast = error as? FastPathError {
            reason = fast.reason
        } else {
            reason = String(reflecting: error)
        }
        return "resolve failed \(candidateID) \(seconds(elapsed))s via=\(via.rawValue) error=\(reason)"
            + (fallback.map { " fallback=\($0)" } ?? "")
    }

    /// Секунды с одним знаком после точки, точка — при любой локали.
    static func seconds(_ elapsed: Duration) -> String {
        let (whole, atto) = elapsed.components
        return String(format: "%.1f", Double(whole) + Double(atto) / 1e18)
    }
}
