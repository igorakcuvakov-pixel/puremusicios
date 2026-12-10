import Core
import Foundation
import Sourcing

/// План 19: сохранение YouTube через общее хранилище байтов — те же куски, что у плеера, радио и поиска.
extension DownloadQueue {
    /// Видео уже в хранилище — поток без resolve: запись целиком (офлайн) или живая ссылка этой сессии.
    static func storedStream(_ videoID: String, bytes: ByteStore) -> ResolvedStream? {
        let source: ByteSource
        if let entry = bytes.complete(videoID: videoID), let length = entry.length {
            source = ByteSource(key: entry.key, link: ByteLink(url: entry.fileURL, contentLength: length),
                                durationSeconds: entry.durationSeconds)
        } else if let live = bytes.live(videoID: videoID) {
            source = live
        } else {
            return nil
        }
        var stream = YouTubeStreamPicker.resolved(from: source)
        stream.resolvePath = .cache
        return stream
    }

    /// Клиент `.save` докачивает только недостающее: плеер мог скачать часть, и прогресс идёт с неё, а не с 0 %.
    /// Ссылку после 403 и истечения обновляет `source.resolve`. Готовая запись — клоном в Staging (APFS: без копии
    /// байт); дальше прежний `Packer.pack`. Отмена задачи обрывает ожидание, скачанное остаётся в хранилище.
    func fetchThroughStore(_ source: ByteSource, bytes: ByteStore, videoID: String, to raw: URL,
                           emit: @escaping @Sendable (DownloadState) -> Void) async throws {
        let entry = bytes.entry(source.key)
        let resolver = self.source
        let handle = entry.open(entry.isComplete ? nil : source, priority: .save, refresh: {
            guard let link = try await resolver.resolve(providerID: videoID).bytes?.link else {
                throw ByteFetchError.noLink
            }
            return link
        })
        defer { handle.close() }
        try await entry.waitComplete { received, total in emit(.downloading(received: received, total: total)) }
        try FileManager.default.copyItem(at: entry.fileURL, to: raw)
    }
}
