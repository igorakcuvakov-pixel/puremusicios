import CEQ
import Core
@testable import Equalizer
import Foundation
import Testing

/// «Громче» в модели (план 25): настройка профиля (как кроссфид), по умолчанию выключено; терпимое чтение; разовая
/// заметка о слухе; «Без обработки» с «Громче» — не обход; индикатор лимитера при «Громче» — только «тяжело».
@MainActor
@Suite(.cleansTemp)
struct LouderModelTests {
    func controller(_ output: RouteOutput = RouteTests.airPods, paths: StoragePaths? = nil) throws -> EQController {
        let eq = EQController(paths: try paths ?? ControllerTests.paths(), log: { _ in }, output: output, volume: 0.5)
        eq.dismissToast()
        return eq
    }

    static func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: Data(json.utf8))
    }

    // MARK: - Документ

    /// Старый файл без ключей читается: «Громче» не тронуто (выкл.), заметки не было; пустые поля не пишутся.
    @Test func oldDocumentStaysCompatible() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let plain = String(decoding: try encoder.encode(EQDocument.initial), as: UTF8.self)
        #expect(!plain.contains("louder"))
        let back = try Self.decode(EQDocument.self, plain)
        #expect(back.profiles.allSatisfy { $0.louder == nil })
        #expect(back.louderNoteShown == nil)
        #expect(back.schemaVersion == EQDocument.currentSchema)
        var chosen = EQDocument.initial
        chosen.profiles[1].louder = Louder(on: true, amount: 0.75)
        chosen.louderNoteShown = true
        let again = try Self.decode(EQDocument.self, String(decoding: try encoder.encode(chosen), as: UTF8.self))
        #expect(again.profile(EQProfile.headphones.id)?.louder == Louder(on: true, amount: 0.75))
        #expect(again.louderNoteShown == true)
        let eq = try controller(paths: try ControllerTests.paths(RouteTests.start))     // файл до плана 25
        #expect(eq.louder == .off)
        #expect(!eq.louderActive)
        #expect(eq.engine.louderTargetDB == 0)
    }

    /// Мусор в значении — выключено и 50 %, документ не ломается; доля зажата в 0…1.
    @Test func louderDecodingIsTolerant() throws {
        #expect(try Self.decode(Louder.self, #"{"on": true}"#) == Louder(on: true, amount: 0.5))
        #expect(try Self.decode(Louder.self, #"{"amount": 3}"#) == Louder(on: false, amount: 1))
        #expect(try Self.decode(Louder.self, #"{"on": "да", "amount": "много"}"#) == .off)
        #expect(try Self.decode(Louder.self, #""громко""#) == .off)
        #expect(try Self.decode(Louder.self, #"{"amount": -1}"#).amount == 0)
        let profile = try Self.decode(EQProfile.self, #"""
            {"id": "p-1", "name": "Ночь", "kind": "headphones", "builtin": false,
             "taste": {"bassDB": 0, "trebleDB": 0}, "loudness": false, "louder": [1, 2]}
            """#)
        #expect(profile.louder == .off)
        #expect(Louder(on: true, amount: 0.5).targetDB == 6)
        #expect(Louder(on: false, amount: 1).targetDB == 0)
        #expect(Louder(on: true, amount: .nan).amount == EQConstants.louderDefaultAmount)
    }

    /// Новый профиль: копия берёт «Громче» текущего, «Ровный» и пресет — выключено; дубликат — копия; «Сбросить» — nil.
    @Test func profileEditorCarriesOrClearsLouder() throws {
        var current = EQProfile.headphones
        current.louder = Louder(on: true, amount: 0.8)
        let copy = ProfileEditor.make(id: "p-1", name: "К", start: .copyOfCurrent, current: current, output: .headphones)
        #expect(copy.louder == current.louder)
        let flat = ProfileEditor.make(id: "p-2", name: "Р", start: .flat, current: current, output: .headphones)
        #expect(flat.louder == nil)
        let preset = ProfileEditor.make(id: "p-3", name: "П", start: .preset(EQPreset.all[0]), current: current,
                                        output: .headphones)
        #expect(preset.louder == nil)
        var document = EQDocument.initial
        document.profiles[1] = current
        let (duplicated, id) = try #require(ProfileEditor.duplicate(EQProfile.headphones.id, newID: "p-4", in: document))
        #expect(duplicated.profile(id)?.louder == current.louder)
        #expect(ProfileEditor.reset(EQProfile.headphones.id, in: document).profile(EQProfile.headphones.id)?.louder == nil)
    }

    // MARK: - Контроллер

    /// Включение: цель в движке = доля · 8 дБ; заметка о слухе — только самый первый раз (и после перезапуска — нет);
    /// выбор живёт у профиля и переживает перезапуск.
    @Test func turningOnShowsHearingNoteOnce() throws {
        let paths = try ControllerTests.paths()
        let eq = try controller(paths: paths)
        #expect(eq.activeProfileID == EQProfile.headphones.id)
        #expect(eq.setLouder(true))
        #expect(eq.louderActive)
        #expect(eq.louderTargetDB == 6)
        #expect(eq.engine.louderTargetDB == 6)
        #expect(eq.document.louderNoteShown == true)
        #expect(!eq.setLouder(false))
        #expect(eq.engine.louderTargetDB == 0)
        #expect(!eq.setLouder(true))
        eq.setLouderAmount(0.53)                                         // шаг 5 %
        #expect(eq.louder.amount == 0.55)
        #expect(abs(Double(eq.engine.louderTargetDB) - 6.6) < 1e-5)
        eq.setLouderAmount(7)
        #expect(eq.louder.amount == 1)
        #expect(eq.engine.louderTargetDB == 12)
        eq.routeChanged(RouteTests.speaker)                              // «Без обработки»: своё — не тронуто
        #expect(!eq.louderActive)
        #expect(eq.engine.louderTargetDB == 0)
        eq.routeChanged(RouteTests.airPods)
        #expect(eq.engine.louderTargetDB == 12)
        eq.flush()
        let reopened = try controller(paths: paths)
        #expect(reopened.louder == Louder(on: true, amount: 1))
        #expect(reopened.engine.louderTargetDB == 12)
        #expect(!reopened.setLouder(true))
    }

    /// Выключенный эквалайзер глушит «Громче» (настройка цела); доля 0 — тоже не звучит.
    @Test func disabledEqualizerOrZeroAmountSilencesLouder() throws {
        let eq = try controller()
        eq.setLouder(true)
        eq.setEnabled(false)
        #expect(eq.louder.on)
        #expect(!eq.louderActive)
        #expect(eq.engine.louderTargetDB == 0)
        eq.setEnabled(true)
        #expect(eq.engine.louderTargetDB == 6)
        eq.setLouderAmount(0)
        #expect(!eq.louderActive)
        #expect(eq.engine.louderTargetDB == 0)
    }

    /// «Без обработки» с «Громче»: tap нужен и блок не обход (ровная кривая + максимайзер + лимитер); выключили —
    /// снова обход бит-в-бит и tap не нужен.
    @Test func flatWithLouderLeavesBypass() throws {
        let eq = try controller()
        var changes: [Bool] = []
        eq.onTapNeedChange = { changes.append($0) }
        eq.selectProfile(EQProfile.flat.id, onlyUntilDisconnect: true)
        #expect(ControllerTests.params(eq).flags == EQ_PARAMS_BYPASS)
        #expect(!eq.wantsTap)
        eq.setLouder(true)
        #expect(eq.wantsTap)
        #expect(ControllerTests.params(eq).flags & EQ_PARAMS_BYPASS == 0)
        #expect(eq.engine.louderTargetDB == 6)
        eq.setLouder(false)
        #expect(!eq.wantsTap)
        #expect(ControllerTests.params(eq).flags == EQ_PARAMS_BYPASS)
        #expect(changes == [false, true, false])
    }

    /// Индикатор при «Громче» горит только когда лимитер работает тяжело (сильнее −3 дБ): лёгкое касание (−0,5 dBFS)
    /// не зажигает, перегруз +6 дБ — зажигает. Без «Громче» — как раньше, от любого срабатывания
    /// (`limiterIndicatorBurnsOneSecond`). Динамик: «Без обработки» + «Громче» — ровная кривая, без авто-громкости.
    @Test func limiterIndicatorWithLouderMeansHard() throws {
        let eq = try controller(RouteTests.speaker)
        eq.setLouder(true)
        eq.engine.flush()
        let stream = eq_stream_create(eq.engine.raw, 0)
        defer { eq_stream_destroy(stream) }
        _ = eq_stream_prepare(stream, 48_000, 1, true)
        func push(_ dbfs: Double, at start: Int64) {
            var x = (0..<4_800).map { Float(pow(10, dbfs / 20) * sin(2 * .pi * 1_000 * Double($0) / 48_000)) }
            x.withUnsafeMutableBufferPointer { buffer in
                var channels: [UnsafeMutablePointer<Float>?] = [buffer.baseAddress]
                channels.withUnsafeMutableBufferPointer { eq_stream_process(stream, $0.baseAddress, 1, 4_800, start, 0) }
            }
        }
        let t0 = ContinuousClock.now
        eq.pollLimiter(at: t0)
        push(-0.5, at: 0)                                                // громко: «Громче» молчит, лимитер касается
        #expect(eq_limiter_hits(eq.engine.raw) > 0)
        #expect(eq_limiter_hard_hits(eq.engine.raw) == 0)
        eq.pollLimiter(at: t0 + .milliseconds(100))
        #expect(!eq.limiterLit)
        push(6, at: 4_800)
        eq.pollLimiter(at: t0 + .milliseconds(200))
        #expect(eq.limiterLit)
        eq.pollLimiter(at: t0 + .milliseconds(1_250))
        #expect(!eq.limiterLit)
    }
}
