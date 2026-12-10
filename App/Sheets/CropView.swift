import SwiftUI
import UIKit
import Core
import Presentation

/// Картинка для обрезки и откуда она (для `cover.source`).
struct CropItem: Identifiable {
    let id = UUID()
    let image: UIImage
    let source: CoverSource
}

/// Обрезка до квадрата (план 04): рамка, щипок — увеличить, палец — сдвинуть. Геометрия — `CropGeometry`
/// (Presentation, с тестами). Итог — JPEG q 0,95; HEIC и миниатюру делает CoverStore.
struct CropView: View {
    let item: CropItem
    let onDone: (Data) -> Void
    let onCancel: () -> Void
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var failure: String?

    /// Картинка «вверх ногами не бывает» и не больше 3000 px: пиксели CGImage совпадают с тем, что на экране.
    private var upright: UIImage { item.image }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let side = max(1, min(geo.size.width, geo.size.height) - 32)
                let pixels = Self.pixelSize(upright)
                VStack(spacing: 16) {
                    Spacer(minLength: 0)
                    Image(uiImage: upright)
                        .resizable()
                        .scaledToFill()
                        .frame(width: side, height: side)
                        .scaleEffect(scale)
                        .offset(offset)
                        .frame(width: side, height: side)
                        .clipped()
                        .overlay(Rectangle().strokeBorder(.white.opacity(0.9), lineWidth: 1))
                        .contentShape(Rectangle())
                        .gesture(SimultaneousGesture(
                            MagnifyGesture()
                                .onChanged { value in
                                    scale = CropGeometry.clampedScale(lastScale * value.magnification)
                                    offset = CropGeometry.clampedOffset(imageSize: pixels, viewport: side, scale: scale,
                                                                        offset: offset)
                                }
                                .onEnded { _ in
                                    lastScale = scale
                                    lastOffset = offset
                                },
                            DragGesture()
                                .onChanged { value in
                                    offset = CropGeometry.clampedOffset(
                                        imageSize: pixels, viewport: side, scale: scale,
                                        offset: CGSize(width: lastOffset.width + value.translation.width,
                                                       height: lastOffset.height + value.translation.height))
                                }
                                .onEnded { _ in lastOffset = offset }))
                    Text("Сведи пальцы, чтобы увеличить, и сдвинь картинку в рамке")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    if let failure {
                        Text(failure).font(.footnote).foregroundStyle(.red)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Отмена", action: onCancel)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Готово") { finish(side: side, pixels: pixels) }
                    }
                }
            }
            .navigationTitle("Обрезка")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func finish(side: CGFloat, pixels: CGSize) {
        let rect = CropGeometry.cropRect(imageSize: pixels, viewport: side, scale: scale, offset: offset).integral
        guard let cg = upright.cgImage?.cropping(to: rect),
              let data = UIImage(cgImage: cg).jpegData(compressionQuality: 0.95) else {
            failure = "Не получилось обрезать картинку"
            return
        }
        onDone(data)
    }

    static func pixelSize(_ image: UIImage) -> CGSize {
        guard let cg = image.cgImage else { return CGSize(width: 1, height: 1) }
        return CGSize(width: cg.width, height: cg.height)
    }
}

extension UIImage {
    /// Для обрезки: ориентация «вверх» и большая сторона не больше `maxPixels` (фото с камеры бывают 48 Мп).
    func uprightForCrop(maxPixels: CGFloat = 3_000) -> UIImage {
        let pixels = CGSize(width: size.width * scale, height: size.height * scale)
        let factor = min(1, maxPixels / max(pixels.width, pixels.height))
        guard imageOrientation != .up || factor < 1 || cgImage == nil else { return self }
        let target = CGSize(width: (pixels.width * factor).rounded(), height: (pixels.height * factor).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: target))
        }
    }
}
