import CEQ
import Equalizer
import Foundation
import Packer
import Testing

/// Баг «Эквалайзер в машине делает тише сильно» (сборка 7): честный преамп −подъём срезал весь трек на 6–12 дБ.
/// Теперь громкость считает tap (eq_auto.c): K-громкость как без эквалайзера, сверху — запас по пику + бюджет лимитера.
struct AutoGainTests {
    /// Сигналы: фикстура упаковщика и синтетика с бочкой (обычный мастер, «тихий старый» с запасом 1 дБ, саб-808).
    enum Signal: String, CaseIterable, Sendable {
        case fixture, quietOld, sub808

        var channels: [[Float]] {
            switch self {
            case .fixture: (try? Fixture.load("aac-10s.m4a")) ?? []
            case .quietOld: Music.synth(seconds: 12, kickDB: -6, peakDB: -1.0)
            case .sub808: Music.synth(seconds: 12, kickDB: 3, peakDB: -0.1, drive: 2, kickHz: 38)
            }
        }
    }

    /// Встроенные профили с настройками, которые дают тест подбора и ползунки (машина: бас до +12).
    static let profiles: [(String, EQProfile, Double)] = {
        func p(_ base: EQProfile, _ bass: Double, _ treble: Double, correction: [FilterSpec]? = nil) -> EQProfile {
            var profile = base
            profile.taste = Taste(bassDB: bass, trebleDB: treble)
            profile.correction = correction.map {
                Correction(source: .builtin(id: "airpods-pro-2"), filters: $0, declaredPreampDB: nil, clampNotes: [])
            }
            return profile
        }
        let pro2 = (try? AutoEQ.builtin("airpods-pro-2").filters) ?? []
        return [
            ("Без обработки", .flat, 0), ("Наушники", .headphones, 0), ("Машина", .car, 0),
            ("Машина +6/0", p(.car, 6, 0), 0), ("Машина +9/−2", p(.car, 9, -2), 0),
            ("Машина +12/+4", p(.car, 12, 4), 0), ("Машина −3/+2", p(.car, -3, 2), 0),
            ("Наушники AirPods Pro 2 +4/−1", p(.headphones, 4, -1, correction: pro2), 0),
            ("Наушники AirPods Pro 2 +4/−1, тонкомпенсация +6,2", p(.headphones, 4, -1, correction: pro2), 12),
        ]
    }()

    /// Громкость трека как у упаковщика: −14 LUFS, только ослабление.
    static func trackGain(_ x: [[Float]]) -> Double { min(0, -14 - Music.lufs(x)) }

    /// Через RT-ядро: блок с авто-громкостью, элемент с громкостью трека и запасом по пику (NAN — поток).
    static func play(_ chain: Chain, _ x: [[Float]], gainDB: Double, headroomDB: Float) -> (lufs: Double, autoDB: Float) {
        let engine = eq_engine_create()!
        eq_engine_set_state_policy(engine, EQ_STATE_SHARED)
        _ = chain.specs.withUnsafeBufferPointer {
            eq_publish_auto(engine, $0.baseAddress, Float(chain.autoGain.maxBoostDB), Float(chain.autoGain.priorDB), EQ_DIP)
        }
        let stream = eq_stream_create(engine, Float(gainDB))!
        defer { eq_stream_destroy(stream) }
        eq_stream_set_headroom(stream, headroomDB)
        _ = eq_stream_prepare(stream, 48_000, 2, true)
        let buffer = ChannelBuffer(x)
        process(stream, buffer, block: 512)
        return (Music.lufs(buffer.arrays), eq_stream_auto_gain_db(stream))
    }

    /// Каждый встроенный профиль: громкость с эквалайзером в пределах ±1 LU от громкости без него.
    @Test(arguments: Signal.allCases)
    func builtinProfilesKeepLoudness(_ signal: Signal) throws {
        let x = signal.channels
        try #require(!x.isEmpty)
        let gain = Self.trackGain(x)
        let off = Music.lufs(x.map { $0.map { $0 * Float(pow(10, gain / 20)) } })
        let headroom = EQEngine.headroomDB(peakDB: peakDB(x[0] + x[1]), gainDB: gain)
        for (name, profile, deltaL) in Self.profiles {
            let chain = Chain.build(profile: profile, deltaL: deltaL)
            let on = Self.play(chain, x, gainDB: gain, headroomDB: headroom)
            #expect(abs(on.lufs - off) <= 1, "\(signal) «\(name)»: \(on.lufs - off) LU, авто \(on.autoDB) дБ")
            #expect(on.autoDB.isFinite)
        }
    }

    /// До правки (честный преамп) «Машина» после теста (+9/−2) была тише на 8,6 LU: регрессия не вернётся.
    @Test func carAfterTestIsNoLongerQuieter() throws {
        let x = try Fixture.load("aac-10s.m4a")
        let gain = Self.trackGain(x)
        let off = Music.lufs(x.map { $0.map { $0 * Float(pow(10, gain / 20)) } })
        var car = EQProfile.car
        car.taste = Taste(bassDB: 9, trebleDB: -2)
        let chain = Chain.build(profile: car, deltaL: 0)
        #expect(chain.preampDB < -8.9)                                   // честный преамп по-прежнему −9 (оценка)
        let headroom = EQEngine.headroomDB(peakDB: peakDB(x[0] + x[1]), gainDB: gain)
        #expect(abs(Self.play(chain, x, gainDB: gain, headroomDB: headroom).lufs - off) <= 1)
    }

