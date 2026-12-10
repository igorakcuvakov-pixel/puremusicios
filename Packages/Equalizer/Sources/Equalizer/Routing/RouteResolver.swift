import Foundation

/// Текущий выход звука (`AVAudioSession.currentRoute.outputs.first`).
public struct RouteOutput: Sendable, Equatable {
    public var portType: String
    public var portName: String
    public var uid: String

    public init(portType: String, portName: String, uid: String) {
        self.portType = portType
        self.portName = portName
        self.uid = uid
    }

    public static let carAudio = "CarAudio"
    public static let speaker = "Speaker"
    /// Наушники по типу порта: A2DP, LE, HFP, проводные, USB.
    public static let headphoneTypes: Set<String> = ["BluetoothA2DPOutput", "BluetoothLE", "BluetoothHFP", "Headphones", "USBAudio"]

    public var key: RouteKey { RouteKey(portType: portType, uid: uid) }

    public var kind: RouteKind {
        if portType == Self.carAudio { return .car }
        if Self.headphoneTypes.contains(portType) { return .headphones }
        if portType == Self.speaker { return .speaker }
        return .other
    }
}

/// Вопрос пользователю в тосте с кнопками.
public enum RoutePrompt: Sendable, Equatable {
    case sameDevice(label: String, newKey: RouteKey, oldKey: RouteKey)   // правило 4
    case newDevice(label: String, key: RouteKey)                         // правило 5
}

public struct RouteDecision: Sendable, Equatable {
    public var profileID: String
    public var rule: Int
    public var document: EQDocument
    public var prompt: RoutePrompt?
}

/// Правила 1–7 (§3.5 спеки) и правки привязок. Чистая логика.
public enum RouteResolver {
    public static func resolve(_ output: RouteOutput, in input: EQDocument, now: Date) -> RouteDecision {
        var document = input
        let key = output.key
        // 1. Закрепление этого ключа; закрепление другого ключа снимается.
        if let pin = document.pin {
            if pin.key == key, document.profile(pin.profileID) != nil {
                return RouteDecision(profileID: pin.profileID, rule: 1, document: document, prompt: nil)
            }
            document.pin = nil
        }
        // 2. Привязка по portType + uid.
        if let i = document.bindings.firstIndex(where: { $0.key == key }) {
            document.bindings[i].label = output.portName
            document.bindings[i].lastSeen = now
            let id = document.profile(document.bindings[i].profileID) != nil ? document.bindings[i].profileID
                : fallback(for: document.bindings[i].kind)
            return RouteDecision(profileID: id, rule: 2, document: document, prompt: nil)
        }
        // 3. CarPlay — всегда «Машина».
        if output.portType == RouteOutput.carAudio {
            document.bindings.append(RouteBinding(key: key, label: output.portName, kind: .car, profileID: EQProfile.car.id,
                                                  lastSeen: now))
            return RouteDecision(profileID: EQProfile.car.id, rule: 3, document: document, prompt: nil)
        }
        // 4. Тот же тип и имя, другой uid: профиль старой привязки сразу, но спросить.
        if let old = document.bindings.first(where: { $0.key.portType == output.portType && $0.label == output.portName }) {
            return RouteDecision(profileID: old.profileID, rule: 4, document: document,
                                 prompt: .sameDevice(label: output.portName, newKey: key, oldKey: old.key))
        }
        // 5. Новые наушники.
        if output.kind == .headphones {
            document.bindings.append(RouteBinding(key: key, label: output.portName, kind: .headphones,
                                                  profileID: EQProfile.headphones.id,
                                                  modelHint: AutoEQ.modelHint(portName: output.portName), lastSeen: now))
            return RouteDecision(profileID: EQProfile.headphones.id, rule: 5, document: document,
                                 prompt: .newDevice(label: output.portName, key: key))
        }
        // 6. Динамик, 7. прочее (AirPlay, HDMI, LineOut) — без обработки.
        return RouteDecision(profileID: EQProfile.flat.id, rule: output.portType == RouteOutput.speaker ? 6 : 7,
                             document: document, prompt: nil)
    }

    /// Встроенный профиль по виду привязки.
    public static func fallback(for kind: RouteKind) -> String {
        switch kind {
        case .headphones: EQProfile.headphones.id
        case .car: EQProfile.car.id
        case .speaker, .other: EQProfile.flat.id
        }
    }

    /// «Да» на правило 4: у старой привязки меняется ключ.
    public static func confirmSameDevice(newKey: RouteKey, oldKey: RouteKey, in input: EQDocument, now: Date) -> EQDocument {
        var document = input
        if let i = document.bindings.firstIndex(where: { $0.key == oldKey }) {
            document.bindings[i].key = newKey
            document.bindings[i].lastSeen = now
        }
        return document
    }

    /// «Нет» на правило 4: новая привязка с «Наушниками».
    public static func rejectSameDevice(_ output: RouteOutput, in input: EQDocument, now: Date) -> EQDocument {
        var document = input
        document.bindings.append(RouteBinding(key: output.key, label: output.portName, kind: .headphones,
                                              profileID: EQProfile.headphones.id,
                                              modelHint: AutoEQ.modelHint(portName: output.portName), lastSeen: now))
        return document
    }

    /// «Это машина» — один раз и навсегда для uid; выключение возвращает «Наушники».
    public static func markCar(_ key: RouteKey, isCar: Bool, in input: EQDocument) -> EQDocument {
        var document = input
        if let i = document.bindings.firstIndex(where: { $0.key == key }) {
            document.bindings[i].kind = isCar ? .car : .headphones
            document.bindings[i].profileID = isCar ? EQProfile.car.id : EQProfile.headphones.id
        }
        return document
    }

    /// Закрепить профиль до отключения этого выхода.
    public static func pin(_ profileID: String, for output: RouteOutput, in input: EQDocument) -> EQDocument {
        var document = input
        document.pin = Pin(key: output.key, profileID: profileID)
        return document
    }

    /// Сменить привязку выхода (создать, если её нет).
    public static func bind(_ profileID: String, for output: RouteOutput, in input: EQDocument, now: Date) -> EQDocument {
        var document = input
        document.pin = nil
        if let i = document.bindings.firstIndex(where: { $0.key == output.key }) {
            document.bindings[i].profileID = profileID
            document.bindings[i].lastSeen = now
        } else {
            document.bindings.append(RouteBinding(key: output.key, label: output.portName, kind: output.kind,
                                                  profileID: profileID, lastSeen: now))
        }
        return document
    }

    /// Удалить профиль: привязки — на встроенный по виду, закрепление снимается. Возвращает подписи перенесённых.
    public static func deleteProfile(_ id: String, in input: EQDocument) -> (document: EQDocument, moved: [String]) {
        var document = input
        guard let profile = document.profile(id), !profile.builtin else { return (document, []) }
        document.profiles.removeAll { $0.id == id }
        var moved: [String] = []
        for i in document.bindings.indices where document.bindings[i].profileID == id {
            document.bindings[i].profileID = fallback(for: document.bindings[i].kind)
            moved.append(document.bindings[i].label)
        }
        if document.pin?.profileID == id { document.pin = nil }
        return (document, moved)
    }
}
