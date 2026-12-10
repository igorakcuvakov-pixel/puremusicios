import Equalizer
import Foundation

/// Example A спеки: строки AutoEQ, секции и маршрут AirPods.
enum ExampleA {
    static let autoEQ = """
    Preamp: -3.3 dB
    Filter 1: ON LSC Fc 105 Hz Gain 0.5 dB Q 0.70
    Filter 2: ON PK Fc 427 Hz Gain -2.6 dB Q 0.80
    Filter 3: ON PK Fc 2400 Hz Gain 3.0 dB Q 2.00
    Filter 4: ON PK Fc 5600 Hz Gain -3.4 dB Q 3.50
    Filter 5: ON PK Fc 8200 Hz Gain 2.5 dB Q 2.00
    Filter 6: ON HSC Fc 10000 Hz Gain -1.8 dB Q 0.70
    """
    static let filters: [FilterSpec] = [
        FilterSpec(kind: .lowShelf, freqHz: 105, gainDB: 0.5, q: 0.7),
        FilterSpec(kind: .peak, freqHz: 427, gainDB: -2.6, q: 0.8),
        FilterSpec(kind: .peak, freqHz: 2400, gainDB: 3.0, q: 2.0),
        FilterSpec(kind: .peak, freqHz: 5600, gainDB: -3.4, q: 3.5),
        FilterSpec(kind: .peak, freqHz: 8200, gainDB: 2.5, q: 2.0),
        FilterSpec(kind: .highShelf, freqHz: 10_000, gainDB: -1.8, q: 0.7),
    ]
    static var correction: [Section] { filters.map(Section.init) }
    static let taste = [Section(.lowShelf, 105, 4, q: 0.7), Section(.highShelf, 3000, -1, q: 0.7)]
    static let loudness = Section(.firstOrderLowShelf, 130, 6.24, q: 0)
    static var all: [Section] { correction + taste + [loudness] }

    static var profile: EQProfile {
        EQProfile(id: "p-5c1e0a7e", name: "AirPods Pro 2", kind: .headphones, builtin: false,
                  correction: Correction(source: .builtin(id: "airpods-pro-2"), filters: filters,
                                         declaredPreampDB: -3.3, clampNotes: []),
                  taste: Taste(bassDB: 4, trebleDB: -1), loudness: true)
    }
}
