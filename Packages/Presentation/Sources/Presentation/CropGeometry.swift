import CoreGraphics

/// Обрезка до квадрата (план 04, `CropView`): картинка заполняет квадратную рамку (aspect fill), пользователь
/// увеличивает (`scale` ≥ 1) и сдвигает (`offset`, в точках вида). Рамка всегда целиком на картинке.
public enum CropGeometry {
    public static let maxScale: CGFloat = 5

    public static func clampedScale(_ scale: CGFloat) -> CGFloat {
        min(max(scale, 1), maxScale)
    }

    /// Точек вида на пиксель картинки при этом увеличении.
    static func factor(imageSize: CGSize, viewport: CGFloat, scale: CGFloat) -> CGFloat {
        viewport / min(imageSize.width, imageSize.height) * clampedScale(scale)
    }

    /// Сдвиг, при котором картинка не уходит из рамки: не больше половины лишнего по каждой оси.
    public static func clampedOffset(imageSize: CGSize, viewport: CGFloat, scale: CGFloat, offset: CGSize) -> CGSize {
        let k = factor(imageSize: imageSize, viewport: viewport, scale: scale)
        let spareX = max(0, (imageSize.width * k - viewport) / 2)
        let spareY = max(0, (imageSize.height * k - viewport) / 2)
        return CGSize(width: min(max(offset.width, -spareX), spareX), height: min(max(offset.height, -spareY), spareY))
    }

    /// Квадрат в пикселях картинки, который виден в рамке.
    public static func cropRect(imageSize: CGSize, viewport: CGFloat, scale: CGFloat, offset: CGSize) -> CGRect {
        let k = factor(imageSize: imageSize, viewport: viewport, scale: scale)
        let shift = clampedOffset(imageSize: imageSize, viewport: viewport, scale: scale, offset: offset)
        let originX = (viewport - imageSize.width * k) / 2 + shift.width
        let originY = (viewport - imageSize.height * k) / 2 + shift.height
        let side = viewport / k
        return CGRect(x: -originX / k, y: -originY / k, width: side, height: side)
    }
}
