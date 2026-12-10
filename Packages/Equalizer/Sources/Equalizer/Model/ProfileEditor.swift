import Foundation

/// С чего начать новый профиль.
public enum ProfileStart: Sendable, Hashable {
    /// «Копия текущего»: вкус, ручные полосы, коррекция AutoEQ, тонкомпенсация, кроссфид и «Громче» активного профиля.
    case copyOfCurrent
    /// «Ровный»: всё по нулям («Громче» выключено).
    case flat
    /// Из пресета: имя, вид и десять ручных полос пресета; остальное — по нулям.
    case preset(EQPreset)
}

/// Как новый профиль выбирается.
public enum ProfileBinding: Sendable, Hashable {
    /// «Для этого выхода»: выход запоминает профиль, при подключении он включается сам.
    case thisOutput
    /// «Вручную»: профиль включён до отключения выхода, выход помнит прежний; дальше — выбором в списке.
    case manual
}

/// Свои профили (план 10, часть 3): чистые операции над документом. Встроенные («Без обработки», «Наушники»,
/// «Машина») не переименовываются и не удаляются — только «Сбросить»; удаление — `RouteResolver.deleteProfile`.
public enum ProfileEditor {
    public static let defaultName = "Мой профиль"

    /// Имя без повторов (без учёта регистра и пробелов по краям): «Мой профиль», «Мой профиль 2», «Мой профиль 3».
    /// Пустое — имя по умолчанию. excluding — id переименовываемого профиля (его имя не мешает самому себе).
    public static func uniqueName(_ wanted: String, in document: EQDocument, excluding id: String? = nil) -> String {
        let trimmed = wanted.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? defaultName : trimmed
        let taken = Set(document.profiles.filter { $0.id != id }.map { key($0.name) })
        guard taken.contains(key(base)) else { return base }
        var n = 2
        while taken.contains(key("\(base) \(n)")) { n += 1 }
        return "\(base) \(n)"
    }

    /// Новый свой профиль. Вид — как у текущего; копия «Без обработки» и «Ровный» берут вид по выходу
    /// (иначе профиль нельзя было бы править). Кроссфид: копия — как у текущего (не тронут — и у копии по выходу),
    /// «Ровный» — по выходу. «Громче»: копия — как у текущего, «Ровный» и пресет — выключено.
    public static func make(id: String, name: String, start: ProfileStart, current: EQProfile,
                            output: RouteKind) -> EQProfile {
        let byOutput: ProfileKind = switch output {
        case .headphones: .headphones
        case .car: .car
        case .speaker, .other: .speaker
        }
        switch start {
        case .copyOfCurrent:
            return EQProfile(id: id, name: name, kind: current.kind == .flat ? byOutput : current.kind, builtin: false,
                             correction: current.correction, taste: current.taste, loudness: current.loudness,
                             lastTest: nil, manual: current.manual, crossfeed: current.crossfeed, louder: current.louder)
        case .flat:
            return EQProfile(id: id, name: name, kind: byOutput, builtin: false)
        case .preset(let preset):
            return EQProfile(id: id, name: name, kind: preset.kind, builtin: false, manual: preset.manual)
        }
    }

    /// Переименовать свой профиль; встроенный и пустое имя — без изменений.
    public static func rename(_ id: String, to name: String, in input: EQDocument) -> EQDocument {
        guard let i = input.profiles.firstIndex(where: { $0.id == id }), !input.profiles[i].builtin,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return input }
        var document = input
        document.profiles[i].name = uniqueName(name, in: input, excluding: id)
        return document
    }

    /// Копия профиля рядом с ним: те же настройки, имя с номером («Ночь 2»). Копия «Без обработки» не нужна — nil.
    public static func duplicate(_ id: String, newID: String, in input: EQDocument) -> (EQDocument, String)? {
        guard let i = input.profiles.firstIndex(where: { $0.id == id }), input.profiles[i].kind != .flat else { return nil }
        var copy = input.profiles[i]
        copy.id = newID
        copy.name = uniqueName(copy.name, in: input)
        copy.builtin = false
        var document = input
        document.profiles.insert(copy, at: i + 1)
        return (document, newID)
    }

    /// «Сбросить» встроенный: исходные настройки, id и имя те же. Свой профиль не трогает.
    public static func reset(_ id: String, in input: EQDocument) -> EQDocument {
        guard let i = input.profiles.firstIndex(where: { $0.id == id }), input.profiles[i].builtin,
              let original = [EQProfile.flat, .headphones, .car].first(where: { $0.id == id }) else { return input }
        var document = input
        document.profiles[i] = original
        return document
    }

    /// Новый id: «p-» и 8 знаков UUID.
    public static func newID() -> String { "p-" + UUID().uuidString.prefix(8).lowercased() }

    private static func key(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
