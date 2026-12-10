import AVFoundation
import CoreMedia
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Теги M4A для «Поделиться» → «Файл» (план 28).
public struct M4AMetadata: Equatable, Sendable {
    public var title: String
    public var artist: String?
    public var album: String?
    /// Обложка — файл любой картинки (HEIC из `Covers/`); в M4A ложится JPEG: его понимают все плееры.
    public var artwork: URL?

    public init(title: String, artist: String?, album: String?, artwork: URL?) {
        self.title = title
        self.artist = artist
        self.album = album
        self.artwork = artwork
    }
}

public enum M4AExportError: Error, Equatable, Sendable {
    /// В файле нет звуковой дорожки.
    case noAudioTrack
    /// Кодер AAC не принял формат.
    case unsupportedFormat
    /// Источник не читается; строка — «<домен> <код>».
    case readFailed(String)
    /// M4A не записался; строка — «<домен> <код>».
    case writeFailed(String)
    case outOfSpace

    /// Причина со строчной буквы — для «Файл не собрался: <причина>».
    public var messageRU: String {
        switch self {
        case .noAudioTrack: "в файле трека нет звука"
        case .unsupportedFormat: "этот звук не переводится в AAC"
        case .readFailed(let code): "файл трека не читается (\(code))"
        case .writeFailed(let code): "M4A не записался (\(code))"
        case .outOfSpace: "не хватает места на iPhone"
        }
    }

    static func describe(_ error: Error?) -> String {
        guard let error else { return "нет причины" }
        let ns = error as NSError
        return "\(ns.domain) \(ns.code)"
    }

    static func isOutOfSpace(_ error: Error?) -> Bool {
        guard let ns = error as NSError? else { return false }
        switch (ns.domain, ns.code) {
        case (NSCocoaErrorDomain, NSFileWriteOutOfSpaceError), (NSPOSIXErrorDomain, Int(ENOSPC)),
             (NSOSStatusErrorDomain, -34), (AVFoundationErrorDomain, AVError.Code.diskFull.rawValue):
            return true
        default:
            return (ns.userInfo[NSUnderlyingErrorKey] as? Error).map(isOutOfSpace) ?? false
        }
    }

    static func writing(_ error: Error?) -> M4AExportError {
        isOutOfSpace(error) ? .outOfSpace : .writeFailed(describe(error))
    }
}

/// Файл трека → M4A (AAC 256 кбит/с, 48 кГц, стерео) с тегами и обложкой: наш Opus в CAF другие приложения почти
/// не открывают. AVAssetReader декодирует источник (CAF Opus, а заодно MP3/FLAC/AAC «как есть») в PCM 48 кГц
/// стерео, AVAssetWriter кодирует AAC. Ход — по времени отданного звука; отмена задачи — между буферами,
/// недописанный файл удаляется.
public enum M4AExporter {
    public static let bitRate = 256_000
    public static let sampleRate = 48_000.0

    /// PCM, который отдаёт декодер: float32 interleaved, 48 кГц, 2 канала (моно разводится в оба).
    static var pcmSettings: [String: Any] {
        [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2,
         AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
         AVLinearPCMIsBigEndianKey: false]
    }

    static var aacSettings: [String: Any] {
        [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2,
         AVEncoderBitRateKey: bitRate, AVEncoderBitRateStrategyKey: AVAudioBitRateStrategy_Constant]
    }

