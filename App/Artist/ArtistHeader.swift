import SwiftUI

/// Шапка исполнителя: живая стена обложек его релизов (6–12), имя поверх градиента, аудитория.
/// Колонки плывут навстречу друг другу, вся стена медленно дрейфует, каждая обложка «дышит» (Ken Burns)
/// и время от времени растворяется в другую. Оттяжка вниз растягивает стену, прокрутка вверх — параллакс.
/// «Уменьшение движения» — неподвижная стена. Обложек нет (или нет сети) — сплошная шапка цвета имени.
struct ArtistHeader: View {
    let name: String
    let audience: String?
    let covers: [URL]

    nonisolated static let height: CGFloat = 440

    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date.now

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            backdrop
                .frame(maxWidth: .infinity)
                .frame(height: Self.height)
                .clipped()
                .visualEffect { content, proxy in
                    let y = proxy.frame(in: .scrollView(axis: .vertical)).minY
                    return content
                        // Оттяжка вниз: стена тянется вверх от нижнего края и закрывает зазор.
                        .scaleEffect(y > 0 ? 1 + y / Self.height : 1, anchor: .bottom)
                        // Прокрутка вверх: стена отстаёт от страницы.
                        .offset(y: y < 0 ? -y * 0.45 : 0)
                }
            LinearGradient(stops: [
                .init(color: .black.opacity(0.5), location: 0),
                .init(color: .clear, location: 0.28),
                .init(color: .clear, location: 0.45),
                .init(color: .black.opacity(0.55), location: 0.78),
                .init(color: Color(uiColor: .systemBackground), location: 1),
            ], startPoint: .top, endPoint: .bottom)
            .allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 6) {
                Text(name)
                    .font(.system(size: 44, weight: .black))
                    .tracking(-0.6)
                    .lineLimit(2)
                    .minimumScaleFactor(0.5)
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.45), radius: 14, y: 4)
                if let audience {
                    Text(audience)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white.opacity(0.75))
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        }
        .frame(height: Self.height)
        // Снизу шапка режется по своему краю (параллакс не наезжает на кнопки), сверху — нет (оттяжка).
        .mask(alignment: .bottom) { Rectangle().frame(height: Self.height + 1_500) }
        // Вытеснили обложку стены из памяти — новый id, догрузка заново.
        .task(id: WallRequest(covers: covers, evictions: covers.reduce(0) {
            $0 + app.covers.evictions(.remote($1), variant: .thumbnail)
        })) { await preload() }
    }

    @ViewBuilder private var backdrop: some View {
        if covers.isEmpty {
            SolidBackdrop(name: name)
        } else {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
                CoverWall(covers: covers,
                          time: reduceMotion ? 0 : context.date.timeIntervalSince(start),
                          animated: !reduceMotion)
            }
            .overlay(Color.black.opacity(0.22))
            .accessibilityHidden(true)
        }
    }

    /// Все обложки стены сразу, а не по очереди: стена собирается за время одной загрузки. Уже лежащие в памяти
    /// отдаются сразу, без сети.
    private func preload() async {
        let cache = app.covers
        let loads = covers.map { url in Task { await cache.load(.remote(url), variant: .thumbnail) } }
        for load in loads { _ = await load.value }
    }
}

/// Что грузить для стены: обложки и сколько раз их вытесняли.
private struct WallRequest: Hashable {
    let covers: [URL]
    let evictions: Int
}

/// Стена обложек: 5 колонок по 7, наклон −12°. Время — снаружи (TimelineView), стена — чистая функция от него.
private struct CoverWall: View {
    let covers: [URL]
    let time: Double
    let animated: Bool

    static let columns = 5
    static let rows = 7

    var body: some View {
        GeometryReader { geometry in
            let tile = geometry.size.width / 3.3
            let gap: CGFloat = 8
            HStack(spacing: gap) {
                ForEach(0..<Self.columns, id: \.self) { column in
                    VStack(spacing: gap) {
                        ForEach(0..<Self.rows, id: \.self) { row in
                            CoverTile(covers: covers, column: column, row: row, time: time, animated: animated,
                                      side: tile)
                        }
                    }
                    .offset(y: drift(column) * tile)
                }
            }
            .drawingGroup()
            .rotationEffect(.degrees(-12))
            .offset(x: animated ? sin(time * 0.045) * tile * 0.16 : 0,
                    y: animated ? cos(time * 0.037) * tile * 0.12 : 0)
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
    }

    /// Соседние колонки сдвинуты на полплитки и плывут в разные стороны.
    private func drift(_ column: Int) -> CGFloat {
        let stagger: Double = column.isMultiple(of: 2) ? 0 : -0.5
        guard animated else { return stagger }
        let direction: Double = column.isMultiple(of: 2) ? 1 : -1
        return stagger + direction * sin(time * 0.06 + Double(column) * 1.7) * 0.28
    }
}

/// Плитка стены: обложка «дышит» и раз в цикл растворяется в следующую.
private struct CoverTile: View {
    let covers: [URL]
    let column: Int
    let row: Int
    let time: Double
    let animated: Bool
    let side: CGFloat

    @Environment(AppModel.self) private var app

    /// Цикл плитки, с; последние 18 % — растворение в следующую обложку.
    static let period = 8.5

    var body: some View {
        let count = covers.count
        let index = row * CoverWall.columns + column
        // Соседи по горизонтали и вертикали — разные обложки.
        let base = (column + row * 3) % count
        let phase = (Double(index) * 0.618).truncatingRemainder(dividingBy: 1) * Self.period
        let cycle = animated && count > 1 ? (time + phase) / Self.period : 0
        let lap = Int(cycle.rounded(.down))
        let progress = cycle - cycle.rounded(.down)
        let step = count <= 2 ? 1 : count / 2 + 1
        let current = covers[(base + lap * step) % count]
        let next = covers[(base + (lap + 1) * step) % count]
        let fade = Self.smoothstep((progress - 0.82) / 0.18)
        let zoom = animated ? 1.1 + 0.07 * sin(time * 0.12 + Double(index) * 1.3) : 1.1
        let pan = animated
            ? CGSize(width: sin(time * 0.09 + Double(index)) * side * 0.035,
                     height: cos(time * 0.08 + Double(index) * 0.7) * side * 0.035)
            : .zero
        ZStack {
            Color(white: 0.13)
            cover(current, zoom: zoom, pan: pan)
            if fade > 0 {
                cover(next, zoom: zoom, pan: pan).opacity(fade)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: side * 0.07, style: .continuous))
    }

    @ViewBuilder private func cover(_ url: URL, zoom: Double, pan: CGSize) -> some View {
        if let image = app.covers.image(.remote(url), variant: .thumbnail) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: side, height: side)
                .scaleEffect(zoom)
                .offset(pan)
        }
    }

    static func smoothstep(_ x: Double) -> Double {
        let t = min(1, max(0, x))
        return t * t * (3 - 2 * t)
    }
}

/// Без обложек: глубокий градиент своего цвета у каждого имени (цвет стабилен между запусками).
private struct SolidBackdrop: View {
    let name: String

    var body: some View {
        let seed = name.unicodeScalars.reduce(UInt32(2_166_136_261)) { ($0 ^ $1.value) &* 16_777_619 }
        let hue = Double(seed % 360) / 360
        LinearGradient(colors: [Color(hue: hue, saturation: 0.5, brightness: 0.5),
                                Color(hue: hue, saturation: 0.35, brightness: 0.18)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}
