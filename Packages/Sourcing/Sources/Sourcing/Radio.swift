import Foundation

/// С чего начинается «волна» (план 14): с трека (videoId) или с готового плейлиста-волны YouTube Music —
/// радио исполнителя (RDEM…) или волна трека (RDAMVM…) без самого трека.
public enum RadioStart: Equatable, Hashable, Sendable {
    case video(String)
    case playlist(String)
}

/// Страница волны: строки по порядку (без повторов внутри страницы) и продолжение; nil — волна кончилась.
public struct RadioPage: Equatable, Sendable {
    public var tracks: [Candidate]
    public var continuation: String?

    public init(tracks: [Candidate], continuation: String?) {
        self.tracks = tracks
        self.continuation = continuation
    }
}

/// Источник радио: «волна» YouTube Music и тот же трек на YouTube Music (семя из другого источника).
/// Нет сети → URLError; не 2xx или не JSON → SourceError.searchFailed; очереди в ответе нет → пустая страница.
public protocol RadioSource: Sendable {
    /// Первая страница волны. У волны трека первая строка — сам трек.
    func radio(_ start: RadioStart) async throws -> RadioPage
    /// Следующая страница по продолжению предыдущей.
    func radioMore(_ continuation: String) async throws -> RadioPage
    /// Тот же трек на YouTube Music; строка YouTube — она сама. Не нашёлся — nil.
    func findTrack(like candidate: Candidate) async throws -> Candidate?
}
