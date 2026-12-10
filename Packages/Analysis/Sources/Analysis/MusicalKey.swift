import Foundation

/// Тональность: тоника (0 = C … 11 = B) и лад. Совместимость — по колесу Камелота (спека миксапов §3.7).
public struct MusicalKey: Hashable, Sendable, Codable {
    public enum Mode: String, Hashable, Sendable, Codable {
        case major, minor
    }

    public var pitchClass: Int
    public var mode: Mode

    public init(pitchClass: Int, mode: Mode) {
        self.pitchClass = ((pitchClass % 12) + 12) % 12
        self.mode = mode
    }

    private static let names = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]

    /// «C», «Am», «F♯m».
    public var name: String {
        Self.names[pitchClass] + (mode == .minor ? "m" : "")
    }

    /// Номер и буква на колесе Камелота: C = 8B, Am = 8A.
    public var camelot: Camelot {
        let majorPC = mode == .major ? pitchClass : (pitchClass + 3) % 12
        return Camelot(number: (majorPC * 7 + 7) % 12 + 1, minor: mode == .minor)
    }

    /// Тональность после сдвига на `semitones` полутонов (+1 полутон = +7 по номеру Камелота).
    public func shifted(by semitones: Int) -> MusicalKey {
        MusicalKey(pitchClass: pitchClass + semitones, mode: mode)
    }

    /// Совместимы по Камелоту: тот же номер (и параллельная буква) или ±1 с той же буквой.
    public func isCompatible(with other: MusicalKey) -> Bool {
        let a = camelot, b = other.camelot
        if a.number == b.number { return true }
        let d = ((a.number - b.number) % 12 + 12) % 12
        return a.minor == b.minor && (d == 1 || d == 11)
    }

    /// Наименьший по модулю сдвиг этой тональности (полутоны, −6…+6), после которого она совместима с `other`.
    /// При равном модуле — вверх.
    public func smallestCompatibleShift(to other: MusicalKey) -> Int {
        for magnitude in 0...6 {
            for s in [magnitude, -magnitude] where shifted(by: s).isCompatible(with: other) {
                return s
            }
        }
        return 0
    }

    /// Сдвиг (−6…+6) до того же номера Камелота: s = 7·d mod 12, приведённый к ближайшему.
    public func exactMatchShift(to other: MusicalKey) -> Int {
        let d = ((other.camelot.number - camelot.number) % 12 + 12) % 12
        var s = (7 * d) % 12
        if s > 6 { s -= 12 }
        return s
    }
}

public struct Camelot: Hashable, Sendable {
    /// 1…12.
    public var number: Int
    /// A — минор, B — мажор.
    public var minor: Bool

    public init(number: Int, minor: Bool) {
        self.number = number
        self.minor = minor
    }

    /// «8A», «10B».
    public var code: String { "\(number)\(minor ? "A" : "B")" }
}
