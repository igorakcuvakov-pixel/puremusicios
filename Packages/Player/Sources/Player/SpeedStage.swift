import AVFoundation

/// План 26: скорость подкастов с сохранением тона — узел `AVAudioUnitTimePitch` своего движка после узла обработки
/// элемента (громкость, эквалайзер). На 1× узла в графе нет: узел обработки идёт прямо в микшер, как до плана 26, —
/// музыка бит в бит. Обход (`bypass`) самого узла не бит в бит (младший разряд float, `SpeedStageTests`), поэтому
/// граф переключается, а не обход. Узел — штатный AU Apple, свой рендер-колбэк не нужен (RT-код движка не меняется).
enum SpeedStage {
    /// Что умеет узел и меню скорости (0,8…2×).
    static let range: ClosedRange<Double> = 0.5...2

    static func clamped(_ rate: Double) -> Double {
        rate.isFinite ? min(max(rate, range.lowerBound), range.upperBound) : 1
    }

    /// Скорость без смены тона; на 1× ещё и обход (узел вне графа, но и подключённый — не обрабатывает).
    static func apply(_ rate: Double, to node: AVAudioUnitTimePitch) {
        let rate = clamped(rate)
        node.pitch = 0
        node.rate = Float(rate)
        node.bypass = rate == 1
    }

    /// Хвост графа после source: 1× — сразу в микшер, иначе source → узел скорости → микшер. Прежние связи source
    /// и узла снимаются (вход микшера освобождается). Только на остановленном движке: шкала времени узлов над хвостом
    /// меняется, якорь берётся после старта (`LocalEngine.startPlanned`).
    static func wire(_ engine: AVAudioEngine, from source: AVAudioNode, through node: AVAudioUnitTimePitch,
                     rate: Double, format: AVAudioFormat) {
        engine.disconnectNodeOutput(source)
        engine.disconnectNodeInput(node)
        engine.disconnectNodeOutput(node)
        apply(rate, to: node)
        if clamped(rate) == 1 {
            engine.connect(source, to: engine.mainMixerNode, format: format)
        } else {
            engine.connect(source, to: node, format: format)
            engine.connect(node, to: engine.mainMixerNode, format: format)
        }
    }

    /// Узел скорости сейчас в графе (для тестов).
    static func isWired(_ node: AVAudioUnitTimePitch, in engine: AVAudioEngine) -> Bool {
        !engine.outputConnectionPoints(for: node, outputBus: 0).isEmpty
    }
}
