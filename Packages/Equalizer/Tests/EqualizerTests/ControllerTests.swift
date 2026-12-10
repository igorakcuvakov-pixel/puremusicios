import CEQ
import Core
@testable import Equalizer
import Foundation
import Testing

struct ChainTests {
    @Test func exampleAChain() {
        var profile = ExampleA.profile
        profile.taste = Taste(bassDB: 4, trebleDB: -1)
        let chain = Chain.build(profile: profile, deltaL: 12)
        #expect(abs(chain.loudnessDB - 6.24) < 1e-9)
        #expect(abs(chain.preampDB - -10.5655) < 0.005)
        #expect(abs(chain.bypassDB - -9.0024) < 0.005)
        #expect(chain.slots.map(\.kind) == [.lowShelf, .highShelf, .firstOrderLowShelf, .lowShelf, .peak, .peak, .peak, .peak,
                                            .highShelf] + Array(repeating: .identity, count: SectionSlot.count - 9))
        #expect(chain.specs.count == 2 * SectionSlot.count)
        #expect(chain.specs[SectionSlot.count].kind == chain.specs[0].kind && chain.specs[SectionSlot.count].gain_db == 4)
        let curve = chain.curve
        #expect(curve.count == 121)
        #expect(abs(curve[0].total - 10.57) < 0.01)
    }

    /// Вкус и тонкомпенсация с 0 dB остаются своим типом (решение 9), преамп 0.
    @Test func flatChainKeepsSlotKinds() {
        let chain = Chain.build(profile: .flat, deltaL: 0)
        #expect(chain.slots[0].kind == .lowShelf && chain.slots[0].gainDB == 0)
        #expect(chain.slots[2].kind == .firstOrderLowShelf && chain.slots[2].gainDB == 0)
        #expect(chain.preampDB == 0 && chain.bypassDB == 0)
    }

    /// M3: значения из файла режутся при сборке цепочки — вкус в диапазонах вида, нечисловые фильтры отброшены.
    @Test func buildClampsStoredValues() {
        var profile = ExampleA.profile
        profile.taste = Taste(bassDB: 40, trebleDB: -30)
        profile.correction?.filters.append(FilterSpec(kind: .peak, freqHz: 1000, gainDB: .nan, q: 1))
        profile.correction?.filters.append(FilterSpec(kind: .peak, freqHz: .infinity, gainDB: 3, q: 1))
        let chain = Chain.build(profile: profile, deltaL: 0)
        #expect(chain.taste.prefix(2).map(\.gainDB) == [10, -6])
        #expect(chain.correction.count == ExampleA.filters.count)
        #expect(chain.preampDB.isFinite && chain.bypassDB.isFinite)
        profile.kind = .car
        #expect(Chain.build(profile: profile, deltaL: 0).taste.prefix(2).map(\.gainDB) == [12, -6])
    }

    /// Только коррекция Example A: честный преамп −2,8 → «Бас» +4 → −4,5 (§7.3) — теперь граница выброса для tap,
    /// а не звучащее усиление: подпись говорит про громкость как без эквалайзера.
    @Test func captionMovesWithBass() {
        var profile = ExampleA.profile
        profile.taste = .neutral
        let before = Chain.build(profile: profile, deltaL: 0)
        profile.taste = Taste(bassDB: 4, trebleDB: 0)
        let after = Chain.build(profile: profile, deltaL: 0)
        #expect(abs(before.preampDB - -2.8474) < 0.005)
        #expect(abs(after.preampDB - -4.4816) < 0.02)
        #expect(abs(before.autoGain.maxBoostDB - 2.8474) < 0.005)
        #expect(abs(after.autoGain.maxBoostDB - 4.4816) < 0.02)
        #expect(after.autoGain.priorDB < before.autoGain.priorDB)          // бас громче — оценка до замера ниже
    }
}

