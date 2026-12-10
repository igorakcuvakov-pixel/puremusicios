import Foundation
import Network
import Synchronization

/// Кэш ссылок потока по videoId — только память. Повторный тап и «сохранить после прослушки» — без сети.
/// Запись живёт до expire − (dur + 5 мин): ссылку должно хватить на всю песню. Ссылки googlevideo привязаны к IP
/// (ip=), поэтому смена сети (интерфейс, шлюз, VPN) сбрасывает всё; ссылку, которая не сыграла, забывает вызывающий
/// (`YouTubeSource.forgetStream`).
public final class StreamLinkCache: Sendable {
    /// Запас сверх длины песни.
    static let margin: TimeInterval = 300

    private struct Entry {
        let urls: [URL]
        let validUntil: Date
    }

    private struct State {
        var entries: [String: Entry] = [:]
        var network: String?
        var monitor: NWPathMonitor?
    }

    private let state = Mutex(State())
    let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    /// Свежие ссылки видео или nil (просроченная запись удаляется).
    func urls(for videoID: String) -> [URL]? {
        let now = now()
        return state.withLock { state in
            guard let entry = state.entries[videoID] else { return nil }
            guard now < entry.validUntil else {
                state.entries[videoID] = nil
                return nil
            }
            return entry.urls
        }
    }

    /// Срок — по ссылке, которая играет (140), иначе по первой со сроком: expire − dur − запас. Нет expire или срок
    /// уже вышел — не храним.
    func store(_ urls: [URL], for videoID: String) {
        let dated = urls.map(YouTubeStreamPicker.query).filter { $0["expire"] != nil }
        guard let q = dated.first(where: { $0["itag"] == YouTubeStreamPicker.playableItag }) ?? dated.first,
              let expire = q["expire"].flatMap(TimeInterval.init) else { return }
        let song = q["dur"].flatMap(TimeInterval.init) ?? 0
        let validUntil = Date(timeIntervalSince1970: expire - song - Self.margin)
        guard now() < validUntil else { return }
        state.withLock { $0.entries[videoID] = Entry(urls: urls, validUntil: validUntil) }
    }

    func forget(_ videoID: String) {
        state.withLock { $0.entries[videoID] = nil }
    }

    /// Сеть сменилась (подпись пути другая) — всё сбросить. Первая подпись — только точка отсчёта.
    func networkChanged(to signature: String) {
        state.withLock { state in
            if let previous = state.network, previous != signature { state.entries = [:] }
            state.network = signature
        }
    }

    /// Следить за сетью (NWPathMonitor): статус, интерфейсы и шлюзы. Повторный вызов ничего не меняет.
    public func watchNetwork() {
        let monitor = NWPathMonitor()
        let started = state.withLock { state -> Bool in
            guard state.monitor == nil else { return false }
            state.monitor = monitor
            return true
        }
        guard started else { return }
        monitor.pathUpdateHandler = { [weak self] path in
            self?.networkChanged(to: Self.signature(path))
        }
        monitor.start(queue: DispatchQueue(label: "plastinka.stream-link-cache.network"))
    }

    static func signature(_ path: NWPath) -> String {
        let interfaces = path.availableInterfaces.map(\.name).joined(separator: ",")
        let gateways = path.gateways.map { "\($0)" }.joined(separator: ",")
        return "\(path.status) \(interfaces) \(gateways)"
    }
}
