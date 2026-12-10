import CEQ
import Core
@testable import Equalizer
import Foundation
import Testing

@MainActor
final class Playing {
    var value = true
}

/// Правки ревью плана 10 в контроллере, хранилище и документе (I1, M11–M14, M17, оговорки первого запуска).
@MainActor
@Suite(.cleansTemp)
struct ReviewFixTests {
    static func params(_ eq: EQController) -> eq_params { ControllerTests.params(eq) }

    static func onAirPods(enabled: Bool = true) throws -> EQController {
        var document = RouteTests.start
        document.enabled = enabled
        if !enabled { document.enabledByUser = true }                // выключил сам (иначе 10b включит по умолчанию)
        let eq = EQController(paths: try ControllerTests.paths(document), log: { _ in }, output: RouteTests.airPods,
                              volume: 0.625)
        eq.dismissToast()
        return eq
    }

    /// I1 + M11: выключенный эквалайзер и «Без обработки» публикуют bypass (бит-в-бит, без лимитера) и tap не просят;
    /// смена нужности tap — сигнал плееру пересобрать сохранённые треки.
    @Test func tapNeedFollowsEnabledAndFlat() throws {
        let eq = try Self.onAirPods()
        var changes: [Bool] = []
        eq.onTapNeedChange = { changes.append($0) }
        #expect(eq.wantsTap)
        #expect(Self.params(eq).flags == EQ_PARAMS_AUTO_GAIN)
        eq.setEnabled(false)
        #expect(!eq.wantsTap)
        #expect(Self.params(eq).flags == EQ_PARAMS_BYPASS)
        eq.setEnabled(true)
        eq.routeChanged(RouteTests.speaker)                             // динамик — «Без обработки»
        #expect(eq.activeProfileID == "flat")
        #expect(!eq.wantsTap)
        #expect(Self.params(eq).flags == EQ_PARAMS_BYPASS)
        eq.setEnabled(false)                                            // на «Без обработки» tap и так не нужен
        eq.setEnabled(true)
        eq.routeChanged(RouteTests.airPods)
        #expect(changes == [false, true, false, true])
    }

    /// План 10b: сохранённый трек на своём движке — у элемента контекст узла, строка состояния молчит (а не «со
    /// следующего трека»); контекст не встал (больше двух каналов) — «Не применяется»; освобождён — элемента больше нет.
    @Test func engineNodeItemsCountAsConnected() throws {
        let eq = try Self.onAirPods()
        let node = eq.engine.node
        let first = try #require(node.makeContext(itemID: "a", gainDB: -3, peakDB: -12, sampleRate: 48_000, channels: 2))
        let again = try #require(node.makeContext(itemID: "a", gainDB: -3, peakDB: -12, sampleRate: 48_000, channels: 2))
        #expect(eq.statusText(nowPlayingID: "a", isStream: false) == nil)
        #expect(node.makeContext(itemID: "b", gainDB: 0, peakDB: nil, sampleRate: 48_000, channels: 3) == nil)
        #expect(eq.statusText(nowPlayingID: "b", isStream: false) == "Не применяется к текущему треку")
        node.freeContext(first)                                         // повтор одного: второй контекст того же трека жив
        #expect(eq.statusText(nowPlayingID: "a", isStream: false) == nil)
        node.freeContext(again)
        #expect(eq.statusText(nowPlayingID: "a", isStream: false) == EQController.nextItemNote)
    }

    /// I1: поток собран без tap (эквалайзер был выключен) — после включения честная строка и тихий тост.
    @Test func streamWithoutTapWaitsForNextItem() throws {
        let eq = try Self.onAirPods(enabled: false)
        #expect(eq.statusText(nowPlayingID: "s1", isStream: true) == nil)
        eq.setEnabled(true)
        #expect(eq.statusText(nowPlayingID: "s1", isStream: true) == "Эквалайзер включится со следующего трека")
        eq.noteStreamWithoutTap()
        #expect(eq.toast?.text == "Эквалайзер включится со следующего трека")
        #expect(eq.toast?.buttons.isEmpty == true)
        eq.markTapped("s2")
        #expect(eq.statusText(nowPlayingID: "s2", isStream: true) == nil)
        eq.setEnabled(false)
        eq.dismissToast()
        eq.noteStreamWithoutTap()                                       // выключили — говорить нечего
        #expect(eq.toast == nil)
    }

