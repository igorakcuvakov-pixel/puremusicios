import Foundation
import Testing
@testable import Settings

extension SettingsKey where Value == PlayerScreenLayout {
    static var testScreenLayout: Self { .init("test.screenLayout", default: .standard) }
}

/// Каждый тест — в своём домене UserDefaults, домен стирается в конце.
@MainActor
private func withDefaults(_ body: (UserDefaults) throws -> Void) rethrows {
    let suite = "plastinka.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    try body(defaults)
}

private func decode(_ json: String) throws -> PlayerScreenLayout {
    try JSONDecoder().decode(PlayerScreenLayout.self, from: Data(json.utf8))
}

@Suite struct PlayerScreenLayoutTests {
    @Test func standardIsTheRedesignAScreen() {
        let layout = PlayerScreenLayout.standard
        #expect(layout.visibleRows == [.cover, .title, .progress, .transport, .tiles])
        #expect(layout.rows.map(\.element) == [.cover, .title, .progress, .transport, .volume, .tiles])
        #expect(layout.isOn(.volume) == false)
        #expect(layout.visibleTiles == [.lyrics, .queue, .equalizer, .radio])
        #expect(layout.tiles.map(\.element) == [.lyrics, .queue, .equalizer, .radio, .shuffle, .repeatMode, .output])
        for detail in PlayerDetail.allCases { #expect(layout.shows(detail)) }
    }

    @Test func everyElementHasRussianTitleAndEveryTileAnIcon() {
        for row in PlayerRow.allCases { #expect(!row.title.isEmpty) }
        for tile in PlayerTile.allCases {
            #expect(!tile.title.isEmpty)
            #expect(!tile.systemImage.isEmpty)
        }
        for detail in PlayerDetail.allCases { #expect(!detail.title.isEmpty) }
    }

    @Test func movingRowsFollowsOnMoveSemantics() {
        var layout = PlayerScreenLayout.standard
        // Обложку — после кнопок: место назначения считается в исходном массиве (как у SwiftUI `onMove`).
        layout.moveRows(from: [0], to: 4)
        #expect(layout.rows.map(\.element) == [.title, .progress, .transport, .cover, .volume, .tiles])
        // Плитки — наверх.
        layout.moveRows(from: [5], to: 0)
        #expect(layout.rows.map(\.element) == [.tiles, .title, .progress, .transport, .cover, .volume])
        #expect(layout.visibleRows == [.tiles, .title, .progress, .transport, .cover])
    }

    @Test func movingSeveralTilesKeepsTheirOrder() {
        var layout = PlayerScreenLayout.standard
        layout.moveTiles(from: [2, 3], to: 0)
        #expect(layout.tiles.map(\.element) == [.equalizer, .radio, .lyrics, .queue, .shuffle, .repeatMode, .output])
        layout.moveTiles(from: [0], to: 7)
        #expect(layout.tiles.map(\.element) == [.radio, .lyrics, .queue, .shuffle, .repeatMode, .output, .equalizer])
    }

    @Test func outOfRangeMoveChangesNothing() {
        var layout = PlayerScreenLayout.standard
        layout.moveRows(from: [9], to: 0)
        layout.moveTiles(from: [0], to: 42)
        #expect(layout == .standard)
    }

    @Test func rowsTurnOffAndOnButTransportStays() {
        var layout = PlayerScreenLayout.standard
        layout.set(.cover, on: false)
        layout.set(.volume, on: true)
        layout.set(.transport, on: false)
        #expect(layout.visibleRows == [.title, .progress, .transport, .volume, .tiles])
        #expect(PlayerRow.transport.isRequired)
        #expect(!PlayerRow.cover.isRequired)
    }

    @Test func atMostFiveTiles() {
        var layout = PlayerScreenLayout.standard
        layout.set(.shuffle, on: true)
        #expect(layout.visibleTiles == [.lyrics, .queue, .equalizer, .radio, .shuffle])
        #expect(!layout.canEnable(.repeatMode))
        layout.set(.repeatMode, on: true)
        #expect(layout.visibleTiles.count == PlayerScreenLayout.maxTiles)
        #expect(!layout.isOn(.repeatMode))
        // Уже включённую можно выключить, и место освобождается.
        #expect(layout.canEnable(.lyrics))
        layout.set(.lyrics, on: false)
        #expect(layout.canEnable(.repeatMode))
        layout.set(.repeatMode, on: true)
        #expect(layout.visibleTiles == [.queue, .equalizer, .radio, .shuffle, .repeatMode])
    }

    @Test func detailsHide() {
        var layout = PlayerScreenLayout.standard
        layout.set(.quality, on: false)
        layout.set(.moreMenu, on: false)
        #expect(!layout.shows(.quality))
        #expect(!layout.shows(.moreMenu))
        #expect(layout.shows(.like))
        layout.set(.quality, on: true)
        #expect(layout.shows(.quality))
    }

    @Test func roundTripsThroughJSON() throws {
        var layout = PlayerScreenLayout.standard
        layout.moveRows(from: [4], to: 1)
        layout.set(.volume, on: true)
        layout.set(.cover, on: false)
        layout.moveTiles(from: [6], to: 0)
        layout.set(.output, on: true)
        layout.set(.like, on: false)
        let data = try JSONEncoder().encode(layout)
        #expect(try JSONDecoder().decode(PlayerScreenLayout.self, from: data) == layout)
    }

    @Test func unknownAndDuplicateElementsAreDropped() throws {
        let layout = try decode("""
            {"version": 1,
             "rows": [{"element": "tiles", "isOn": true}, {"element": "hologram", "isOn": true},
                      {"element": "tiles", "isOn": false}, {"element": "cover", "isOn": true},
                      {"element": "title", "isOn": true}, {"element": "progress", "isOn": false},
                      {"element": "transport", "isOn": true}, {"element": "volume", "isOn": true}],
             "tiles": [{"element": "radio", "isOn": true}, {"element": "teleport", "isOn": true},
                       {"element": "lyrics", "isOn": true}, {"element": "queue", "isOn": true},
                       {"element": "equalizer", "isOn": true}, {"element": "shuffle", "isOn": false},
                       {"element": "repeat", "isOn": false}, {"element": "output", "isOn": false}],
             "hiddenDetails": ["like", "sparkles"]}
            """)
        #expect(layout.rows.map(\.element) == [.tiles, .cover, .title, .progress, .transport, .volume])
        #expect(layout.visibleRows == [.tiles, .cover, .title, .transport, .volume])
        #expect(layout.visibleTiles == [.radio, .lyrics, .queue, .equalizer])
        #expect(!layout.shows(.like))
        #expect(layout.shows(.quality))
    }

    @Test func missingElementsComeBackAfterTheirStandardNeighbour() throws {
        // Раскладка из прошлой версии: ни «Громкости», ни «Перемешать», ни «Вывода».
        let layout = try decode("""
            {"rows": [{"element": "title", "isOn": true}, {"element": "cover", "isOn": true},
                      {"element": "progress", "isOn": true}, {"element": "transport", "isOn": true},
                      {"element": "tiles", "isOn": true}],
             "tiles": [{"element": "queue", "isOn": true}, {"element": "lyrics", "isOn": true},
                       {"element": "equalizer", "isOn": true}, {"element": "radio", "isOn": true},
                       {"element": "repeat", "isOn": true}]}
            """)
        #expect(layout.rows.map(\.element) == [.title, .cover, .progress, .transport, .volume, .tiles])
        #expect(!layout.isOn(.volume))
        #expect(layout.tiles.map(\.element) == [.queue, .lyrics, .equalizer, .radio, .shuffle, .repeatMode, .output])
        #expect(layout.visibleTiles == [.queue, .lyrics, .equalizer, .radio, .repeatMode])
        for detail in PlayerDetail.allCases { #expect(layout.shows(detail)) }
    }

    @Test func readingRepairsTransportAndTooManyTiles() throws {
        let layout = try decode("""
            {"rows": [{"element": "transport", "isOn": false}],
             "tiles": [{"element": "lyrics", "isOn": true}, {"element": "queue", "isOn": true},
                       {"element": "equalizer", "isOn": true}, {"element": "radio", "isOn": true},
                       {"element": "shuffle", "isOn": true}, {"element": "repeat", "isOn": true},
                       {"element": "output", "isOn": true}]}
            """)
        #expect(layout.isOn(.transport))
        #expect(layout.visibleTiles == [.lyrics, .queue, .equalizer, .radio, .shuffle])
    }

    @MainActor
    @Test func storedInSettingsAndBrokenDataReadsTheStandard() {
        withDefaults { defaults in
            let store = SettingsStore(defaults: defaults)
            #expect(store[.testScreenLayout] == .standard)
            var layout = PlayerScreenLayout.standard
            layout.set(.cover, on: false)
            store[.testScreenLayout] = layout
            #expect(defaults.object(forKey: "plastinka.test.screenLayout") is Data)
            #expect(SettingsStore(defaults: defaults)[.testScreenLayout] == layout)

            defaults.set(Data("не json".utf8), forKey: "plastinka.test.screenLayout")
            #expect(SettingsStore(defaults: defaults)[.testScreenLayout] == .standard)
            defaults.set(42, forKey: "plastinka.test.screenLayout")
            #expect(SettingsStore(defaults: defaults)[.testScreenLayout] == .standard)
            store.reset(.testScreenLayout)
            #expect(store[.testScreenLayout] == .standard)
        }
    }
}