    /// Границы: без подъёма и без запаса — 0; запас разрешает подъём громкости у вырезки (не больше 6 дБ);
    /// неизвестный запас (поток) — частичный преамп: подъём − бюджет лимитера; любые входы — конечные числа.
    @Test func bounds() {
        func b(_ boost: Float, _ headroom: Float) -> (Double, Double) {
            var lo = 0.0, hi = 0.0
            eq_auto_bounds(boost, headroom, &lo, &hi)
            return (lo, hi)
        }
        #expect(b(0, .nan) == (-0.5, 0))
        #expect(b(0, 3) == (-0.5, 3))
        #expect(b(0, 20) == (-0.5, EQ_AUTO_MAX_MAKEUP_DB))
        #expect(b(9, 5) == (-9.5, 2))                                    // 5 + 6 − 9
        #expect(b(12, .nan) == (-12.5, -6))                              // поток: 0 + 6 − 12
        #expect(b(12, -3) == (-12.5, -6))                                // запас < 0 — как нулевой
        for boost in [Float.nan, .infinity, -.infinity, -3, 1e9] {
            for headroom in [Float.nan, .infinity, -.infinity, -40, 1e9] {
                let (lo, hi) = b(boost, headroom)
                #expect(lo.isFinite && hi.isFinite && lo <= hi, "\(boost) \(headroom)")
            }
        }
    }

    /// Авто-громкость не выходит из границ: вырезка без запаса (поток) не поднимается, большой подъём без запаса
    /// опускается не меньше чем на подъём − бюджет лимитера; NaN нигде нет.
    @Test func autoGainStaysInBounds() {
        let x = Music.synth(seconds: 6, kickDB: -6, peakDB: -1.0)
        var car = EQProfile.car
        car.taste = Taste(bassDB: -6, trebleDB: -6)
        let cut = Self.play(Chain.build(profile: car, deltaL: 0), x, gainDB: 0, headroomDB: .nan)
        #expect(cut.autoDB <= 0.001)
        car.taste = Taste(bassDB: 12, trebleDB: 4)
        let boost = Chain.build(profile: car, deltaL: 0)
        let stream = Self.play(boost, x, gainDB: 0, headroomDB: .nan)
        #expect(stream.autoDB <= Float(EQ_AUTO_LIMITER_BUDGET_DB - boost.autoGain.maxBoostDB) + 0.01)
        #expect(stream.autoDB >= Float(-boost.autoGain.maxBoostDB - 0.5) - 0.01)
        #expect(stream.lufs.isFinite)
    }

    /// Движение ползунка (плавная смена кривой) не сбрасывает замер: громкость не прыгает к оценке по розовому шуму.
    @Test func curveChangeKeepsMeasuredLoudness() {
        let x = Music.synth(seconds: 8, kickDB: 3, peakDB: -0.1, drive: 2, kickHz: 38)
        let engine = eq_engine_create()!
        func publish(_ bass: Double) {
            var car = EQProfile.car
            car.taste = Taste(bassDB: bass, trebleDB: 0)
            let chain = Chain.build(profile: car, deltaL: 0)
            _ = chain.specs.withUnsafeBufferPointer {
                eq_publish_auto(engine, $0.baseAddress, Float(chain.autoGain.maxBoostDB), Float(chain.autoGain.priorDB),
                                EQ_SMOOTH)
            }
        }
        publish(9)
        let stream = makeStream(engine, itemGainDB: -9)
        defer { eq_stream_destroy(stream) }
        let buffer = ChannelBuffer(x)
        process(stream, buffer, block: 512, to: 6 * 48_000)
        let settled = eq_stream_auto_gain_db(stream)
        #expect(settled < -4)                                            // саб-бас: заметно ниже оценки (≈ −2,6)
        publish(9.5)
        process(stream, buffer, block: 512, start: 6 * 48_000, from: 6 * 48_000, to: 6 * 48_000 + 4_800)
        #expect(abs(eq_stream_auto_gain_db(stream) - settled) < 0.5)
    }

    /// Блок без авто-громкости («Сравнить», выключен, тест) — авто-усиление ровно 0 дБ, звук как раньше.
    @Test func plainBlockHasNoAutoGain() {
        let engine = makeEngine([Section(.lowShelf, 105, 9, q: 0.7)], gainDB: -9)
        let stream = makeStream(engine)
        defer { eq_stream_destroy(stream) }
        let x = Music.synth(seconds: 2, kickDB: -6, peakDB: -1.0)
        let buffer = ChannelBuffer(x)
        process(stream, buffer)
        #expect(eq_stream_auto_gain_db(stream) == 0)
        let reference = offline([Section(.lowShelf, 105, 9, q: 0.7)], x, gainDB: -9)[0]
        #expect(maxAbsDiff(buffer[0], delayed(reference)) <= 1e-3)
    }
}