    /// M12: tap стоит, музыка играет, а опубликованный блок за 1 с так и не применён — «не подключился».
    /// Статус обновляется опросом 10 Гц (наблюдаемое свойство), а не только при перерисовке.
    @Test func notConnectedAfterOneSecond() throws {
        let eq = try Self.onAirPods()
        let playing = Playing()
        eq.isPlaying = { playing.value }
        eq.markTapped("a")
        let t0 = ContinuousClock.now
        eq.pollLimiter(at: t0)
        #expect(eq.statusText(nowPlayingID: "a", isStream: false) == nil)
        eq.pollLimiter(at: t0 + .milliseconds(1_100))
        #expect(eq.statusText(nowPlayingID: "a", isStream: false) == "Эквалайзер к звуку не подключился")
        // Буфер прошёл через tap — блок применён, строка уходит.
        let stream = eq_stream_create(eq.engine.raw, 0)!
        defer { eq_stream_destroy(stream) }
        _ = eq_stream_prepare(stream, 48_000, 2, true)
        var l = [Float](repeating: 0, count: 480), r = l
        l.withUnsafeMutableBufferPointer { lp in
            r.withUnsafeMutableBufferPointer { rp in
                var channels: [UnsafeMutablePointer<Float>?] = [lp.baseAddress, rp.baseAddress]
                channels.withUnsafeMutableBufferPointer { eq_stream_process(stream, $0.baseAddress, 2, 480, 0, 0) }
            }
        }
        eq.pollLimiter(at: t0 + .milliseconds(1_200))
        #expect(eq.statusText(nowPlayingID: "a", isStream: false) == nil)
        eq.setTaste(bass: 3, treble: 0)                                 // новая публикация, но пауза — не проверяем
        eq.engine.flush()
        playing.value = false
        eq.pollLimiter(at: t0 + .milliseconds(2_500))
        eq.pollLimiter(at: t0 + .milliseconds(4_000))
        #expect(eq.statusText(nowPlayingID: "a", isStream: false) == nil)
    }

    /// M13: запись не удалась — ошибка видна (баннер), а не только строка в журнале.
    @Test func saveErrorIsVisible() throws {
        let paths = try ControllerTests.paths()
        let eq = EQController(paths: paths, log: { _ in }, output: RouteTests.airPods, volume: 0.625)
        let folder = paths.equalizerURL.deletingLastPathComponent()
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a folder".utf8).write(to: folder)                 // на месте папки — файл: запись падает
        eq.setEnabled(true)
        #expect(eq.saveError != nil)
        eq.saveError = nil
        try FileManager.default.removeItem(at: folder)
        eq.setEnabled(false)
        #expect(eq.saveError == nil)
        #expect(FileManager.default.fileExists(atPath: paths.equalizerURL.path))
    }

    /// M14: файл есть, но не читается (не «нет файла») — документ только в памяти, файл не перезаписывается.
    @Test func unreadableFileIsNeverOverwritten() throws {
        let paths = try ControllerTests.paths()
        try? FileManager.default.removeItem(at: paths.equalizerURL)
        try FileManager.default.createDirectory(at: paths.equalizerURL, withIntermediateDirectories: true)
        let store = EQStore(url: paths.equalizerURL)
        #expect(store.issue == .unreadable)
        #expect(store.issue?.banner == "Настройки эквалайзера не прочитались — изменения не сохраняю")
        store.update(immediately: true) { $0.enabled = true }
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: paths.equalizerURL.path, isDirectory: &isDirectory))
        #expect(isDirectory.boolValue)
        #expect(store.writeError == nil)
    }

    /// M17: значение по умолчанию у init — как у первого запуска; enabledByUser — необязательное поле.
    @Test func enabledByUserIsOptionalAndSetByUser() throws {
        #expect(EQDocument().enabled == EQConstants.enabledOnFirstRun)
        #expect(EQDocument.initial.enabledByUser == nil)
        let old = #"{"schemaVersion":1,"enabled":false,"profiles":[],"bindings":[],"pin":null}"#
        let decoded = try JSONDecoder().decode(EQDocument.self, from: Data(old.utf8))
        #expect(decoded.enabledByUser == nil)
        let eq = try Self.onAirPods()
        #expect(eq.document.enabledByUser == nil)
        eq.setEnabled(false)
        #expect(eq.document.enabledByUser == true)
        let encoded = String(decoding: try JSONEncoder().encode(EQDocument.initial), as: UTF8.self)
        #expect(!encoded.contains("enabledByUser"))                     // старый формат остаётся старым
    }

    /// Правки при выключенном — подпись «не слышны» с «Включить»; коррекция и итог теста включают сами, с тостом.
    @Test func editsWhileOffAreExplained() throws {
        let eq = try Self.onAirPods(enabled: false)
        #expect(!eq.showsOffNote)
        eq.setTaste(bass: 2, treble: 0)
        #expect(eq.showsOffNote)
        #expect(EQController.offNote == "Эквалайзер выключен — изменения не слышны")
        eq.setEnabled(true)
        #expect(!eq.showsOffNote)
        eq.setEnabled(false)
        try eq.applyBuiltinCorrection("airpods-pro-2")
        #expect(eq.isEnabled)
        #expect(eq.document.enabledByUser == true)
        #expect(eq.toast?.text == "Эквалайзер включён")
        eq.setEnabled(false)
        let record = TestRecord(at: Date(timeIntervalSince1970: 0), axes: "headphones2", trials: [],
                                controlsInconsistent: 0, confirmScore: nil, result: Taste(bassDB: 3, trebleDB: 1))
        eq.applyTestResult(record)
        #expect(eq.isEnabled)
        #expect(eq.toast?.text == "Эквалайзер включён")
    }
}
