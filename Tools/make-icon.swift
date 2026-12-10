// Иконка «Пластинки»: чёрный винил с жёлтой этикеткой.
// Один запуск пишет три варианта (iOS 18+): обычный (на почти чёрном фоне), тёмный (прозрачный фон —
// подложку даёт система) и тонированный (оттенки серого на прозрачном, этикетка — самое светлое).
// Запуск: swift Tools/make-icon.swift App/Assets.xcassets/AppIcon.appiconset
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let S = CGFloat(size)
let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1
                 ? CommandLine.arguments[1] : "App/Assets.xcassets/AppIcon.appiconset", isDirectory: true)
let space = CGColorSpace(name: CGColorSpace.displayP3)!

enum Variant { case standard, dark, tinted }

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255,
                                            CGFloat(hex & 0xFF) / 255, a])!
}
func gradient(_ stops: [(UInt32, CGFloat, CGFloat)]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: stops.map { rgb($0.0, $0.1) } as CFArray,
               locations: stops.map { $0.2 })!
}
func circle(_ c: CGPoint, _ r: CGFloat) -> CGRect { CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r) }

// Геометрия (ось Y вниз). Диск по центру, этикетка ≈ 0.4 радиуса диска — крупнее, чем у настоящего LP,
// чтобы жёлтое читалось и на 29 pt.
let c = CGPoint(x: S / 2, y: S / 2)
let R: CGFloat = 432           // диск
let leadIn: CGFloat = 416      // внешняя гладкая полоса (заход иглы): leadIn…R
let runOut: CGFloat = 206      // внутренняя гладкая полоса (выбег): labelR…runOut
let labelR: CGFloat = 174      // этикетка
let ringR: CGFloat = 128       // тонкое внутреннее кольцо на этикетке
let hole: CGFloat = 15         // шпиндель
let sheenAxis: CGFloat = -.pi / 4  // блик: вверх-вправо и вниз-влево

// Детерминированный шум для бороздок: без рандома от запуска к запуску.
var seed: UInt64 = 0x9E3779B97F4A7C15
func noise() -> CGFloat {
    seed = seed &* 6364136223846793005 &+ 1442695040888963407
    return CGFloat((seed >> 33) & 0xFFFF) / 65535
}

/// Блик как конический градиент: альфа ~ |cos(θ − ось)|^p, верхний клин чуть ярче нижнего.
/// `radial` — множитель яркости по радиусу [(радиус, множитель)], чтобы клин не был плоским.
func sheen(_ ctx: CGContext, power: CGFloat, peak: CGFloat, lowerSide: CGFloat = 0.72, tint: UInt32 = 0xFFFFFF,
           radial: [(CGFloat, CGFloat)] = []) {
    let n = 360
    var colors: [CGColor] = []
    var locs: [CGFloat] = []
    for k in 0...n {
        let t = CGFloat(k) / CGFloat(n)
        let theta = t * 2 * .pi
        let d = cos(theta - sheenAxis)
        let side: CGFloat = d >= 0 ? 1 : lowerSide
        colors.append(rgb(tint, peak * side * pow(abs(d), power)))
        locs.append(t)
    }
    let g = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locs)!
    guard !radial.isEmpty else { CGContextDrawConicGradient(ctx, g, c, 0); return }
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    CGContextDrawConicGradient(ctx, g, c, 0)
    ctx.setBlendMode(.destinationIn)
    let mask = CGGradient(colorsSpace: space, colors: radial.map { rgb(0xFFFFFF, $0.1) } as CFArray,
                          locations: radial.map { $0.0 / R })!
    ctx.drawRadialGradient(mask, startCenter: c, startRadius: 0, endCenter: c, endRadius: R,
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.endTransparencyLayer()
}

func clipAnnulus(_ ctx: CGContext, _ r0: CGFloat, _ r1: CGFloat) {
    ctx.addEllipse(in: circle(c, r1))
    ctx.addEllipse(in: circle(c, r0))
    ctx.clip(using: .evenOdd)
}