    /// `progress` 0…1 — с очереди экспорта, не с главного потока.
    public static func export(source: URL, to output: URL, metadata: M4AMetadata,
                              progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        try Task.checkCancellation()
        try? FileManager.default.removeItem(at: output)
        do {
            let asset = AVURLAsset(url: source)
            let track: AVAssetTrack
            let duration: CMTime
            do {
                guard let first = try await asset.loadTracks(withMediaType: .audio).first else {
                    throw M4AExportError.noAudioTrack
                }
                track = first
                duration = try await asset.load(.duration)
            } catch let error as M4AExportError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw M4AExportError.readFailed(M4AExportError.describe(error))
            }
            try Task.checkCancellation()
            let job = try M4AJob(asset: asset, track: track, seconds: duration.seconds, output: output,
                                 metadata: metadataItems(metadata, artwork: metadata.artwork.flatMap(jpeg(from:))),
                                 progress: progress)
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    job.start(continuation)
                }
            } onCancel: {
                job.cancel()
            }
            // Отменили, когда файл уже дописывался: итог тот же — файла нет.
            try Task.checkCancellation()
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    /// Название, исполнитель, альбом, обложка — ключами common: в M4A они становятся ©nam, ©ART, ©alb, covr.
    static func metadataItems(_ metadata: M4AMetadata, artwork: Data?) -> [AVMetadataItem] {
        func item(_ identifier: AVMetadataIdentifier, _ value: NSCopying & NSObjectProtocol,
                  dataType: String? = nil) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value
            if let dataType { item.dataType = dataType }
            return item
        }
        func text(_ value: String?) -> String? {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
            return value
        }
        var items: [AVMetadataItem] = []
        if let title = text(metadata.title) { items.append(item(.commonIdentifierTitle, title as NSString)) }
        if let artist = text(metadata.artist) { items.append(item(.commonIdentifierArtist, artist as NSString)) }
        if let album = text(metadata.album) { items.append(item(.commonIdentifierAlbumName, album as NSString)) }
        if let artwork {
            items.append(item(.commonIdentifierArtwork, artwork as NSData,
                              dataType: kCMMetadataBaseDataType_JPEG as String))
        }
        return items
    }

    /// Любая картинка → JPEG 0,9. Не читается — nil (файл уйдёт без обложки, а не с битой).
    static func jpeg(from url: URL) -> Data? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image,
                                   [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

/// Один экспорт: читатель, писатель и их состояние живут на своей последовательной очереди.
private final class M4AJob: @unchecked Sendable {
    private let queue = DispatchQueue(label: "plastinka.share.m4a", qos: .userInitiated)
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let seconds: Double
    private let progress: @Sendable (Double) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var cancelled = false
    private var draining = false
    private var finished = false
    private var reported = -1.0

    init(asset: AVAsset, track: AVAssetTrack, seconds: Double, output url: URL, metadata: [AVMetadataItem],
         progress: @escaping @Sendable (Double) -> Void) throws {
        self.seconds = seconds
        self.progress = progress
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw M4AExportError.readFailed(M4AExportError.describe(error))
        }
        output = AVAssetReaderTrackOutput(track: track, outputSettings: M4AExporter.pcmSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw M4AExportError.unsupportedFormat }
        reader.add(output)
        do {
            writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
        } catch {
            throw M4AExportError.writing(error)
        }
        // Неподходящие настройки роняют AVAssetWriterInput исключением ObjC — проверяем до создания.
        guard writer.canApply(outputSettings: M4AExporter.aacSettings, forMediaType: .audio) else {
            throw M4AExportError.unsupportedFormat
        }
        input = AVAssetWriterInput(mediaType: .audio, outputSettings: M4AExporter.aacSettings)
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else { throw M4AExportError.unsupportedFormat }
        writer.add(input)
        writer.metadata = metadata
    }

    func start(_ continuation: CheckedContinuation<Void, Error>) {
        queue.async { [self] in
            self.continuation = continuation
            if cancelled { return finish(.failure(CancellationError())) }
            guard reader.startReading() else {
                return finish(.failure(M4AExportError.readFailed(M4AExportError.describe(reader.error))))
            }
            guard writer.startWriting() else {
                reader.cancelReading()
                return finish(.failure(M4AExportError.writing(writer.error)))
            }
            writer.startSession(atSourceTime: .zero)
            input.requestMediaDataWhenReady(on: queue) { [self] in pump() }
        }
    }

    func cancel() {
        queue.async { [self] in
            cancelled = true
            // До старта — решит start; посреди — прерываем сразу (писатель мог перестать просить данные).
            if continuation != nil, !draining { abort(CancellationError()) }
        }
    }

    /// Пока писатель берёт данные: буфер декодера → кодер. Источник кончился — дописать файл.
    private func pump() {
        guard !finished, !draining else { return }
        while input.isReadyForMoreMediaData {
            if cancelled { return abort(CancellationError()) }
            guard let buffer = output.copyNextSampleBuffer() else {
                if reader.status == .failed {
                    return abort(M4AExportError.readFailed(M4AExportError.describe(reader.error)))
                }
                draining = true
                input.markAsFinished()
                writer.finishWriting { [self] in
                    queue.async { [self] in complete() }
                }
                return
            }
            let end = CMTimeAdd(CMSampleBufferGetPresentationTimeStamp(buffer), CMSampleBufferGetDuration(buffer))
            guard input.append(buffer) else { return abort(M4AExportError.writing(writer.error)) }
            if seconds > 0, end.isNumeric { report(min(0.99, end.seconds / seconds)) }
        }
    }

    private func complete() {
        guard writer.status == .completed else { return finish(.failure(M4AExportError.writing(writer.error))) }
        report(1)
        finish(.success(()))
    }

    private func abort(_ error: Error) {
        guard !finished else { return }
        reader.cancelReading()
        if writer.status == .writing { writer.cancelWriting() }
        finish(.failure(error))
    }

    /// Ход — не чаще, чем через процент: на трек уходят тысячи буферов.
    private func report(_ value: Double) {
        guard value >= 1 || value - reported >= 0.01 else { return }
        reported = value
        progress(value)
    }

    private func finish(_ result: Result<Void, Error>) {
        guard !finished else { return }
        finished = true
        continuation?.resume(with: result)
        continuation = nil
    }
}
