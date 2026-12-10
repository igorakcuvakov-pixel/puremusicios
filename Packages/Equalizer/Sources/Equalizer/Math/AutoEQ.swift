import Foundation

public enum AutoEQError: Error, Equatable, LocalizedError {
    case noFilters
    case notText
    case missingBuiltin(String)
    /// «nan», «inf» или число вне Double: такой фильтр в звук не пускаем, весь текст отклоняется.
    case notANumber(line: Int, token: String)

    public var errorDescription: String? {
        switch self {
        case .noFilters:
            "Не нашёл ни одного фильтра в формате AutoEQ ParametricEQ. На autoeq.app выбери «Parametric EQ» (Equalizer APO)"
        case .notText:
            "Файл не текстовый"
        case .missingBuiltin(let id):
            "Встроенный профиль \(id) не найден в приложении"
        case .notANumber(let line, let token):
            "Строка \(line): «\(token)» — не число. Поправь текст и вставь снова"
        }
    }
}

/// Фильтр с номером из файла — номера нужны заметкам.
public struct NumberedFilter: Sendable, Equatable {
    public var number: Int
    public var spec: FilterSpec

    public init(number: Int, spec: FilterSpec) {
        self.number = number
        self.spec = spec
    }
}

public struct ParsedAutoEQ: Sendable, Equatable {
    public var filters: [NumberedFilter]
    public var declaredPreampDB: Double?
    public var notes: [String]
}

/// AutoEQ ParametricEQ.txt (§4.3): разбор, обрезка C1–C6, встроенные профили.
public enum AutoEQ {
    public static let builtinIDs = ["airpods-pro-2", "airpods-max", "airpods-4", "airpods-4-anc"]

    /// Имя модели — оно же имя профиля, созданного из «Наушников».
    public static func modelName(_ id: String) -> String {
        switch id {
        case "airpods-pro-2": "AirPods Pro 2"
        case "airpods-max": "AirPods Max"
        case "airpods-4": "AirPods 4"
        case "airpods-4-anc": "AirPods 4 (ANC)"
        default: RtingsCatalog.entry(id: id)?.fullTitle ?? id
        }
    }

    /// Подпись строки «Коррекция: …» (§3.9).
    public static func caption(_ source: CorrectionSource) -> String {
        switch source {
        case .builtin(let id):
            switch id {
            case "airpods-pro-2": "AirPods Pro 2 (crinacle 711, ANC)"
            case "airpods-max": "AirPods Max (oratory1990)"
            case "airpods-4": "AirPods 4 (Rtings 5128)"
            case "airpods-4-anc": "AirPods 4, ANC (Rtings 5128)"
            default: RtingsCatalog.entry(id: id).map { "\($0.fullTitle) (Rtings \($0.rig))" } ?? id
            }
        case .imported(let name, _):
            name
        }
    }

    /// Подсказка модели по portName: пользователь подтверждает (имя он мог переименовать).
    public static func modelHint(portName: String) -> String? {
        if portName.localizedCaseInsensitiveContains("AirPods Pro") { return "airpods-pro-2" }
        if portName.localizedCaseInsensitiveContains("AirPods Max") { return "airpods-max" }
        if portName.localizedCaseInsensitiveContains("AirPods") { return "airpods-4" }
        return nil
    }

    // MARK: - Разбор

