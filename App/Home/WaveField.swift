import Combine
import Equalizer
import LiveCover
import Player
import QuartzCore
import SwiftUI

/// Живой фон «Моей волны»: расплавленное золото на почти чёрном. Мягкие полосы света (`MeshGradient`) текут волной,
/// вдоль главной вьются нити — чёткие и дальние, размытые. Покой — медленный дрейф; играет волна — быстрее и ярче,
/// полосы и нити ходят от баса (бочка и бас своего движка или ленты эквалайзера — тот же `LiveLevelSource`, что у «живой
/// обложки», с поправкой на задержку вывода), на ударах бочки вспыхивает главная полоса; громкий голос или тарелки без
/// баса — спокойно; живого сигнала нет — мягкое дыхание, не выдуманный бит. Пауза — за пару секунд оседает в покой.
/// Кадры идут, только пока карточка на виду и приложение активно: покой — 30 в секунду, волна — 60, энергосбережение —
/// вдвое реже; «Уменьшение движения» — неподвижный кадр. Ни Metal-шейдеров, ни тысяч путей: 48 узлов сетки
/// и четыре нити.
struct WaveField: View {
    /// Играет «Моя волна».
    let live: Bool
    /// Карточка на виду: эта вкладка, в прокрутке, ничего поверх, приложение активно.
    let visible: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var motion = WaveMotion()
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    var body: some View {
        let running = visible && !reduceMotion
        TimelineView(.animation(minimumInterval: interval, paused: !running)) { context in
            WaveFieldCanvas(frame: reduceMotion ? .still(live: live)
                : motion.step(at: context.date, live: live && visible, player: app.player))
        }
        .onChange(of: live && running, initial: true) { _, on in motion.listen(on, app: app) }
        .onDisappear { motion.listen(false, app: app) }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
            .receive(on: RunLoop.main)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Шаг кадров: медленному дрейфу хватает 20 в секунду, звуку — 60; энергосбережение — вдвое реже.
    private var interval: Double {
        (live ? 1.0 / 60 : 1.0 / 20) * (lowPower ? 2 : 1)
    }
}

/// Один кадр поля: фаза течения (растёт со скоростью энергии — смена скорости без рывков), энергия 0…1 (покой →
/// волна) и бас 0…1: тело (медленно — яркость и скорость), бас (быстро — размах и свет главной полосы), толчок удара
/// бочки (вспышка, не чаще трёх в секунду).
struct WaveFrame: Equatable {
    var phase: Double
    var energy: Double
    var level: Double
    var bass: Double
    var kick: Double

    /// «Уменьшение движения»: один красивый неподвижный кадр; играет волна — чуть ярче.
    static func still(live: Bool) -> WaveFrame {
        WaveFrame(phase: 2.2, energy: live ? 0.5 : 0, level: live ? 0.4 : 0, bass: 0, kick: 0)
    }
}

/// Часы и слух поля. Не наблюдаемый: кадр спрашивает `TimelineView`.
/// Слух — бас (бочка и бас, ≈ 30–150 Гц): кадры своего движка или ленты эквалайзера (`LiveLevelSource`, с поправкой
/// на задержку вывода) → `BassFollower`. Общая громкость поле не двигает: громкий голос или тарелки без баса — спокойно.
@MainActor
final class WaveMotion {
    private var lastTime: Double?
    private var phase = 0.0
    private var energy = 0.0
    /// Тело баса (медленно): яркость и скорость течения.
    private var body = 0.0
    /// Бас (быстро): размах волны и свет главной полосы.
    private var bass = 0.0
    private let source = LiveLevelSource()
    private var follower = BassFollower()
    /// Когда последний раз пришли кадры (часы `CACurrentMediaTime`).
    private var heardAt = -10.0
    private var listening = false

