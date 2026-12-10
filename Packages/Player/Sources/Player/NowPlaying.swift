import Foundation
import MediaPlayer
import Core
import Library
#if canImport(UIKit)
import UIKit
#endif

/// Экран блокировки, Пункт управления, CarPlay «Сейчас играет» (§1, G8 спеки).
enum NowPlaying {
    /// Длительность неизвестна (у потока бывает) — ключа нет, экран блокировки покажет только прошедшее время.
    nonisolated static func info(title: String, artist: String?, album: String?, durationSeconds: Double?,
                                 elapsedSeconds: Double, rate: Double) -> [String: Any] {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsedSeconds,
            MPNowPlayingInfoPropertyPlaybackRate: rate,
        ]
        if let durationSeconds { info[MPMediaItemPropertyPlaybackDuration] = durationSeconds }
        if let artist { info[MPMediaItemPropertyArtist] = artist }
        if let album { info[MPMediaItemPropertyAlbumTitle] = album }
        return info
    }

    /// Обложка трека — из Covers/, миниатюра потока — из уже скачанных байт (remote), сеть здесь не трогаем.
    /// Картинку готовит `LockScreenArtwork` вне главного потока (квадрат, уже декодированный растр); пока не готова —
    /// публикуем без неё, готовая придёт повторной публикацией.
    @MainActor static func publish(_ item: NowPlayingInfo?, elapsedSeconds: Double, rate: Double, paths: StoragePaths,
                                   remote: RemoteArtwork, lockScreen: LockScreenArtwork) {
        guard let item else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var dict = info(title: item.title, artist: item.artist, album: item.album,
                        durationSeconds: item.durationSeconds, elapsedSeconds: elapsedSeconds, rate: rate)
        if let image = lockScreen.image(for: item.artwork, paths: paths, remote: remote),
           let picture = artwork(image) {
            dict[MPMediaItemPropertyArtwork] = picture
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = dict
    }

    /// nonisolated: MediaPlayer зовёт обработчик картинки не на главном потоке. Обработчик отдаёт уже декодированный
    /// растр: декод HEIC внутри MediaPlayer (ленивый UIImage из файла) больше не случается.
    nonisolated static func artwork(_ image: CGImage) -> MPMediaItemArtwork? {
        #if canImport(UIKit)
        let picture = UIImage(cgImage: image)
        return MPMediaItemArtwork(boundsSize: picture.size) { _ in picture }
        #else
        return nil
        #endif
    }

    /// nonisolated: обработчики команд не должны наследовать главный актор (MediaPlayer зовёт их со своей очереди).
    nonisolated static func installCommands(for engine: PlayerEngine) {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak engine] _ in
            guard let engine else { return .commandFailed }
            guard engine.hasCurrent.withLock({ $0 }) else { return .noActionableNowPlayingItem }
            Task { @MainActor in engine.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak engine] _ in
            guard let engine else { return .commandFailed }
            guard engine.hasCurrent.withLock({ $0 }) else { return .noActionableNowPlayingItem }
            Task { @MainActor in engine.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak engine] _ in
            guard let engine else { return .commandFailed }
            Task { @MainActor in engine.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak engine] _ in
            guard let engine else { return .commandFailed }
            Task { @MainActor in engine.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak engine] _ in
            guard let engine else { return .commandFailed }
            Task { @MainActor in await engine.previous() }
            return .success
        }
        center.changeShuffleModeCommand.addTarget { [weak engine] event in
            guard let engine, let type = (event as? MPChangeShuffleModeCommandEvent)?.shuffleType else {
                return .commandFailed
            }
            Task { @MainActor in engine.setShuffle(type != .off) }
            return .success
        }
        center.changeRepeatModeCommand.addTarget { [weak engine] event in
            guard let engine, let type = (event as? MPChangeRepeatModeCommandEvent)?.repeatType else {
                return .commandFailed
            }
            let mode = repeatMode(type)
            Task { @MainActor in engine.setRepeat(mode) }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak engine] event in
            guard let engine, let position = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else {
                return .commandFailed
            }
            Task { @MainActor in await engine.seek(to: position) }
            return .success
        }
    }
}