@MainActor
struct EQEngineTests {
    static func params(_ engine: EQEngine) -> eq_params {
        var params = eq_params()
        _ = eq_debug_read_params(engine.raw, &params)
        return params
    }

    /// 100 публикаций подряд → одна сразу, одна через ≤ 1/60 с; итог — последняя; провал среди слитых побеждает.
    /// Часы стоят (шов M18): все 99 публикаций «в одном кадре», сколько бы ни занял MainActor под нагрузкой.
    @Test func coalescesAndDipWins() async throws {
        let frozen = ContinuousClock.now
        let engine = EQEngine(now: { frozen })
        let specs = Chain.identitySpecs
        engine.publish(specs, gainDB: -1, transition: EQ_SMOOTH)
        #expect(engine.status.published_version == 1)
        engine.publish(specs, gainDB: -2, transition: EQ_DIP)
        for i in 3...100 { engine.publish(specs, gainDB: -Double(i), transition: EQ_SMOOTH) }
        #expect(engine.status.published_version == 1)
        // Отложенная запись — задача на MainActor; параллельные тесты могут её задержать: ждём до 3 с.
        let start = ContinuousClock.now
        while engine.status.published_version < 2, ContinuousClock.now - start < .seconds(3) {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(engine.status.published_version == 2)
        let params = Self.params(engine)
        #expect(params.chain_gain_db == -100)
        #expect(params.transition == EQ_DIP.rawValue)
    }

    @Test func gainIsNeverPositive() {
        let engine = EQEngine()
        engine.publish(Chain.identitySpecs, gainDB: 3, transition: EQ_SMOOTH)
        #expect(Self.params(engine).chain_gain_db == 0)
    }
}

@MainActor
@Suite(.cleansTemp)
struct ControllerTests {
    static let speaker = RouteTests.speaker
    static let airPods = RouteTests.airPods