    /// Слушать звук (держать измерители) — только пока волна играет и карточка на виду. «Живая обложка» держит те же
    /// измерители за себя (счёт владельцев): кто бы ни ушёл первым, другой слышит дальше.
    func listen(_ on: Bool, app: AppModel) {
        guard on != listening else { return }
        listening = on
        if on { source.attach(meter: app.player.levelMeter, eqMeters: app.eq.meters) }
        source.listen(on)
        if !on {
            follower = BassFollower()
            heardAt = -10
        }
    }

    /// Кадр на момент date. Повтор того же момента ничего не сдвигает.
    func step(at date: Date, live: Bool, player: PlayerEngine) -> WaveFrame {
        let now = date.timeIntervalSinceReferenceDate
        let dt = lastTime.map { min(max(now - $0, 0), 1.0 / 15) } ?? 0
        lastTime = now
        // Волна заводится за ~1 с, после паузы оседает за ~2 с.
        let target = live ? 1.0 : 0.0
        energy += (target - energy) * (1 - exp(-dt / (target > energy ? 0.7 : 1.4)))

        var heard = (body: 0.0, bass: 0.0, kick: 0.0)
        if listening, live {
            heard = hear(at: date, now: now, player: player)
        }
        // Тело — как свечение фона у «живой обложки»: разгорается за 0,25 с, гаснет за 0,8 с. Бас — почти как есть:
        // атака и спад уже у `BassFollower`, здесь только сглаживание на 30–60 кадрах.
        follow(&body, heard.body, dt: dt, rise: 0.25, fall: 0.8)
        follow(&bass, heard.bass, dt: dt, rise: 0.02, fall: 0.06)

        phase += dt * (0.22 + 0.38 * energy + 0.3 * energy * body)
        return WaveFrame(phase: phase, energy: energy, level: body * energy, bass: bass * energy,
                         kick: heard.kick * energy)
    }

    /// Бас этого кадра; живого звука нет (поток мимо своего движка без эквалайзера) — мягкое дыхание без толчков.
    private func hear(at date: Date, now: Double, player: PlayerEngine) -> (body: Double, bass: Double, kick: Double) {
        let host = CACurrentMediaTime()
        let (levels, _) = source.read(at: date, now: host, player: player)
        if !levels.isEmpty { heardAt = host }
        if host - heardAt <= LiveCoverDriver.freshness {
            _ = follower.feed(levels, now: host)
            return (follower.level, follower.level, follower.kick)
        }
        follower = BassFollower()
        let breath = 0.5 + 0.5 * sin(now * 2 * .pi / 4.2)
        let drift = 0.5 + 0.5 * sin(now * 2 * .pi / 9.7 + 1.3)
        return (0.35 + 0.3 * breath, 0.25 + 0.35 * breath * drift, 0)
    }

    private func follow(_ value: inout Double, _ target: Double, dt: Double, rise: Double, fall: Double) {
        value += (target - value) * (1 - exp(-dt / (target > value ? rise : fall)))
    }
}

/// Рисунок кадра: сетка 6×8 — горизонтальные ряды попеременно светлые и тёмные, ряды идут волной, свет бежит вдоль
/// них; поверх — четыре нити, сложение света. Низ карточки тёмный: там текст и кнопки.
struct WaveFieldCanvas: View {
    let frame: WaveFrame

    var body: some View {
        let mesh = WaveMesh(frame)
        ZStack {
            MeshGradient(width: WaveMesh.columns, height: WaveMesh.rows, points: mesh.points, colors: mesh.colors,
                         background: WaveMesh.ink, smoothsColors: true, colorSpace: .perceptual)
            Canvas { context, size in
                WaveThreads.draw(frame, in: &context, size: size)
            }
            .blendMode(.plusLighter)
        }
        .drawingGroup()
    }
}

/// Узлы и цвета сетки на кадр.
struct WaveMesh {
    static let columns = 6
    static let rows = 8
    static let ink = Color(red: 0x0B / 255, green: 0x0B / 255, blue: 0x0C / 255)