    public static func parse(_ text: String) throws -> ParsedAutoEQ {
        var filters: [NumberedFilter] = []
        var preamp: Double?
        var notes: [String] = []
        for (index, raw) in text.components(separatedBy: .newlines).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let tokens = line.replacingOccurrences(of: ",", with: ".").split(whereSeparator: \.isWhitespace).map(String.init)
            let lower = tokens.map { $0.lowercased() }
            if lower.first == "preamp:", tokens.count >= 2, let value = Double(tokens[1]) {
                guard value.isFinite else { throw AutoEQError.notANumber(line: index + 1, token: tokens[1]) }
                preamp = value
                continue
            }
            var number: Int?
            var rest: ArraySlice<String> = []
            if lower.first == "filter:" {
                number = filters.count + 1
                rest = tokens.dropFirst()
            } else if lower.first == "filter", tokens.count > 1, lower[1].hasSuffix(":") {
                number = Int(tokens[1].dropLast())
                rest = tokens.dropFirst(2)
            }
            if let number, let state = rest.first?.lowercased() {
                if state == "off" { continue }
                if state == "on", rest.count > 1 {
                    let type = rest[rest.startIndex + 1].uppercased()
                    guard let kind = FilterKind(rawValue: type) else {
                        notes.append("Фильтр \(number): тип \(type) не поддерживается")
                        continue
                    }
                    let fields = Array(rest.dropFirst(2))
                    func value(_ key: String) throws -> Double? {
                        guard let i = fields.firstIndex(where: { $0.lowercased() == key }), i + 1 < fields.count,
                              let x = Double(fields[i + 1]) else { return nil }
                        // Double() принимает «nan», «inf» и переполнение: в фильтры такое не пускаем (M3).
                        guard x.isFinite else { throw AutoEQError.notANumber(line: index + 1, token: fields[i + 1]) }
                        return x
                    }
                    if let fc = try value("fc"), let gain = try value("gain"), let q = try value("q") {
                        filters.append(NumberedFilter(number: number, spec: FilterSpec(kind: kind, freqHz: fc, gainDB: gain, q: q)))
                        continue
                    }
                }
            }
            notes.append("Строка \(index + 1) не распознана")
        }
        guard !filters.isEmpty else { throw AutoEQError.noFilters }
        return ParsedAutoEQ(filters: filters, declaredPreampDB: preamp, notes: notes)
    }

    // MARK: - Обрезка C2–C6 (C1 — в разборе)

    public static func clamp(_ input: [NumberedFilter]) -> (filters: [FilterSpec], notes: [String]) {
        var items = input
        var notes: [String] = []
        // C2: диапазоны
        for i in items.indices {
            let n = items[i].number
            let fc = items[i].spec.freqHz
            let clampedFc = min(max(fc, EQConstants.freqRange.lowerBound), EQConstants.freqRange.upperBound)
            if clampedFc != fc {
                notes.append("Фильтр \(n): частота \(EQFormat.number(fc, digits: 0)) → \(EQFormat.number(clampedFc, digits: 0)) Гц")
                items[i].spec.freqHz = clampedFc
            }
            let q = items[i].spec.q
            let clampedQ = min(max(q, EQConstants.qRange.lowerBound), EQConstants.qRange.upperBound)
            if clampedQ != q {
                notes.append("Фильтр \(n): Q \(EQFormat.compact(q)) → \(EQFormat.compact(clampedQ))")
                items[i].spec.q = clampedQ
            }
        }
        // C3: противонаправленная пара
        var paired = Set<Int>()
        for i in items.indices where abs(items[i].spec.gainDB) > EQConstants.singleFilterLimitDB && !paired.contains(i) {
            let gi = items[i].spec.gainDB
            let fi = items[i].spec.freqHz
            let partner = items.indices.filter { j in
                j != i && !paired.contains(j) && items[j].spec.gainDB * gi < 0
                    && abs(items[j].spec.gainDB) >= EQConstants.pairPartnerMinDB
                    && abs(log2(fi / items[j].spec.freqHz)) <= EQConstants.pairMaxOctaves
            }.min { abs(log2(fi / items[$0].spec.freqHz)) < abs(log2(fi / items[$1].spec.freqHz)) }
            guard let j = partner else { continue }
            let s = EQConstants.singleFilterLimitDB / max(abs(gi), abs(items[j].spec.gainDB))
            let (a, b) = items[i].number < items[j].number ? (items[i], items[j]) : (items[j], items[i])
            notes.append("Фильтры \(a.number) и \(b.number) (\(EQFormat.number(a.spec.gainDB, plus: true)) / "
                + "\(EQFormat.number(b.spec.gainDB, plus: true)) дБ) — противонаправленная пара, "
                + "ослаблены ×\(EQFormat.number(s, digits: 2))")
            items[i].spec.gainDB *= s
            items[j].spec.gainDB *= s
            paired.formUnion([i, j])
        }
        // C4: одиночный фильтр
        for i in items.indices where abs(items[i].spec.gainDB) > EQConstants.singleFilterLimitDB {
            let g = items[i].spec.gainDB
            let limited = g > 0 ? EQConstants.singleFilterLimitDB : -EQConstants.singleFilterLimitDB
            notes.append("Фильтр \(items[i].number): \(EQFormat.number(g, plus: true)) → \(EQFormat.number(limited, plus: true)) дБ")
            items[i].spec.gainDB = limited
        }
        // C5: не больше 10, по наибольшему |g|, при равенстве — меньший номер; порядок файла сохраняется
        if items.count > EQConstants.maxCorrectionFilters {
            let keep = Set(items.indices.sorted {
                abs(items[$0].spec.gainDB) != abs(items[$1].spec.gainDB)
                    ? abs(items[$0].spec.gainDB) > abs(items[$1].spec.gainDB) : items[$0].number < items[$1].number
            }.prefix(EQConstants.maxCorrectionFilters))
            notes.append("Оставлено \(EQConstants.maxCorrectionFilters) фильтров из \(items.count) — с наибольшим усилением")
            items = items.indices.filter(keep.contains).map { items[$0] }
        }
        // C6: собственный подъём коррекции. В дБ шелф масштабируется не строго линейно — повторяем, пока не ≤ 10.
        let boost = Preamp.maxBoost(items.map { Section($0.spec) })
        if boost > EQConstants.correctionBoostLimitDB {
            var factor = 1.0
            var current = boost
            for _ in 0..<5 where current > EQConstants.correctionBoostLimitDB + 1e-6 {
                let s = EQConstants.correctionBoostLimitDB / current
                for i in items.indices { items[i].spec.gainDB *= s }
                factor *= s
                current = Preamp.maxBoost(items.map { Section($0.spec) })
            }
            notes.append("Коррекция ослаблена ×\(EQFormat.number(factor, digits: 2)): подъём \(EQFormat.db(boost)) больше 10")
        }
        return (items.map(\.spec), notes)
    }

    // MARK: - Коррекция целиком

    public static func correction(text: String, source: CorrectionSource) throws -> Correction {
        let parsed = try parse(text)
        let clamped = clamp(parsed.filters)
        return Correction(source: source, filters: clamped.filters, declaredPreampDB: parsed.declaredPreampDB,
                          clampNotes: parsed.notes + clamped.notes)
    }

    /// Вставленный текст или файл.
    public static func imported(text: String, name: String) throws -> Correction {
        try correction(text: text, source: .imported(name: name, text: text))
    }

    /// Встроенный ParametricEQ.txt из ресурсов пакета.
    public static func builtin(_ id: String) throws -> Correction {
        if id.hasPrefix("rtings-") {
            guard let entry = RtingsCatalog.entry(id: id) else { throw AutoEQError.missingBuiltin(id) }
            return try correction(text: entry.parametricText, source: .builtin(id: id))
        }
        guard let url = Bundle.module.url(forResource: id, withExtension: "txt", subdirectory: "AutoEQ") else {
            throw AutoEQError.missingBuiltin(id)
        }
        return try correction(text: try String(contentsOf: url, encoding: .utf8), source: .builtin(id: id))
    }

    /// Текст файла: UTF-8, затем Windows-1251; нули в данных — не текст.
    public static func decodeFile(_ data: Data) throws -> String {
        guard !data.contains(0) else { throw AutoEQError.notText }
        if let text = String(data: data, encoding: .utf8) { return text }
        if let text = String(data: data, encoding: .windowsCP1251) { return text }
        throw AutoEQError.notText
    }
}
