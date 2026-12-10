import Core
import Foundation

extension StoragePaths {
    /// Library/Application Support/Equalizer/equalizer.json (§4.2 спеки).
    public var equalizerURL: URL { applicationSupport.appending(path: "Equalizer/equalizer.json") }
}

/// Единственный писатель equalizer.json: атомарная запись, защита от повреждения и от отката версии.
@MainActor
public final class EQStore {
    public enum Issue: Equatable, Sendable {
        case corrupt(backup: String)
        case newerSchema(Int)
        /// Файл есть, но не прочитался (ввод-вывод, до первой разблокировки): не «файла нет» (M14).
        case unreadable

        public var banner: String {
            switch self {
            case .corrupt: "Настройки эквалайзера повреждены — начаты заново, копия сохранена"
            case .newerSchema: "Настройки из более новой версии — не изменяю их"
            case .unreadable: "Настройки эквалайзера не прочитались — изменения не сохраняю"
            }
        }
    }

    public let url: URL
    public private(set) var document: EQDocument
    public private(set) var issue: Issue?
    /// Последняя ошибка записи — честно, без подмены.
    public private(set) var writeError: String?
    /// Запись не удалась — для баннера на экране (M13).
    public var onWriteError: (@MainActor (any Error) -> Void)?
    private let log: (String) -> Void
    private var pending: Task<Void, Never>?

    private struct Header: Decodable { let schemaVersion: Int }

    public init(url: URL, log: @escaping (String) -> Void = { _ in }, now: () -> Date = Date.init) {
        self.url = url
        self.log = log
        document = .initial
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            if Self.isMissing(error) { return }                          // файла нет — встроенные профили
            issue = .unreadable
            log("eq: equalizer.json не прочитан (\(error)) — документ только в памяти")
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let header = try? decoder.decode(Header.self, from: data), header.schemaVersion > EQDocument.currentSchema {
            issue = .newerSchema(header.schemaVersion)
            log("eq: equalizer.json schemaVersion \(header.schemaVersion) — документ только в памяти")
            return
        }
        do {
            document = try decoder.decode(EQDocument.self, from: data)
            // Выбор пользователя (`enabledByUser`) — как записан. Не выбирал — значение по умолчанию этой версии
            // (план 10b: включён; версия на tap записывала «выключен» сама). Файл ради этого не переписывается.
            if document.enabledByUser != true { document.enabled = EQConstants.enabledOnFirstRun }
        } catch {
            let stamp = now().formatted(.iso8601).replacingOccurrences(of: ":", with: "-")
            let backup = "equalizer.corrupt-\(stamp).json"
            try? FileManager.default.moveItem(at: url, to: url.deletingLastPathComponent().appending(path: backup))
            issue = .corrupt(backup: backup)
            log("eq: equalizer.json повреждён (\(error)), копия \(backup)")
        }
    }

    /// Изменить документ. immediately: false — запись через 0,5 с после последнего изменения (ползунки).
    public func update(immediately: Bool, _ change: (inout EQDocument) -> Void) {
        change(&document)
        pending?.cancel()
        pending = nil
        if immediately {
            write()
        } else {
            pending = Task { [weak self] in
                try? await Task.sleep(for: .seconds(EQConstants.saveDelaySeconds))
                guard !Task.isCancelled else { return }
                self?.write()
            }
        }
    }

    /// Записать отложенное сейчас (уход в фон, тесты).
    public func flush() {
        guard pending != nil else { return }
        pending?.cancel()
        pending = nil
        write()
    }

    /// Только «нет такого файла» — повод начать со встроенных профилей.
    static func isMissing(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain, [NSFileReadNoSuchFileError, NSFileNoSuchFileError].contains(ns.code) { return true }
        if ns.domain == NSPOSIXErrorDomain, ns.code == Int(ENOENT) { return true }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error { return isMissing(underlying) }
        return false
    }

    private func write() {
        switch issue {
        case .newerSchema, .unreadable: return            // файл из более новой версии и непрочитанный не трогаем
        case .corrupt, nil: break
        }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(document)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            writeError = nil
        } catch {
            writeError = "\(error)"
            log("eq: не записал equalizer.json: \(error)")
            onWriteError?(error)
        }
    }
}
