import Foundation
import Testing
import Core
import Library
@testable import Presentation

/// План 26: раздел «Подкасты» — отделение от музыки, порядок по ключам, «Продолжить», кольцо и подпись остатка.
struct PodcastShelfTests {
    static let t0 = Date(timeIntervalSince1970: 1_796_500_000)

    static func track(_ id: String, _ title: String, channel: String?, minutes: Double,
                      kind: TrackKind = .podcast) -> LibraryTrack {
        LibraryTrack(id: id, title: title, artistName: channel, albumTitle: nil, durationMs: Int(minutes * 60_000),
                     gainDB: 0, createdAt: "2026-12-06T10:00:00Z", provider: .youtube, providerID: id,
                     fileRelativePath: "Music/\(id).ogg", codec: .opus, kbps: 64, sizeBytes: 1, coverSHA256: nil,
                     coverTintHex: nil, kind: kind)
    }

    /// Как из библиотеки: новые сверху.
    static let library = [
        track("song", "Песня", channel: "Кино", minutes: 4, kind: .music),
        track("talk", "Интервью о звуке", channel: "Звукорежиссёры", minutes: 72.5),
        track("lecture", "Акустика зала", channel: nil, minutes: 45),
        track("chat", "беседа", channel: "Архив", minutes: 30),
    ]

    @Test func splitKeepsOrder() {
        let split = PodcastShelf.split(Self.library)
        #expect(split.music.map(\.id) == ["song"])
        #expect(split.podcasts.map(\.id) == ["talk", "lecture", "chat"])
    }

    @Test func sortKeys() {
        let podcasts = PodcastShelf.split(Self.library).podcasts
        func order(_ key: PodcastSortKey) -> [String] { PodcastShelf.items(podcasts, states: [:], sort: key).map(\.id) }
        #expect(order(.dateAdded) == ["talk", "lecture", "chat"])
        #expect(order(.title) == ["lecture", "chat", "talk"])          // А, б, И — без регистра
        #expect(order(.duration) == ["chat", "lecture", "talk"])       // короткие сверху
        #expect(order(.channel) == ["chat", "talk", "lecture"])        // Архив, Звукорежиссёры, без канала — в конце
    }

    @Test func continueRemainingAndPlayed() {
        let podcasts = PodcastShelf.split(Self.library).podcasts
        let states = [
            "talk": PodcastState(trackID: "talk", resumeSeconds: 1_500, resumeAt: Self.t0, played: false),
            "lecture": PodcastState(trackID: "lecture", resumeSeconds: 600, resumeAt: Self.t0.addingTimeInterval(-60),
                                    played: false),
            "chat": PodcastState(trackID: "chat", resumeSeconds: nil, resumeAt: Self.t0.addingTimeInterval(60),
                                 played: true),
        ]
        let items = PodcastShelf.items(podcasts, states: states, sort: .dateAdded)
        // «Продолжить» — начатый, слушали последним (прослушанный «chat» новее, но он не начат).
        #expect(PodcastShelf.continueItem(items)?.id == "talk")
        let talk = items[0]
        #expect(talk.remainingSeconds == 4_350 - 1_500)
        #expect(abs(talk.progress - 1_500.0 / 4_350) < 1e-9)
        #expect(PodcastShelf.caption(talk) == "Осталось 47 мин")
        let chat = items[2]
        #expect(chat.isPlayed && chat.progress == 1 && chat.remainingSeconds == 0 && !chat.isInProgress)
        #expect(PodcastShelf.caption(chat) == "Прослушано")
        let fresh = PodcastShelf.items(podcasts, states: [:], sort: .dateAdded)
        #expect(PodcastShelf.caption(fresh[0]) == "1 ч 12 мин")
        #expect(PodcastShelf.continueItem(fresh) == nil)
    }
}
