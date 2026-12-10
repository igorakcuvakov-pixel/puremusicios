import CoreGraphics
import Foundation
import Testing
@testable import Presentation

/// Цвет обложки для «Сцены обложки»: доминирующий цвет и оттенки сцены.
struct CoverPaletteTests {
    /// Картинка 40×40 из горизонтальных полос: (цвет, доля высоты).
    static func image(_ bands: [(CoverPalette.RGB, Double)]) -> CGImage {
        let side = 40
        let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        var y = 0.0
        for (color, share) in bands {
            context.setFillColor(red: color.red, green: color.green, blue: color.blue, alpha: 1)
            let height = share * Double(side)
            context.fill(CGRect(x: 0, y: y, width: Double(side), height: height))
            y += height
        }
        return context.makeImage()!
    }

    static let orange = CoverPalette.RGB(red: 0.85, green: 0.35, blue: 0.19)
    static let blue = CoverPalette.RGB(red: 0.2, green: 0.3, blue: 0.8)
    static let gray = CoverPalette.RGB(red: 0.5, green: 0.5, blue: 0.5)

    func close(_ a: CoverPalette.RGB?, _ b: CoverPalette.RGB, tolerance: Double = 0.03) -> Bool {
        guard let a else { return false }
        return abs(a.red - b.red) < tolerance && abs(a.green - b.green) < tolerance && abs(a.blue - b.blue) < tolerance
    }

    @Test func biggerVividAreaWins() {
        #expect(close(CoverPalette.dominant(Self.image([(Self.orange, 0.7), (Self.blue, 0.3)])), Self.orange))
        #expect(close(CoverPalette.dominant(Self.image([(Self.orange, 0.25), (Self.blue, 0.75)])), Self.blue))
    }

    @Test func smallVividAccentBeatsGrayBackground() {
        #expect(close(CoverPalette.dominant(Self.image([(Self.gray, 0.85), (Self.orange, 0.15)])), Self.orange))
    }

    @Test func grayCoverGivesGrayAndAGrayScene() {
        let dominant = CoverPalette.dominant(Self.image([(Self.gray, 1)]))
        #expect(close(dominant, Self.gray))
        let scene = CoverPalette.scene(dominant ?? Self.gray)
        #expect(abs(scene.background.red - scene.background.blue) < 0.01)            // без цвета
        #expect(abs(scene.background.red - 0.23) < 0.01)
    }

    @Test func sceneFollowsTheMockupProportions() {
        // Макет A: обложка #d85a30 → фон #3b170b, плашки #5a2412.
        let scene = CoverPalette.scene(CoverPalette.fallback)
        let background = CoverPalette.hsb(scene.background)
        let source = CoverPalette.hsb(CoverPalette.fallback)
        #expect(abs(background.hue - source.hue) < 0.01)
        #expect(abs(background.brightness - 0.23) < 0.01)
        #expect(abs(CoverPalette.hsb(scene.surface).brightness - 0.35) < 0.01)
        #expect(CoverPalette.hsb(scene.text).saturation < 0.35)
        let back = CoverPalette.rgb(CoverPalette.hsb(Self.blue))
        #expect(close(back, Self.blue, tolerance: 0.001))                             // HSB туда и обратно
    }
}
