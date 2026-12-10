/// Повтор: выключен, вся очередь по кругу, один трек. Для потока .all и .one значат одно: поток заново.
public enum RepeatMode: String, Sendable, Equatable, CaseIterable, Codable {
    case off, all, one
}