extension NowPlaying {
    nonisolated static func repeatMode(_ type: MPRepeatType) -> RepeatMode {
        switch type {
        case .one: .one
        case .all: .all
        case .off: .off
        @unknown default: .off
        }
    }

    /// Экран блокировки и Пункт управления показывают текущие режимы.
    @MainActor static func reflect(shuffle on: Bool) {
        MPRemoteCommandCenter.shared().changeShuffleModeCommand.currentShuffleType = on ? .items : .off
    }

    @MainActor static func reflect(repeat mode: RepeatMode) {
        let type: MPRepeatType = switch mode {
        case .off: .off
        case .all: .all
        case .one: .one
        }
        MPRemoteCommandCenter.shared().changeRepeatModeCommand.currentRepeatType = type
    }
}

/// Картинка экрана блокировки, Пункта управления и Dynamic Island: обложка трека или миниатюра потока, декодированная
/// и сведённая к квадрату (`SquareCover`: поля кадра YouTube срезаны) вне главного потока. Держит одну — текущую.
/// Декод HEIC на главном потоке вместе с запросом картинки системой «Сейчас играет» замораживал приложение.
@MainActor final class LockScreenArtwork {
    /// Сторона квадрата не больше: как полноразмерная обложка.
    nonisolated static let maxPixels = 1_200

    private var readyKey: NowPlayingArtwork?
    private var ready: CGImage?
    private var loadingKey: NowPlayingArtwork?
    /// Картинка готова — опубликовать заново (движок: с текущей секундой).
    var onReady: (@MainActor () -> Void)?

    /// Готовый квадрат для `key` или nil. Нет — начинает готовить (файл; у потока — если байты уже скачаны).
    func image(for key: NowPlayingArtwork, paths: StoragePaths, remote: RemoteArtwork) -> CGImage? {
        if readyKey == key { return ready }
        guard loadingKey != key else { return nil }
        let load: @Sendable () -> CGImage?
        switch key {
        case .none:
            return nil
        case .library(let sha):
            let url = paths.coverURL(sha256: sha)
            load = { SquareCover.decodeSquare(url: url, maxPixels: Self.maxPixels) }
        case .remote(let url):
            guard let data = remote.data(for: url) else { return nil }   // придут байты — движок опубликует снова
            load = { SquareCover.decodeSquare(data: data, maxPixels: Self.maxPixels) }
        }
        loadingKey = key
        Task { [weak self] in
            let picture = await CoverDecoding.run { Picture(load()) }   // своя очередь, не главный и не пул
            guard let self, self.loadingKey == key else { return }
            self.loadingKey = nil
            self.readyKey = key
            self.ready = picture.image
            if picture.image != nil { self.onReady?() }
        }
        return nil
    }

    /// Файлы этих обложек переписаны (квадрат на диске): готовую картинку забыть. true — это картинка текущего.
    @discardableResult
    func invalidate(sha256s: Set<String>) -> Bool {
        func matches(_ key: NowPlayingArtwork?) -> Bool {
            if case .library(let sha)? = key { return sha256s.contains(sha) }
            return false
        }
        let hit = matches(readyKey) || matches(loadingKey)
        if matches(readyKey) {
            readyKey = nil
            ready = nil
        }
        if matches(loadingKey) { loadingKey = nil }   // недочитанное старое не ляжет
        return hit
    }

    /// CGImage через границу задачи: неизменяемый растр.
    private struct Picture: @unchecked Sendable {
        let image: CGImage?
        init(_ image: CGImage?) { self.image = image }
    }
}

/// Миниатюра потока, скачанная один раз (без cookie): url — какая запрошена (или уже лежит), data — байты.
@MainActor final class RemoteArtwork {
    private(set) var url: URL?
    private var bytes: Data?

    func data(for url: URL) -> Data? { self.url == url ? bytes : nil }

    /// true — эту картинку уже скачали или качают сейчас: второй раз не идём.
    func isRequested(_ url: URL) -> Bool { self.url == url }

    func begin(_ url: URL) {
        self.url = url
        bytes = nil
    }

    func finish(_ url: URL, data: Data?) {
        guard self.url == url else { return }
        if let data { bytes = data } else { self.url = nil }   // не скачалась — следующий запуск попробует снова
    }
}
