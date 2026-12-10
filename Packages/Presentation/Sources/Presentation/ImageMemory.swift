import Foundation
import Observation
import Synchronization

/// Картинки экранов в памяти (обложки): источник правды для видов, которые читают картинку синхронно, а не держат её
/// в своём @State (в iOS 26.0 виды в `tabViewBottomAccessory` теряют @State и результат `.task`).
///
/// - Объём ограничен ценой — байтами декодированной картинки (`totalCostLimit`), а не числом штук.
/// - Закреплённые ключи (обложка того, что играет) держатся сильной ссылкой и читаются первыми: ни лимит, ни нехватка
///   памяти, ни уход в фон их не вытесняют.
/// - Наблюдение по ключу: новая картинка или вытеснение будит только виды, читавшие этот ключ. Вытеснение растит
///   `evictions(key)` — вид кладёт его в `.task(id:)` и перезапрашивает картинку, а не остаётся с нотой.
@MainActor
public final class ImageMemory<Image: AnyObject & Sendable> {
    public typealias Loaded = (image: Image, cost: Int)

    private let cache = NSCache<NSString, Entry>()
    private let relay = EvictionRelay()
    /// Ячейки наблюдения: по одной на ключ, не удаляются (вид, подписанный на ячейку, должен её дождаться).
    private var slots: [String: ImageSlot] = [:]
    private var pinnedKeys: Set<String> = []
    private var pinned: [String: Image] = [:]
    private var inflight: [String: Inflight] = [:]
    private var nextInflightID: UInt64 = 0

    private final class Inflight {
        let id: UInt64
        let task: Task<Loaded?, Never>
        var waiters: Int
        init(id: UInt64, task: Task<Loaded?, Never>) {
            self.id = id
            self.task = task
            self.waiters = 1
        }
    }

    private final class WaitToken: Sendable {
        private let released = Mutex(false)
        func claimRelease() -> Bool {
            released.withLock {
                if $0 { return false }
                $0 = true
                return true
            }
        }
    }

    public init(totalCostLimit: Int) {
        cache.totalCostLimit = totalCostLimit
        cache.delegate = relay
        // NSCache зовёт делегата на своём потоке (иногда изнутри setObject): только пересылка на главный.
        relay.setHandler { [weak self] key in
            Task { @MainActor in self?.evicted(key) }
        }
    }

    /// Готовая картинка или nil. Ничего не грузит; вид, вызвавший это в body, перерисуется, когда по ключу что-то
    /// изменится (легла картинка, вытеснена).
    public func image(_ key: String) -> Image? {
        _ = slot(key).revision
        return stored(key)
    }

    /// Сколько раз картинку по ключу вытесняли: для `.task(id:)` вида — новое значение перезапускает загрузку.
    public func evictions(_ key: String) -> Int {
        slot(key).evictions
    }