    /// Ряды сверху вниз: где стоит, насколько светел, насколько ходит общей волной и наклоном.
    private static let rowY: [Double] = [0, 0.12, 0.22, 0.35, 0.48, 0.64, 0.83, 1]
    private static let rowLight: [Double] = [0.1, 0.44, 0.14, 1.15, 0.3, 0.04, 0.14, 0.02]
    private static let rowSwing: [Double] = [0, 0.7, 0.85, 1, 0.9, 0.5, 0.3, 0]
    /// Главная полоса: где её середина и наклон (правый край выше левого).
    static let bandY = 0.35
    static let tilt = 0.09

    /// Общая волна всех рядов (ряды не пересекаются): −1…1.
    static func flow(_ x: Double, _ t: Double) -> Double {
        0.65 * sin(2 * .pi * 0.55 * x + t) + 0.35 * sin(2 * .pi * 1.1 * x - 1.37 * t + 0.8)
    }

    /// Размах общей волны: шире с энергией и басом.
    static func swing(_ f: WaveFrame) -> Double {
        0.05 * (1 + 0.45 * f.energy + 0.65 * f.bass)
    }

    let points: [SIMD2<Float>]
    let colors: [Color]

    init(_ f: WaveFrame) {
        let t = f.phase
        let swing = Self.swing(f)
        let gain = 0.88 + 0.14 * f.energy + 0.3 * f.level
        let contrast = 0.45 + 0.2 * f.bass
        var points: [SIMD2<Float>] = []
        var colors: [Color] = []
        // Ряды не перехлёстываются: узел ниже узла ряда выше хотя бы на 0,03 (иначе лоскут сетки выворачивается).
        var above = [Double](repeating: -1, count: Self.columns)
        points.reserveCapacity(Self.columns * Self.rows)
        colors.reserveCapacity(Self.columns * Self.rows)
        for row in 0..<Self.rows {
            let edgeRow = row == 0 || row == Self.rows - 1
            for column in 0..<Self.columns {
                let x0 = Double(column) / Double(Self.columns - 1)
                let edgeColumn = column == 0 || column == Self.columns - 1
                let own = sin(2 * .pi * 0.8 * x0 - 0.9 * t + Double(row) * 1.9)
                let lift = Self.rowSwing[row] * (swing * Self.flow(x0, t) + Self.tilt * (0.5 - x0))
                let y = edgeRow ? Self.rowY[row]
                    : min(max(Self.rowY[row] + lift + 0.014 * (1 + f.energy) * own, above[column] + 0.03), 0.97)
                above[column] = y
                let x = edgeColumn ? x0 : x0 + 0.035 * sin(0.7 * t + Double(row) * 0.6 + Double(column) * 1.3)
                points.append(SIMD2(Float(x), Float(y)))

                // Свет бежит вдоль ряда: верхняя полоса — влево, главная — вправо; правый край светлее левого.
                let direction = row < 3 ? -1.0 : 1.0
                let crest = 0.5 + 0.5 * sin(2 * .pi * 0.7 * x0 - direction * 0.95 * t + Double(row) * 0.7)
                let side = 0.42 + 0.58 * x0
                var light = Self.rowLight[row] * (1 - contrast + contrast * crest) * side * gain
                if row == 3 { light += (0.25 * f.bass + 0.2 * f.kick) * side }
                colors.append(Self.ramp(light))
            }
        }
        self.points = points
        self.colors = colors
    }

    /// Свет 0…1,25 → цвет: чёрный → тёмный янтарь → янтарь → золото иконки → бледно-золотое ядро.
    private static let stops: [(at: Double, rgb: UInt32)] = [
        (0, 0x0B0B0C), (0.12, 0x1F1203), (0.28, 0x553000), (0.48, 0xAA6C00), (0.68, 0xF2AA00), (0.84, 0xFFC70A),
        (1, 0xFFD426), (1.25, 0xFFF1B5),
    ]

