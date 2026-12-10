import CoreGraphics
import Foundation
import ImageIO

/// Квадратная обложка: экран блокировки, Пункт управления, Dynamic Island и строки показывают картинку как есть, и кадр
/// YouTube 16:9 там — прямоугольник, часто с чёрными полями вокруг квадратной обложки альбома.
///
/// Правило одно для всех путей (новая обложка, обложка потока в «Сейчас играет», разовый проход по библиотеке):
/// 1. Срезать ровные почти чёрные поля со всех четырёх сторон. Поле — линия во всю ширину (высоту), где почти все точки
///    почти чёрные: самый яркий канал ≤ 24 из 255 (чёрный видео 16 и шум сжатия — тоже поле), средняя ≤ 20.
///    Поля видео симметричны: с двух сторон оси срезается меньшее из двух — тёмный край рисунка с одной стороны
///    полем не считается.
/// 2. Не резать в тёмный рисунок: больше 60 % оси в полях или меньше 40 % меньшей стороны в остатке — картинка как
///    есть; первая линия за полем должна быть рисунком (светлее порога хотя бы половина точек), иначе это рисунок
///    на чёрном фоне, и по этой оси не режем.
/// 3. Остаток не квадрат (стороны отличаются больше чем на 2 %) — квадрат по центру по меньшей стороне.
///
/// Чистые функции над CGImage, без UIKit: вызывать вне главного потока.
public enum SquareCover {
    /// Почти чёрная точка: самый яркий канал не больше этого.
    static let darkLevel: UInt8 = 24
    /// Линия — поле: почти чёрных точек не меньше 97 % (шум и «звон» JPEG прощаются) и средняя яркость ≤ 20.
    static let borderShare = 0.97
    static let borderMean = 20.0
    /// Первая линия за полем — рисунок: светлее порога хотя бы половина точек.
    static let edgeShare = 0.5
    /// Поля съели бы больше 60 % оси или оставили меньше 40 % меньшей стороны — не режем вовсе.
    static let maxTrimShare = 0.6
    static let minKeepShare = 0.4
    /// Стороны отличаются не больше чем на 2 % — уже квадрат.
    static let squareTolerance = 0.02
    /// Сколько точек линии смотреть (равномерно): тонкая деталь тёмного рисунка не теряется, длинная линия не дорогая.
    static let samplesPerLine = 512
    /// Меньше этого по стороне — полей не ищем, только квадрат по центру.
    static let minSideForTrim = 16

    /// Что вырезать из картинки: квадрат в пикселях (начало — левый верхний угол, как у `CGImage.cropping(to:)`)
    /// или nil — картинка уже квадрат без полей, трогать нечего.
    public static func cropRect(for image: CGImage) -> CGRect? {
        guard let pixels = Pixels(image) else {
            return centerSquare(width: image.width, height: image.height, force: false)
        }
        return cropRect(pixels)
    }

    /// Квадрат из картинки; трогать нечего — та же картинка.
    public static func squared(_ image: CGImage) -> CGImage {
        guard let rect = cropRect(for: image) else { return image }
        return image.cropping(to: rect) ?? image
    }

    /// Файл → квадрат не больше `maxPixels` по стороне (декод ImageIO сразу в размер, без ленивого декода при
    /// отрисовке). Меньшие картинки не растягивает. Нет файла или битый — nil.
    public static func decodeSquare(url: URL, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        return decodeSquare(source, maxPixels: maxPixels)
    }

    /// Байты → квадрат не больше `maxPixels` по стороне. Битые байты — nil.
    public static func decodeSquare(data: Data, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        return decodeSquare(source, maxPixels: maxPixels)
    }

    static func decodeSquare(_ source: CGImageSource, maxPixels: Int) -> CGImage? {
        guard CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else { return nil }
        // Квадрат выйдет по меньшей стороне: декодируем так, чтобы она была ≤ maxPixels (сколько позволяет исходник).
        let longSide = max(width, height)
        let shortSide = max(1, min(width, height))
        let target = min(longSide, max(1, maxPixels) * longSide / shortSide)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: target,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let square = squared(image)
        return fitted(square, maxPixels: maxPixels)
    }

