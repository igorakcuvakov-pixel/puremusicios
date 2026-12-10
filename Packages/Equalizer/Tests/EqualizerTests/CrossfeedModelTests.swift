import CEQ
import Core
@testable import Equalizer
import Foundation
import Testing

/// Кроссфид в модели (план 10b, задача 6): настройка профиля; не тронута — по виду выхода (наушники — да, машина и
/// динамик — нет); выключенный эквалайзер глушит; в обходе («Без обработки») работает без лимитера.
@MainActor
@Suite(.cleansTemp)
struct CrossfeedModelTests {
    func controller(_ output: RouteOutput, paths: StoragePaths? = nil) throws -> EQController {
        let eq = EQController(paths: try paths ?? ControllerTests.paths(), log: { _ in }, output: output, volume: 0.5)
        eq.dismissToast()
        return eq
    }

    @Test func defaultsByRouteKind() throws {
        for (output, on) in [(RouteTests.airPods, true), (RouteTests.carPlay, false), (RouteTests.speaker, false)] {
            let eq = try controller(output)
            #expect(eq.isEnabled)                                       // первый запуск — включён (10b)
            #expect(eq.activeProfile.crossfeed == nil)
            #expect(eq.crossfeedOn == on)
            #expect(eq.engine.crossfeedAmount == (on ? 1 : 0))
        }
    }

    /// Машина по Bluetooth: порт — наушники (кроссфид да), «Это машина» — нет.
    @Test func bluetoothCarMarkedAsCarIsOff() throws {
        let eq = try controller(RouteTests.kia)
        #expect(eq.crossfeedOn)
        eq.markCar(RouteTests.kia.key, isCar: true)
        #expect(eq.activeProfileID == EQProfile.car.id)
        #expect(!eq.crossfeedOn)
        #expect(eq.engine.crossfeedAmount == 0)
    }

    /// Выбор живёт у профиля: другой выход со своим профилем — своё; вернулись — выбор на месте, и после перезапуска.
    @Test func choiceIsPerProfileAndPersists() throws {
        let paths = try ControllerTests.paths()
        let eq = try controller(RouteTests.airPods, paths: paths)
        #expect(eq.activeProfileID == EQProfile.headphones.id)
        eq.setCrossfeed(false)
        #expect(!eq.crossfeedOn)
        #expect(eq.engine.crossfeedAmount == 0)
        eq.routeChanged(RouteTests.speaker)                             // «Без обработки»: по умолчанию — нет
        #expect(eq.activeProfileID == EQProfile.flat.id)
        #expect(!eq.crossfeedOn)
        eq.setCrossfeed(true)
        #expect(eq.crossfeedOn)
        #expect(eq.engine.crossfeedAmount == 1)
        eq.routeChanged(RouteTests.airPods)
        #expect(!eq.crossfeedOn)
        #expect(eq.engine.crossfeedAmount == 0)
        eq.flush()
        let reopened = try controller(RouteTests.airPods, paths: paths)
        #expect(!reopened.crossfeedOn)
        #expect(reopened.document.profile(EQProfile.headphones.id)?.crossfeed == false)
        #expect(reopened.document.profile(EQProfile.flat.id)?.crossfeed == true)
        reopened.resetProfile(EQProfile.headphones.id)                  // «Сбросить» — снова по выходу
        #expect(reopened.crossfeedOn)
        #expect(reopened.engine.crossfeedAmount == 1)
    }

    /// Кроссфид — часть эквалайзера: выключили эквалайзер — в движке 0, настройка профиля цела.
    @Test func disabledEqualizerSilencesCrossfeed() throws {
        let eq = try controller(RouteTests.airPods)
        eq.setEnabled(false)
        #expect(eq.crossfeedOn)
        #expect(eq.engine.crossfeedAmount == 0)
        #expect(!eq.wantsTap)
        eq.setEnabled(true)
        #expect(eq.engine.crossfeedAmount == 1)
    }