func render(_ v: Variant) -> CGImage {
    seed = 0x9E3779B97F4A7C15
    let opaque = v == .standard
    let info = opaque ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue
    guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                              space: space, bitmapInfo: info) else { fatalError("context") }
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    ctx.translateBy(x: 0, y: S)
    ctx.scaleBy(x: 1, y: -1)

    // 1. Фон: почти чёрный, с еле заметным подъёмом света за диском — ореол отделяет чёрное от чёрного.
    if opaque {
        ctx.setFillColor(rgb(0x0B0B0C)); ctx.fill(CGRect(x: 0, y: 0, width: S, height: S))
        ctx.drawRadialGradient(gradient([(0x1C1C1F, 1, 0), (0x141416, 1, 0.55), (0x0B0B0C, 1, 1)]),
                               startCenter: CGPoint(x: c.x, y: c.y - 30), startRadius: 0,
                               endCenter: CGPoint(x: c.x, y: c.y - 30), endRadius: 720, options: [.drawsAfterEndLocation])
    } else {
        ctx.clear(CGRect(x: 0, y: 0, width: S, height: S))
    }

    // 2. Тень под диском.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 16), blur: 44, color: rgb(0x000000, opaque ? 0.85 : 0.6))
    ctx.setFillColor(rgb(0x070708))
    ctx.fillEllipse(in: circle(c, R))
    ctx.restoreGState()

    // 3. Тело диска — глубокий чёрный с едва заметным переливом к центру.
    ctx.saveGState()
    ctx.addEllipse(in: circle(c, R)); ctx.clip()
    ctx.drawRadialGradient(gradient([(0x131315, 1, 0), (0x0D0D0F, 1, 0.6), (0x08080A, 1, 1)]),
                           startCenter: c, startRadius: 0, endCenter: c, endRadius: R, options: [])
    // Широкий мягкий отсвет — чтобы силуэт диска читался и в 29 pt.
    sheen(ctx, power: 1.6, peak: 0.025)
    ctx.restoreGState()

    // 4. Поле бороздок: дорожки чуть разной отражающей силы (громкие/тихие места), бороздки поверх блика.
    let tracks: [CGFloat] = [runOut + 4, 264, 322, 372, leadIn - 4]   // границы дорожек
    ctx.saveGState()
    clipAnnulus(ctx, runOut, leadIn)
    sheen(ctx, power: 12, peak: 0.55, radial: [(runOut, 0.55), (300, 0.9), (380, 1), (leadIn, 0.85)])
    for (k, lift) in zip(0..<(tracks.count - 1), [0.008, 0.0, 0.012, 0.004] as [CGFloat]) {
        ctx.saveGState()
        clipAnnulus(ctx, tracks[k], tracks[k + 1])
        ctx.setFillColor(rgb(0xFFFFFF, lift)); ctx.fill(circle(c, tracks[k + 1]))
        ctx.restoreGState()
    }
    // Бороздки: шаг ~3 px с дрожанием (без регулярной решётки — нет муара при уменьшении), низкий контраст.
    var r = runOut + 2
    while r < leadIn - 1 {
        let gap = tracks.dropFirst().dropLast().contains { abs($0 - r) < 3.2 }
        if !gap {
            ctx.setStrokeColor(rgb(0x000000, 0.20 + 0.10 * noise())); ctx.setLineWidth(1.0)
            ctx.strokeEllipse(in: circle(c, r))
            ctx.setStrokeColor(rgb(0xFFFFFF, 0.008 + 0.010 * noise())); ctx.setLineWidth(0.9)
            ctx.strokeEllipse(in: circle(c, r + 1.5))
        }
        r += 2.7 + 0.8 * noise()
    }
    // Промежутки между дорожками: гладкое тёмное кольцо с тонким светлым краем.
    for g in tracks.dropFirst().dropLast() {
        ctx.setStrokeColor(rgb(0x000000, 0.46)); ctx.setLineWidth(3.4)
        ctx.strokeEllipse(in: circle(c, g))
        ctx.setStrokeColor(rgb(0xFFFFFF, 0.05)); ctx.setLineWidth(1)
        ctx.strokeEllipse(in: circle(c, g + 2.6))
    }
    ctx.restoreGState()

    // 5. Гладкие полосы (выбег и заход): зеркальнее — блик уже и ярче.
    for (r0, r1) in [(labelR, runOut), (leadIn, R)] {
        ctx.saveGState()
        clipAnnulus(ctx, r0, r1)
        sheen(ctx, power: 18, peak: 0.50)
        ctx.restoreGState()
        ctx.setStrokeColor(rgb(0x000000, 0.6)); ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: circle(c, r0 == labelR ? r1 : r0))
    }

    // 6. Кант по краю диска: волосяная линия, ярче сверху.
    ctx.saveGState()
    ctx.addEllipse(in: circle(c, R - 1.2)); ctx.setLineWidth(1.6)
    ctx.replacePathWithStrokedPath(); ctx.clip()
    sheen(ctx, power: 2, peak: 0.34, lowerSide: 0.35)
    ctx.setFillColor(rgb(0xFFFFFF, 0.05)); ctx.fill(circle(c, R))
    ctx.restoreGState()

    // 7. Этикетка.
    let tinted = v == .tinted
    let top: UInt32 = tinted ? 0xFFFFFF : 0xFFD426
    let mid: UInt32 = tinted ? 0xF4F4F4 : 0xFFC70A
    let bottom: UInt32 = tinted ? 0xE2E2E2 : 0xF4B000
    let ring: UInt32 = tinted ? 0xB4B4B4 : 0xD89C00
    ctx.saveGState()
    ctx.addEllipse(in: circle(c, labelR)); ctx.clip()
    ctx.drawLinearGradient(gradient([(top, 1, 0), (mid, 1, 0.5), (bottom, 1, 1)]),
                           start: CGPoint(x: c.x - labelR * 0.6, y: c.y - labelR),
                           end: CGPoint(x: c.x + labelR * 0.6, y: c.y + labelR), options: [])
    // Объём: мягкое затемнение к краю и рассеянный свет слева сверху.
    ctx.drawRadialGradient(gradient([(0x000000, 0, 0), (0x000000, 0, 0.78), (0x3A2400, tinted ? 0.22 : 0.20, 1)]),
                           startCenter: c, startRadius: 0, endCenter: c, endRadius: labelR, options: [])
    let hl = CGPoint(x: c.x - labelR * 0.35, y: c.y - labelR * 0.42)
    ctx.drawRadialGradient(gradient([(0xFFFFFF, 0.11, 0), (0xFFFFFF, 0, 1)]),
                           startCenter: hl, startRadius: 0, endCenter: hl, endRadius: labelR * 0.9, options: [])
    ctx.restoreGState()
    // Тонкое внутреннее кольцо — чуть темнее жёлтого.
    ctx.setStrokeColor(rgb(ring, 0.9)); ctx.setLineWidth(3)
    ctx.strokeEllipse(in: circle(c, ringR))
    // Край этикетки: тёмный шов и светлая кромка бумаги.
    ctx.setStrokeColor(rgb(0x000000, 0.45)); ctx.setLineWidth(2)
    ctx.strokeEllipse(in: circle(c, labelR + 0.5))
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.22)); ctx.setLineWidth(1.2)
    ctx.strokeEllipse(in: circle(c, labelR - 1.8))

    // 8. Отверстие под шпиндель.
    ctx.setFillColor(rgb(0x060607)); ctx.fillEllipse(in: circle(c, hole))
    ctx.saveGState()
    ctx.addEllipse(in: circle(c, hole + 1.2)); ctx.setLineWidth(1.4)
    ctx.replacePathWithStrokedPath(); ctx.clip()
    ctx.drawLinearGradient(gradient([(0x000000, 0.5, 0), (0xFFFFFF, 0.35, 1)]),
                           start: CGPoint(x: c.x, y: c.y - hole), end: CGPoint(x: c.x, y: c.y + hole), options: [])
    ctx.restoreGState()

    // Тонированный: строго оттенки серого (яркость), альфа сохраняется.
    if tinted, let data = ctx.data {
        let p = data.bindMemory(to: UInt8.self, capacity: ctx.bytesPerRow * size)
        for y in 0..<size {
            for x in 0..<size {
                let o = y * ctx.bytesPerRow + x * 4
                let l = 0.2126 * Double(p[o]) + 0.7152 * Double(p[o + 1]) + 0.0722 * Double(p[o + 2])
                let v = UInt8(min(Double(p[o + 3]), l.rounded()))
                p[o] = v; p[o + 1] = v; p[o + 2] = v
            }
        }
    }
    guard let image = ctx.makeImage() else { fatalError("image") }
    return image
}

func write(_ image: CGImage, _ name: String) {
    let url = outDir.appendingPathComponent(name)
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        fatalError("png")
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { fatalError("write \(url.path)") }
    print("wrote \(url.path) \(size)x\(size)")
}

write(render(.standard), "AppIcon.png")
write(render(.dark), "AppIcon-Dark.png")
write(render(.tinted), "AppIcon-Tinted.png")