    /// Уменьшить так, чтобы большая сторона была ≤ maxPixels (высокое качество). Меньшие не растягивает.
    public static func fitted(_ image: CGImage, maxPixels: Int) -> CGImage {
        let longSide = max(image.width, image.height)
        guard longSide > maxPixels, maxPixels > 0 else { return image }
        let scale = Double(maxPixels) / Double(longSide)
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return image
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    // MARK: - Разбор

    static func cropRect(_ pixels: Pixels) -> CGRect? {
        let (w, h) = (pixels.width, pixels.height)
        var vertical = 0      // срезать сверху и снизу
        var horizontal = 0    // слева и справа
        if min(w, h) >= minSideForTrim {
            let top = run(count: h) { pixels.isBorderRow($0) }
            if top < h {      // вся картинка почти чёрная — полей нет, есть только чёрная картинка
                let bottom = run(count: h) { pixels.isBorderRow(h - 1 - $0) }
                let left = run(count: w) { pixels.isBorderColumn($0) }
                let right = run(count: w) { pixels.isBorderColumn(w - 1 - $0) }
                vertical = min(top, bottom)
                horizontal = min(left, right)
            }
            let keptW = w - 2 * horizontal
            let keptH = h - 2 * vertical
            if Double(2 * vertical) > maxTrimShare * Double(h) || Double(2 * horizontal) > maxTrimShare * Double(w)
                || Double(min(keptW, keptH)) < minKeepShare * Double(min(w, h)) {
                vertical = 0
                horizontal = 0
            }
            // Край за полем — рисунок? Ось, где нет, не режем; тогда другую проверяем заново во всю длину.
            let verticalOK = vertical == 0 || pixels.rowEdgesAreArt(vertical, columns: horizontal..<(w - horizontal))
            let horizontalOK = horizontal == 0 || pixels.columnEdgesAreArt(horizontal, rows: vertical..<(h - vertical))
            if !verticalOK { vertical = 0 }
            if !horizontalOK { horizontal = 0 }
            if verticalOK != horizontalOK {
                if vertical > 0, !pixels.rowEdgesAreArt(vertical, columns: 0..<w) { vertical = 0 }
                if horizontal > 0, !pixels.columnEdgesAreArt(horizontal, rows: 0..<h) { horizontal = 0 }
            }
        }
        let content = (x: horizontal, y: vertical, width: w - 2 * horizontal, height: h - 2 * vertical)
        let trimmed = vertical > 0 || horizontal > 0
        guard let square = centerSquare(width: content.width, height: content.height, force: trimmed) else { return nil }
        return square.offsetBy(dx: CGFloat(content.x), dy: CGFloat(content.y))
    }

    /// Квадрат по центру; nil — уже квадрат (с допуском 2 %), если не `force`.
    static func centerSquare(width: Int, height: Int, force: Bool) -> CGRect? {
        guard width > 0, height > 0 else { return nil }
        if !force, Double(abs(width - height)) <= squareTolerance * Double(max(width, height)) { return nil }
        let side = min(width, height)
        return CGRect(x: (width - side) / 2, y: (height - side) / 2, width: side, height: side)
    }

    /// Сколько подряд линий с края — поле.
    static func run(count: Int, isBorder: (Int) -> Bool) -> Int {
        var n = 0
        while n < count, isBorder(n) { n += 1 }
        return n
    }

    /// Точки картинки RGBA8 (sRGB), строка 0 — верх.
    struct Pixels {
        let width: Int
        let height: Int
        let bytes: [UInt8]

        init(width: Int, height: Int, bytes: [UInt8]) {
            self.width = width
            self.height = height
            self.bytes = bytes
        }

        init?(_ image: CGImage) {
            let (w, h) = (image.width, image.height)
            guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
            var bytes = [UInt8](repeating: 0, count: w * h * 4)
            let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                              bytesPerRow: w * 4, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                    return false
                }
                context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            guard drawn else { return nil }
            self.init(width: w, height: h, bytes: bytes)
        }

        func level(_ x: Int, _ y: Int) -> UInt8 {
            let i = (y * width + x) * 4
            return max(bytes[i], bytes[i + 1], bytes[i + 2])
        }

        /// Счёт по линии: сколько точек смотрели, сколько почти чёрных, сумма яркостей. Точки — равномерно по
        /// отрезку, не больше samplesPerLine; без промежуточных массивов (проход по библиотеке смотрит тысячи линий).
        struct LineStats {
            var count = 0
            var dark = 0
            var sum = 0
            var isBorder: Bool {
                count > 0 && Double(dark) >= SquareCover.borderShare * Double(count)
                    && Double(sum) / Double(count) <= SquareCover.borderMean
            }
            var isArt: Bool { count > 0 && Double(count - dark) >= SquareCover.edgeShare * Double(count) }
        }

        func stats(row y: Int, _ columns: Range<Int>) -> LineStats {
            stats(start: y * width, step: 1, columns)
        }

        func stats(column x: Int, _ rows: Range<Int>) -> LineStats {
            stats(start: x, step: width, rows)
        }

        /// Точка i отрезка — пиксель start + i·step.
        private func stats(start: Int, step: Int, _ range: Range<Int>) -> LineStats {
            var result = LineStats()
            let length = range.count
            guard length > 0 else { return result }
            let n = min(length, SquareCover.samplesPerLine)
            bytes.withUnsafeBufferPointer { buffer in
                for k in 0..<n {
                    let i = (start + (range.lowerBound + k * length / n) * step) * 4
                    let level = max(buffer[i], buffer[i + 1], buffer[i + 2])
                    if level <= SquareCover.darkLevel { result.dark += 1 }
                    result.sum += Int(level)
                }
            }
            result.count = n
            return result
        }

        func isBorderRow(_ y: Int) -> Bool { stats(row: y, 0..<width).isBorder }
        func isBorderColumn(_ x: Int) -> Bool { stats(column: x, 0..<height).isBorder }

        /// Первые линии за полями сверху и снизу (с запасом в две линии на «звон» сжатия) — рисунок.
        func rowEdgesAreArt(_ inset: Int, columns: Range<Int>) -> Bool {
            let inner = inset..<(height - inset)
            let top = (0..<3).map { inset + $0 }.filter(inner.contains)
            let bottom = (0..<3).map { height - 1 - inset - $0 }.filter(inner.contains)
            return top.contains { stats(row: $0, columns).isArt } && bottom.contains { stats(row: $0, columns).isArt }
        }

        /// То же для полей слева и справа.
        func columnEdgesAreArt(_ inset: Int, rows: Range<Int>) -> Bool {
            let inner = inset..<(width - inset)
            let left = (0..<3).map { inset + $0 }.filter(inner.contains)
            let right = (0..<3).map { width - 1 - inset - $0 }.filter(inner.contains)
            return left.contains { stats(column: $0, rows).isArt } && right.contains { stats(column: $0, rows).isArt }
        }
    }
}

/// Декод картинок обложек (HEIC) — на своей последовательной очереди, а не на пуле Swift Concurrency: синхронный кодек
/// не занимает потоки пула. В Симуляторе программный HEVC при нескольких одновременных декодах встаёт намертво, и с ним
/// весь пул (строки, «Сейчас играет», экран блокировки, «Итоги»); по одному — идёт. На телефоне — порядок без
/// лишних потоков: картинка 200 px декодируется за миллисекунды.
public enum CoverDecoding {
    #if os(iOS) && !targetEnvironment(simulator)
    static let queue = DispatchQueue(label: "plastinka.cover-decode", qos: .userInitiated, attributes: .concurrent)
    static let limit = DispatchSemaphore(value: 3)
    #else
    static let queue = DispatchQueue(label: "plastinka.cover-decode", qos: .userInitiated)
    #endif

    public static func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async {
                #if os(iOS) && !targetEnvironment(simulator)
                limit.wait()
                defer { limit.signal() }
                #endif
                continuation.resume(returning: work())
            }
        }
    }
}