    static func paths(_ document: EQDocument? = nil) throws -> StoragePaths {
        let paths = StoragePaths(root: TempFiles.url("eqc"))
        if let document {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try FileManager.default.createDirectory(at: paths.equalizerURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try encoder.encode(document).write(to: paths.equalizerURL)
        }
        return paths
    }

    static func params(_ eq: EQController) -> eq_params {
        eq.engine.flush()
        return EQEngineTests.params(eq.engine)
    }

    /// «Распознать»: пока выход держат, мелькания выхода профиль и тост не трогают; отпустили — один пересчёт.
    @Test func heldRouteIgnoresBlipsAndCatchesUpOnRelease() throws {
        let eq = EQController(paths: try Self.paths(RouteTests.start), log: { _ in }, output: Self.speaker, volume: 0.375)
        eq.holdRoute()
        eq.routeChanged(RouteTests.kia)
        eq.routeChanged(Self.speaker)
        #expect(eq.output == Self.speaker)
        #expect(eq.toast == nil)
        eq.releaseRoute()                                               // вернулся тот же выход — тишина
        #expect(eq.output == Self.speaker)
        #expect(eq.activeProfileID == "flat")
        #expect(eq.toast == nil)

        eq.holdRoute()
        eq.routeChanged(Self.airPods)                                   // за время записи подключили наушники
        #expect(eq.activeProfileID == "flat")
        eq.releaseRoute()
        #expect(eq.output == Self.airPods)
        #expect(eq.activeProfileID == "p-5c1e0a7e")
        #expect(eq.toast?.text == "Профиль: AirPods Pro 2")
        eq.releaseRoute()                                               // второй раз — ничего
        eq.routeChanged(Self.speaker)                                   // и дальше смены выхода как обычно
        #expect(eq.output == Self.speaker)
    }

    @Test func launchOnSpeakerIsFlatWithoutToast() throws {
        let eq = EQController(paths: try Self.paths(), log: { _ in }, output: Self.speaker, volume: 0.5)
        #expect(eq.activeProfileID == "flat")
        #expect(eq.toast == nil)
        #expect(Self.params(eq).chain_gain_db == 0)
        #expect(eq.outputTitle == "Динамик iPhone · Динамик")
    }

    /// Example A: AirPods на 6/16 при эталоне 10/16 → подъём 10,57 дБ уходит в tap границей выброса, звучит
    /// авто-громкость (громкость как без эквалайзера); «Сравнить» — без кривой и без поправки.
    @Test func exampleAOnAirPods() throws {
        let eq = EQController(paths: try Self.paths(RouteTests.start), log: { _ in }, output: Self.speaker, volume: 0.375)
        eq.routeChanged(Self.airPods)
        #expect(eq.activeProfileID == "p-5c1e0a7e")
        #expect(eq.toast?.text == "Профиль: AirPods Pro 2")
        #expect(eq.toast?.seconds == 2.5)
        #expect(eq.caption == "Громкость как без эквалайзера · тонкомпенсация +6,2 дБ (громкость 6/16)")
        var params = Self.params(eq)
        #expect(params.flags == EQ_PARAMS_AUTO_GAIN)
        #expect(params.chain_gain_db == 0)
        #expect(abs(params.max_boost_db - 10.5655) < 0.005)
        #expect(abs(params.prior_db - Float(eq.chain.autoGain.priorDB)) < 1e-4)
        #expect(params.prior_db < 0 && params.prior_db > params.max_boost_db * -1)
        #expect(params.transition == EQ_DIP.rawValue)
        #expect(params.specs.2.kind == EQ_LS1.rawValue && abs(params.specs.2.gain_db - 6.24) < 1e-5)
        eq.setComparing(true)
        params = Self.params(eq)
        #expect(params.chain_gain_db == 0 && params.flags == 0)
        #expect(params.specs.0.kind == EQ_IDENTITY.rawValue)
        eq.setComparing(false)
        _ = Self.params(eq)                                           // провал «Сравнить» записан
        eq.volumeChanged(0.625)                                       // на эталоне тонкомпенсации нет
        params = Self.params(eq)
        #expect(params.transition == EQ_SMOOTH.rawValue)
        #expect(abs(params.max_boost_db - 4.4816) < 0.02)
    }

    /// Баг «в машине тише», подозрение (b): громкость телефона в машине тонкомпенсацию не двигает — даже если в файле
    /// у «Машины» тонкомпенсация включена и у привязки есть эталон (CarPlay и Bluetooth-машина).
    @Test func carLoudnessIgnoresPhoneVolume() throws {
        var document = EQDocument(enabled: true)
        if let i = document.profiles.firstIndex(where: { $0.id == "car" }) { document.profiles[i].loudness = true }
        let date = Date(timeIntervalSince1970: 1_796_493_731)
        document.bindings = [
            RouteBinding(key: RouteTests.carPlay.key, label: "CarPlay", kind: .car, profileID: "car",
                         referenceVolume: 0.9, lastSeen: date),
            RouteBinding(key: RouteTests.kia.key, label: "Kia Ceed", kind: .car, profileID: "car",
                         referenceVolume: 0.9, lastSeen: date),
        ]
        for output in [RouteTests.carPlay, RouteTests.kia] {
            let eq = EQController(paths: try Self.paths(document), log: { _ in }, output: output, volume: 0.1)
            #expect(eq.activeProfileID == "car")
            #expect(eq.chain.loudnessDB == 0, "\(output.portName)")
            eq.volumeChanged(0.05)
            #expect(eq.chain.loudnessDB == 0)
            #expect(eq.chain.autoGain.maxBoostDB == 0)                      // «Машина» по умолчанию — ровная
        }
    }

    /// Example D шаги 4–5: новое устройство → тост с кнопками → «Это машина» → «Машина».
    @Test func newDeviceThenCar() throws {
        let eq = EQController(paths: try Self.paths(RouteTests.start), log: { _ in }, output: Self.speaker, volume: 0.5)
        eq.routeChanged(RouteTests.kia)
        #expect(eq.activeProfileID == "headphones")
        #expect(eq.toast?.text == "Новое устройство «Kia Ceed»")
        #expect(eq.toast?.buttons.map(\.title) == ["Настроить", "Это машина"])
        #expect(eq.toast?.seconds == 6)
        eq.perform(.thisIsCar)
        #expect(eq.activeProfileID == "car")
        #expect(eq.toast?.text == "Профиль: Машина")
        #expect(eq.binding?.kind == .car)
        #expect(eq.loudnessBlocker == nil || eq.output.kind == .headphones)
        #expect(eq.bassRange == EQConstants.carBass)
    }

    /// Ползунок пишет файл с задержкой (flush — сразу); выключение — 16 тождественных секций и 0 dB.
    @Test func tasteAndEnable() throws {
        let paths = try Self.paths(RouteTests.start)
        let eq = EQController(paths: paths, log: { _ in }, output: Self.airPods, volume: 0.625)
        eq.setTaste(bass: 12, treble: 1)                              // наушники: бас до +10
        #expect(eq.activeProfile.taste == Taste(bassDB: 10, trebleDB: 1))
        eq.flush()                                                    // то же, что уход в фон
        let saved = EQStore(url: paths.equalizerURL).document
        #expect(saved.profile("p-5c1e0a7e")?.taste == Taste(bassDB: 10, trebleDB: 1))
        eq.setEnabled(false)
        let params = Self.params(eq)
        #expect(params.chain_gain_db == 0 && params.specs.0.kind == EQ_IDENTITY.rawValue)
        #expect(eq.statusText(nowPlayingID: nil, isStream: false) == nil)
    }

    /// Коррекция на встроенных «Наушниках» → свой профиль «AirPods Pro 2», привязанный к выходу.
    @Test func correctionOnBuiltinCreatesProfile() throws {
        let eq = EQController(paths: try Self.paths(), log: { _ in }, output: Self.airPods, volume: 0.5)
        #expect(eq.activeProfileID == "headphones")
        eq.dismissToast()
        let correction = Correction(source: .builtin(id: "airpods-pro-2"), filters: ExampleA.filters,
                                    declaredPreampDB: -3.3, clampNotes: [])
        eq.setCorrection(correction)
        #expect(eq.activeProfile.name == "AirPods Pro 2")
        #expect(!eq.activeProfile.builtin)
        #expect(eq.binding?.profileID == eq.activeProfileID)
        #expect(eq.document.profile("headphones")?.correction == nil)
        #expect(abs(eq.chain.preampDB - -2.8474) < 0.005)
    }

    @Test func limiterIndicatorBurnsOneSecond() throws {
        let eq = EQController(paths: try Self.paths(), log: { _ in }, output: Self.speaker, volume: 0.5)
        eq.engine.publish(Chain.identitySpecs, gainDB: 0, transition: EQ_SMOOTH)
        eq.engine.flush()
        let stream = eq_stream_create(eq.engine.raw, 0)
        defer { eq_stream_destroy(stream) }
        _ = eq_stream_prepare(stream, 48_000, 1, true)
        let t0 = ContinuousClock.now
        eq.pollLimiter(at: t0)
        #expect(!eq.limiterLit)
        var loud = [Float](repeating: 1.2, count: 512)                // +1,6 dBFS → лимитер
        loud.withUnsafeMutableBufferPointer { buffer in
            var channels: [UnsafeMutablePointer<Float>?] = [buffer.baseAddress]
            channels.withUnsafeMutableBufferPointer { eq_stream_process(stream, $0.baseAddress, 1, 512, 0, 0) }
        }
        eq.pollLimiter(at: t0 + .milliseconds(100))
        #expect(eq.limiterLit)
        eq.pollLimiter(at: t0 + .milliseconds(1050))
        #expect(eq.limiterLit)
        eq.pollLimiter(at: t0 + .milliseconds(1150))
        #expect(!eq.limiterLit)
    }
}
