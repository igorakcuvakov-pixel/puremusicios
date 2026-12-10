import CoreGraphics
import Foundation

/// Цвет обложки для «Сцены обложки» (редизайн A): доминирующий цвет картинки и оттенки фона, плашек и подписей
/// из него. Считается вне главного потока (`CoverCache`), один раз на обложку.
public enum CoverPalette {
    public struct RGB: Equatable, Hashable, Sendable {
        public var red: Double
        public var green: Double
        public var blue: Double

        public init(red: Double, green: Double, blue: Double) {
            self.red = red
            self.green = green
            self.blue = blue
        }
    }

    /// Оттенок, насыщенность, яркость: 0…1.
    public struct HSB: Equatable, Sendable {
        public var hue: Double
        public var saturation: Double
        public var brightness: Double

        public init(hue: Double, saturation: Double, brightness: Double) {
            self.hue = hue
            self.saturation = saturation
            self.brightness = brightness
        }
    }

    /// Цвета сцены из одного доминирующего (пропорции — по макету A: #3b170b фон, #5a2412 плашки, #f7c9b6 подписи…).
    public struct Scene: Equatable, Sendable {
        /// Фон «Сейчас играет».
        public var background: RGB
        /// Круглые кнопки, плитки, капсула радио.
        public var surface: RGB
        /// Дорожка прогресса, тёмная кнопка карточки.
        public var track: RGB
        /// Светлые подписи (исполнитель, текст плиток).
        public var text: RGB
        /// Время и подпись качества.
        public var muted: RGB
        /// Карточка «Моя волна» и её круги.
        public var hero: RGB
        public var heroRing: RGB
        public var heroDot: RGB
        /// Текст на белой кнопке «Слушать».
        public var ink: RGB
    }

    /// Цвет макета A (#d85a30): когда обложки нет.
    public static let fallback = RGB(red: 0xd8 / 255, green: 0x5a / 255, blue: 0x30 / 255)

    /// Сторона уменьшенной копии для подсчёта.
    static let side = 24
    static let buckets = 12

    /// Доминирующий цвет: картинка уменьшается до 24×24, пиксели раскладываются по 12 оттенкам и «серым»; у цветного
    /// пикселя вес — насыщенность × яркость (живые цвета побеждают фон), у серого — малый. Побеждает самая тяжёлая
    /// корзина, ответ — её средний цвет. Прозрачная или пустая картинка — nil.
    public static func dominant(_ image: CGImage) -> RGB? {
        let side = Self.side
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        var weight = [Double](repeating: 0, count: buckets + 1)
        var sums = [RGB](repeating: RGB(red: 0, green: 0, blue: 0), count: buckets + 1)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Double(pixels[i + 3]) / 255
            guard alpha > 0.5 else { continue }
            let rgb = RGB(red: Double(pixels[i]) / 255 / alpha, green: Double(pixels[i + 1]) / 255 / alpha,
                          blue: Double(pixels[i + 2]) / 255 / alpha)
            let hsb = hsb(rgb)
            let gray = hsb.saturation < 0.18 || hsb.brightness < 0.12
            let bucket = gray ? buckets : min(buckets - 1, Int(hsb.hue * Double(buckets)))
            let w = gray ? 0.04 : hsb.saturation * hsb.brightness + 0.04
            weight[bucket] += w
            sums[bucket].red += rgb.red * w
            sums[bucket].green += rgb.green * w
            sums[bucket].blue += rgb.blue * w
        }
        guard let best = weight.indices.max(by: { weight[$0] < weight[$1] }), weight[best] > 0 else { return nil }
        let w = weight[best]
        return RGB(red: min(1, sums[best].red / w), green: min(1, sums[best].green / w), blue: min(1, sums[best].blue / w))
    }

    /// Оттенки сцены: тот же оттенок, насыщенность не больше 0,85 (серая обложка — серая сцена), яркость по макету.
    public static func scene(_ color: RGB) -> Scene {
        let base = hsb(color)
        let s = min(base.saturation, 0.85)
        func shade(_ saturation: Double, _ brightness: Double) -> RGB {
            rgb(HSB(hue: base.hue, saturation: saturation, brightness: brightness))
        }
        return Scene(background: shade(s, 0.23), surface: shade(s, 0.35), track: shade(s, 0.43),
                     text: shade(s * 0.32, 0.97), muted: shade(s * 0.6, 0.94), hero: shade(s, 0.56),
                     heroRing: shade(s * 0.95, 0.77), heroDot: shade(s * 0.6, 0.94), ink: shade(s, 0.29))
    }

    public static func hsb(_ c: RGB) -> HSB {
        let maxValue = max(c.red, c.green, c.blue)
        let minValue = min(c.red, c.green, c.blue)
        let delta = maxValue - minValue
        var hue = 0.0
        if delta > 0 {
            if maxValue == c.red {
                hue = (c.green - c.blue) / delta
            } else if maxValue == c.green {
                hue = 2 + (c.blue - c.red) / delta
            } else {
                hue = 4 + (c.red - c.green) / delta
            }
            hue /= 6
            if hue < 0 { hue += 1 }
        }
        return HSB(hue: hue, saturation: maxValue > 0 ? delta / maxValue : 0, brightness: maxValue)
    }

    public static func rgb(_ c: HSB) -> RGB {
        let h = (c.hue - c.hue.rounded(.down)) * 6
        let i = Int(h) % 6
        let f = h - Double(Int(h))
        let v = c.brightness
        let p = v * (1 - c.saturation)
        let q = v * (1 - c.saturation * f)
        let t = v * (1 - c.saturation * (1 - f))
        return switch i {
        case 0: RGB(red: v, green: t, blue: p)
        case 1: RGB(red: q, green: v, blue: p)
        case 2: RGB(red: p, green: v, blue: t)
        case 3: RGB(red: p, green: q, blue: v)
        case 4: RGB(red: t, green: p, blue: v)
        default: RGB(red: v, green: p, blue: q)
        }
    }
}