    /// Новый профиль: «Копия текущего» берёт его кроссфид, «Ровный» — по выходу.
    @Test func newProfileCopiesOrFollowsTheRoute() throws {
        let eq = try controller(RouteTests.airPods)
        eq.setCrossfeed(false)
        let copy = eq.createProfile(name: "Копия", start: .copyOfCurrent, binding: .manual)
        #expect(eq.activeProfileID == copy)
        #expect(eq.activeProfile.crossfeed == false)
        #expect(!eq.crossfeedOn)
        let plain = eq.createProfile(name: "Ровный", start: .flat, binding: .manual)
        #expect(eq.activeProfileID == plain)
        #expect(eq.activeProfile.crossfeed == nil)
        #expect(eq.crossfeedOn)
        #expect(eq.engine.crossfeedAmount == 1)
    }

    /// «Без обработки» с кроссфидом: tap нужен (иначе кроссфида не будет на AVQueuePlayer), но блок — обход:
    /// кривой и лимитера нет. Выключили кроссфид — tap снова не нужен (сигнал плееру).
    @Test func flatWithCrossfeedNeedsTapButStaysBypass() throws {
        let eq = try controller(RouteTests.airPods)
        var changes: [Bool] = []
        eq.onTapNeedChange = { changes.append($0) }
        eq.selectProfile(EQProfile.flat.id, onlyUntilDisconnect: true)
        #expect(!eq.crossfeedOn)                                        // «Без обработки» — по умолчанию без кроссфида
        eq.setCrossfeed(true)
        #expect(eq.crossfeedOn)
        #expect(eq.wantsTap)
        #expect(ControllerTests.params(eq).flags == EQ_PARAMS_BYPASS)
        #expect(eq.engine.crossfeedAmount == 1)
        eq.setCrossfeed(false)
        #expect(!eq.wantsTap)
        #expect(ControllerTests.params(eq).flags == EQ_PARAMS_BYPASS)
        #expect(eq.engine.crossfeedAmount == 0)
        #expect(changes == [false, true, false])
    }

    /// «Без обработки», кроссфид не тронут, наушники: кроссфида нет, tap не нужен — профиль бит-в-бит.
    @Test func flatDefaultsToNoCrossfeedOnHeadphones() throws {
        let eq = try controller(RouteTests.airPods)
        eq.selectProfile(EQProfile.flat.id, onlyUntilDisconnect: true)
        #expect(eq.activeProfile.crossfeed == nil)
        #expect(!eq.crossfeedOn)
        #expect(!eq.wantsTap)
        #expect(eq.engine.crossfeedAmount == 0)
    }

    /// «Без обработки», явное `true` — кроссфид включён.
    @Test func flatExplicitCrossfeedTurnsOn() throws {
        let eq = try controller(RouteTests.airPods)
        eq.selectProfile(EQProfile.flat.id, onlyUntilDisconnect: true)
        eq.setCrossfeed(true)
        #expect(eq.activeProfile.crossfeed == true)
        #expect(eq.crossfeedOn)
        #expect(eq.wantsTap)
    }

    /// Старый файл без ключа читается (nil — по выходу); пустое поле не пишется — схема та же.
    @Test func documentWithoutCrossfeedStaysCompatible() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let plain = try encoder.encode(EQDocument.initial)
        #expect(!String(decoding: plain, as: UTF8.self).contains("crossfeed"))
        #expect(try decoder.decode(EQDocument.self, from: plain).profiles.allSatisfy { $0.crossfeed == nil })
        var chosen = EQDocument.initial
        chosen.profiles[1].crossfeed = false
        let back = try decoder.decode(EQDocument.self, from: try encoder.encode(chosen))
        #expect(back.profile(EQProfile.headphones.id)?.crossfeed == false)
        #expect(back.schemaVersion == EQDocument.currentSchema)
        // Старый файл целиком (до задачи 6): на AirPods — по выходу, да.
        let eq = try controller(RouteTests.airPods, paths: try ControllerTests.paths(RouteTests.start))
        #expect(eq.activeProfile.crossfeed == nil)
        #expect(eq.crossfeedOn)
    }
}
