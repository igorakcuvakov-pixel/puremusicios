import SwiftUI

/// Свои картинки «Моё»: золотое сердце «Мне нравится», плашка года «Итогов», круг с инициалами исполнителя без
/// обложки. Только фигуры, градиенты и тени SwiftUI — ни одного растра; палитра приложения (золото иконки на чёрном).
enum CollectionPalette {
    static let goldLight = Color(red: 0xFF / 255, green: 0xE2 / 255, blue: 0x6E / 255)
    static let gold = Color(red: 0xFF / 255, green: 0xD4 / 255, blue: 0x26 / 255)
    static let goldMid = Color(red: 0xFF / 255, green: 0xC7 / 255, blue: 0x0A / 255)
    static let goldDeep = Color(red: 0xF4 / 255, green: 0xB0 / 255, blue: 0x00 / 255)
    static let amber = Color(red: 0xB2 / 255, green: 0x74 / 255, blue: 0x00 / 255)
    static let amberDark = Color(red: 0x5E / 255, green: 0x3A / 255, blue: 0x00 / 255)
    static let ink = Color(red: 0x0B / 255, green: 0x0B / 255, blue: 0x0C / 255)

    /// Золото иконки: светлое → #FFD426 → #FFC70A → #F4B000.
    static var goldFill: LinearGradient {
        LinearGradient(stops: [.init(color: goldLight, location: 0), .init(color: gold, location: 0.3),
                               .init(color: goldMid, location: 0.62), .init(color: goldDeep, location: 1)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// Сердце: две доли кубическими кривыми, остриё внизу.
struct HeartShape: Shape {
    func path(in r: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * r.width, y: r.minY + y * r.height) }
        var path = Path()
        path.move(to: p(0.5, 0.24))
        path.addCurve(to: p(0, 0.35), control1: p(0.4, 0.02), control2: p(0, 0.02))
        path.addCurve(to: p(0.5, 0.96), control1: p(0, 0.64), control2: p(0.32, 0.8))
        path.addCurve(to: p(1, 0.35), control1: p(0.68, 0.8), control2: p(1, 0.64))
        path.addCurve(to: p(0.5, 0.24), control1: p(1, 0.02), control2: p(0.6, 0.02))
        path.closeSubpath()
        return path
    }
}

/// «Мне нравится»: глянцевое золотое сердце с толщиной, бликом и мягким свечением, чуть наклонено.
struct GoldHeart: View {
    var size: CGFloat = 64

    var body: some View {
        let w = size, h = size * 0.92
        ZStack {
            HeartShape()
                .fill(CollectionPalette.goldMid)
                .blur(radius: size * 0.2)
                .opacity(0.38)
            // Толщина: тёмный янтарь чуть ниже и правее.
            HeartShape()
                .fill(LinearGradient(colors: [CollectionPalette.amber, CollectionPalette.amberDark],
                                     startPoint: .top, endPoint: .bottom))
                .offset(x: size * 0.035, y: size * 0.06)
            HeartShape()
                .fill(CollectionPalette.goldFill)
            // Тень к острию и правому краю — объём.
            HeartShape()
                .fill(RadialGradient(colors: [.clear, CollectionPalette.amber.opacity(0.55)],
                                     center: UnitPoint(x: 0.34, y: 0.3), startRadius: size * 0.16,
                                     endRadius: size * 0.78))
            // Блик на левой доле.
            Ellipse()
                .fill(.white.opacity(0.85))
                .frame(width: w * 0.26, height: h * 0.14)
                .rotationEffect(.degrees(-32))
                .offset(x: -w * 0.2, y: -h * 0.2)
                .blur(radius: size * 0.03)
                .mask(HeartShape())
            Circle()
                .fill(.white.opacity(0.7))
                .frame(width: w * 0.05)
                .offset(x: w * 0.12, y: -h * 0.24)
                .blur(radius: 0.5)
            HeartShape()
                .stroke(LinearGradient(colors: [.white.opacity(0.65), .white.opacity(0)], startPoint: .topLeading,
                                       endPoint: .center), lineWidth: 1)
        }
        .frame(width: w, height: h)
        .rotationEffect(.degrees(-9))
        .accessibilityHidden(true)
    }
}

/// «Мой <год>»: золотая плашка-билет с годом крупными округлыми цифрами и подписью «итоги», с наклоном и свечением.
struct YearBadge: View {
    let year: Int
    var size: CGFloat = 64

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
        ZStack {
            shape
                .fill(CollectionPalette.goldMid)
                .blur(radius: size * 0.2)
                .opacity(0.4)
            shape
                .fill(LinearGradient(colors: [CollectionPalette.amber, CollectionPalette.amberDark],
                                     startPoint: .top, endPoint: .bottom))
                .offset(x: size * 0.03, y: size * 0.05)
            shape.fill(CollectionPalette.goldFill)
            shape
                .fill(LinearGradient(colors: [.white.opacity(0.42), .white.opacity(0)], startPoint: .top,
                                     endPoint: UnitPoint(x: 0.5, y: 0.45)))
                .padding(size * 0.04)
            VStack(spacing: size * 0.02) {
                Text("итоги")
                    .font(.system(size: size * 0.15, weight: .heavy, design: .rounded))
                    .tracking(size * 0.02)
                    .opacity(0.62)
                Text(verbatim: "\(year)")
                    .font(.system(size: size * 0.34, weight: .black, design: .rounded))
                    .monospacedDigit()
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
            }
            .foregroundStyle(CollectionPalette.ink)
            .padding(.horizontal, size * 0.08)
            shape.strokeBorder(.white.opacity(0.35), lineWidth: 0.75)
        }
        .frame(width: size, height: size)
        .rotationEffect(.degrees(-7))
        .accessibilityHidden(true)
    }
}

/// Исполнитель без обложки: тёмно-золотой круг с инициалами — не выдуманное фото.
struct InitialsCircle: View {
    let name: String

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            ZStack {
                Circle().fill(RadialGradient(colors: [Color(red: 0.36, green: 0.25, blue: 0.03),
                                                      Color(red: 0.12, green: 0.09, blue: 0.03)],
                                             center: UnitPoint(x: 0.3, y: 0.25), startRadius: 0,
                                             endRadius: side * 0.9))
                Text(Self.initials(name))
                    .font(.system(size: side * 0.34, weight: .bold, design: .rounded))
                    .foregroundStyle(CollectionPalette.gold)
            }
            .frame(width: side, height: side)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }

    /// «Полярная станция» → «ПС», «Kestrel» → «K», «Lowlight, Mira Vale» → «L».
    static func initials(_ name: String) -> String {
        let first = name.split(separator: ",").first.map(String.init) ?? name
        let words = first.split(whereSeparator: { $0.isWhitespace }).prefix(2)
        let letters = words.compactMap { $0.first(where: { $0.isLetter || $0.isNumber }) }
        return letters.isEmpty ? "♪" : String(letters).uppercased()
    }
}
