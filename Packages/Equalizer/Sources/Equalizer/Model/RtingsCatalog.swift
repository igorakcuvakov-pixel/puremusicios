import Foundation

/// Одна модель наушников из каталога Rtings (AutoEQ ParametricEQ, цель Harman).
public struct RtingsEntry: Sendable, Equatable, Identifiable, Decodable {
    public enum Kind: String, Sendable, Decodable { case overEar = "over-ear", inEar = "in-ear", earbuds }

    public struct Filter: Sendable, Equatable, Decodable {
        public var kind: String
        public var freqHz: Double
        public var gainDB: Double
        public var q: Double

        public init(kind: String, freqHz: Double, gainDB: Double, q: Double) {
            self.kind = kind
            self.freqHz = freqHz
            self.gainDB = gainDB
            self.q = q
        }

        public init(from decoder: any Decoder) throws {
            var c = try decoder.unkeyedContainer()
            kind = try c.decode(String.self)
            freqHz = try c.decode(Double.self)
            gainDB = try c.decode(Double.self)
            q = try c.decode(Double.self)
        }
    }

    public let id: String
    public let brand: String
    public let name: String
    public let type: Kind
    public let rig: String
    public let variant: String?
    public let preamp: Double
    public let filters: [Filter]

    /// «AirPods Max» или «Sundara (pre-2020 earpads)».
    public var title: String { variant.map { "\(name) (\($0))" } ?? name }
    /// Полное имя с брендом — оно же имя профиля.
    public var fullTitle: String { "\(brand) \(title)" }

    public var typeLabel: String {
        switch type {
        case .overEar: "Накладные и полноразмерные"
        case .inEar: "Вкладыши"
        case .earbuds: "Наушники-капли"
        }
    }

    /// Текст ParametricEQ.txt: коррекция проходит ту же обрезку C1–C6, что и у остальных профилей.
    var parametricText: String {
        var lines = ["Preamp: \(preamp) dB"]
        for (i, f) in filters.enumerated() {
            lines.append("Filter \(i + 1): ON \(f.kind) Fc \(f.freqHz) Hz Gain \(f.gainDB) dB Q \(f.q)")
        }
        return lines.joined(separator: "\n")
    }
}

/// Каталог Rtings из ресурса пакета: грузится один раз, при первом обращении.
public struct RtingsCatalog: Sendable, Decodable {
    public let attribution: String
    public let source: String
    public let commit: String
    public let entries: [RtingsEntry]

    /// Подпись для интерфейса.
    public static let attributionText = "Коррекции: AutoEQ (Jaakko Pasanen), измерения RTINGS.com"

    public static func decode(_ data: Data) throws -> RtingsCatalog {
        try JSONDecoder().decode(RtingsCatalog.self, from: data)
    }

    private static let cache = Cache()

    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var value: RtingsCatalog?
        private var byID: [String: RtingsEntry] = [:]

        func get() throws -> (RtingsCatalog, [String: RtingsEntry]) {
            lock.lock()
            defer { lock.unlock() }
            if let value { return (value, byID) }
            guard let url = Bundle.module.url(forResource: "rtings", withExtension: "json", subdirectory: "AutoEQ") else {
                throw AutoEQError.missingBuiltin("rtings")
            }
            let catalog = try RtingsCatalog.decode(Data(contentsOf: url))
            value = catalog
            byID = Dictionary(catalog.entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            return (catalog, byID)
        }
    }

    /// Синхронная загрузка (≈300 КБ JSON); из интерфейса — через `load()`.
    public static func shared() throws -> RtingsCatalog { try cache.get().0 }

    /// Загрузка вне главного потока.
    public static func load() async throws -> RtingsCatalog {
        try await Task.detached(priority: .userInitiated) { try shared() }.value
    }

    public static func entry(id: String) -> RtingsEntry? {
        (try? cache.get())?.1[id]
    }
}
