import SwiftUI
import Presentation

extension Color {
    /// `cover.tint_hex` → цвет подложки стиля B.
    init?(hex: String) {
        guard let c = Formatting.rgb(hex: hex) else { return nil }
        self.init(red: c.red, green: c.green, blue: c.blue)
    }
}

extension Color {
    /// Цвет сцены обложки (`CoverPalette`).
    init(_ rgb: CoverPalette.RGB) {
        self.init(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }
}