    static func ramp(_ light: Double) -> Color {
        let l = min(max(light, 0), stops[stops.count - 1].at)
        var index = 1
        while index < stops.count - 1, stops[index].at < l { index += 1 }
        let (a, b) = (stops[index - 1], stops[index])
        let f = (l - a.at) / (b.at - a.at)
        func channel(_ shift: UInt32) -> Double {
            let from = Double((a.rgb >> shift) & 0xFF), to = Double((b.rgb >> shift) & 0xFF)
            return (from + (to - from) * f) / 255
        }
        return Color(.sRGB, red: channel(16), green: channel(8), blue: channel(0))
    }
}

/// Нити вдоль главной полосы: две чёткие и две дальние, размытые и медленные (глубина). Каждая со своей волной,
/// у левого края гаснут; удар бочки даёт чётким мелкую рябь и яркость.
enum WaveThreads {
    private struct Thread {
        let offset: Double
        let amplitude: Double
        let frequency: Double
        let speed: Double
        let shift: Double
        let alpha: Double
        /// Дальняя: широкая и тусклая, без чёткой середины, медленнее.
        let far: Bool
    }

    private static let threads = [
        Thread(offset: 0.03, amplitude: 0.08, frequency: 0.45, speed: 0.4, shift: 1.2, alpha: 0.16, far: true),
        Thread(offset: -0.05, amplitude: 0.06, frequency: 0.7, speed: -0.5, shift: 3.3, alpha: 0.12, far: true),
        Thread(offset: -0.02, amplitude: 0.05, frequency: 0.9, speed: 0.8, shift: 0, alpha: 0.95, far: false),
        Thread(offset: 0.02, amplitude: 0.04, frequency: 1.3, speed: -1.1, shift: 2.1, alpha: 0.6, far: false),
    ]
    private static let samples = 60
    private static let color = Color(.sRGB, red: 1, green: 0.9, blue: 0.56)

    static func draw(_ f: WaveFrame, in context: inout GraphicsContext, size: CGSize) {
        let t = f.phase
        let swing = WaveMesh.swing(f)
        let shimmer = 0.006 * f.kick
        let strength = 0.5 + 0.3 * f.energy + 0.25 * f.kick
        context.blendMode = .plusLighter
        for thread in threads {
            var path = Path()
            for i in 0...samples {
                let x = -0.04 + 1.08 * Double(i) / Double(samples)
                // Середина главной полосы — та же волна и тот же наклон, что у ряда 3 сетки.
                var y = WaveMesh.bandY + swing * WaveMesh.flow(x, t) + WaveMesh.tilt * (0.5 - x) + thread.offset
                y += thread.amplitude * sin(2 * .pi * thread.frequency * x + thread.speed * t + thread.shift)
                if !thread.far { y += shimmer * sin(2 * .pi * 6 * x - 9 * t + thread.shift) }
                let point = CGPoint(x: x * size.width, y: y * size.height)
                if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            let a = thread.alpha * strength
            let style = { (width: CGFloat) in StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round) }
            if thread.far {
                context.stroke(path, with: Self.fade(a * 0.5, width: size.width), style: style(18))
                context.stroke(path, with: Self.fade(a, width: size.width), style: style(7))
            } else {
                context.stroke(path, with: Self.fade(a * 0.2, width: size.width), style: style(5))
                context.stroke(path, with: Self.fade(a, width: size.width), style: style(1.1))
            }
        }
    }

    /// Слева нить гаснет (там заголовок), к правому краю — ярче.
    private static func fade(_ alpha: Double, width: CGFloat) -> GraphicsContext.Shading {
        .linearGradient(Gradient(stops: [
            .init(color: color.opacity(0), location: 0),
            .init(color: color.opacity(alpha * 0.3), location: 0.3),
            .init(color: color.opacity(alpha), location: 0.72),
            .init(color: color.opacity(alpha * 0.6), location: 1),
        ]), startPoint: .zero, endPoint: CGPoint(x: width, y: 0))
    }
}