    /// Взять из памяти или загрузить (`fetch` — вне главного потока) и положить. Одновременные загрузки одного ключа —
    /// одна. Если последний ожидающий отменён (быстрый скролл), фоновая загрузка тоже отменяется.
    /// Неудача (nil) не запоминается.
    @discardableResult
    public func load(_ key: String, _ fetch: @escaping @Sendable () async -> Loaded?) async -> Image? {
        if let hit = stored(key) { return hit }
        let entry: Inflight
        if let running = inflight[key] {
            running.waiters += 1
            entry = running
        } else {
            nextInflightID += 1
            let task = Task.detached(priority: .userInitiated) { await fetch() }
            entry = Inflight(id: nextInflightID, task: task)
            inflight[key] = entry
        }
        let entryID = entry.id
        let task = entry.task
        let token = WaitToken()
        defer {
            if token.claimRelease() { release(key: key, entryID: entryID) }
        }
        let loaded = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            if token.claimRelease() {
                Task { @MainActor [weak self] in
                    self?.release(key: key, entryID: entryID)
                }
            }
        }
        if inflight[key]?.id == entryID { inflight[key] = nil }
        guard let loaded, !task.isCancelled else { return stored(key) }
        if stored(key) == nil {
            cache.setObject(Entry(key: key, image: loaded.image), forKey: key as NSString, cost: max(0, loaded.cost))
            if pinnedKeys.contains(key) { pinned[key] = loaded.image }
            slot(key).revision += 1
        }
        return loaded.image
    }

    private func release(key: String, entryID: UInt64) {
        guard let entry = inflight[key], entry.id == entryID else { return }
        entry.waiters = max(0, entry.waiters - 1)
        if entry.waiters == 0 {
            entry.task.cancel()
            inflight[key] = nil
        }
    }

    /// Картинку по ключу переписали на диске (квадратная обложка): если она в памяти — загрузить заново и подменить
    /// на месте (виды перерисуются сразу новой, без ноты в промежутке); в памяти её нет — ничего, следующая загрузка
    /// и так прочтёт новый файл. Неудача оставляет прежнюю.
    public func reload(_ key: String, _ fetch: @escaping @Sendable () async -> Loaded?) async {
        if let running = inflight[key] { _ = await running.task.value }   // недочитанное старое ляжет первым
        guard stored(key) != nil else { return }
        guard let loaded = await Task.detached(priority: .utility, operation: { await fetch() }).value else { return }
        cache.setObject(Entry(key: key, image: loaded.image), forKey: key as NSString, cost: max(0, loaded.cost))
        if pinnedKeys.contains(key) { pinned[key] = loaded.image }
        slot(key).revision += 1
    }

    /// Закрепить ровно эти ключи (прежние открепляются). Ключ без картинки закрепится, когда она ляжет.
    public func pin(_ keys: Set<String>) {
        pinnedKeys = keys
        let dropped = pinned.keys.filter { !keys.contains($0) }
        for key in dropped {
            pinned[key] = nil
            evicted(key)   // кэш мог потерять её, пока она была закреплена
        }
        for key in keys where pinned[key] == nil {
            if let entry = cache.object(forKey: key as NSString) { pinned[key] = entry.image }
        }
    }

    /// Как при нехватке памяти: всё незакреплённое уходит.
    func purge() {
        cache.removeAllObjects()
    }

    private func stored(_ key: String) -> Image? {
        pinned[key] ?? cache.object(forKey: key as NSString)?.image
    }

    private func slot(_ key: String) -> ImageSlot {
        if let slot = slots[key] { return slot }
        let slot = ImageSlot()
        slots[key] = slot
        return slot
    }

    /// Картинки по ключу больше нет ни в кэше, ни среди закреплённых — сказать её видам. Замена записи тем же ключом
    /// или вытеснение закреплённой вытеснением не считаются.
    private func evicted(_ key: String) {
        guard stored(key) == nil, inflight[key] == nil else { return }
        let slot = slot(key)
        slot.evictions += 1
        slot.revision += 1
    }

    private final class Entry: KeyedEntry, @unchecked Sendable {
        let key: String
        let image: Image
        init(key: String, image: Image) {
            self.key = key
            self.image = image
        }
    }
}

/// Счётчики одного ключа; Observation следит за каждым отдельно.
@MainActor @Observable
final class ImageSlot {
    var revision = 0
    var evictions = 0
}

private protocol KeyedEntry: AnyObject {
    var key: String { get }
}

/// Делегат NSCache: узнаёт ключ вытесненной записи и передаёт его дальше.
private final class EvictionRelay: NSObject, NSCacheDelegate, Sendable {
    private let handler = Mutex<(@Sendable (String) -> Void)?>(nil)

    func setHandler(_ handler: @escaping @Sendable (String) -> Void) {
        self.handler.withLock { $0 = handler }
    }

    func cache(_ cache: NSCache<AnyObject, AnyObject>, willEvictObject object: Any) {
        guard let key = (object as? any KeyedEntry)?.key else { return }
        handler.withLock { $0 }?(key)
    }
}
