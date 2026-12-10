import SwiftUI
import Core

/// Лайкнутые в Яндексе альбомы или исполнители: нажатие открывает их страницу YouTube Music (поиском по названию).
/// У исполнителей — «Следить за всеми» (план 20): новые релизы всех сразу — на Главной.
struct YandexMarksView: View {
    let kind: YandexMark.Kind
    @Environment(AppModel.self) private var app

    var body: some View {
        let marks = kind == .album ? app.yandex.albums : app.yandex.artists
        List(marks, id: \.yandexID) { mark in
            Button { open(mark) } label: {
                HStack(spacing: 12) {
                    CoverImage(artwork: mark.coverURL.map { .remote($0) }, size: 40)
                    VStack(alignment: .leading) {
                        Text(mark.title)
                        if let artist = mark.artist {
                            Text(artist).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .foregroundStyle(.primary)
        }
        .navigationTitle(kind == .album ? "Альбомы из Яндекса" : "Исполнители из Яндекса")
        .toolbar {
            if kind == .artist, !marks.isEmpty {
                ToolbarItem(placement: .primaryAction) { FollowAllButton(names: marks.map(\.title)) }
            }
        }
    }

    private func open(_ mark: YandexMark) {
        switch kind {
        case .album: app.openAlbum(.lookup(artist: mark.artist, title: mark.title, browseID: nil))
        case .artist, .dislike: app.openArtist(.name(mark.title))
        }
    }
}

/// «Следить за всеми»: подписка на всех лайкнутых в Яндексе исполнителей одним нажатием (канал YouTube Music каждого
/// находится при первой проверке). Все уже отслеживаются — «Вы следите за всеми».
private struct FollowAllButton: View {
    let names: [String]
    @Environment(AppModel.self) private var app
    @State private var busy = false

    var body: some View {
        let all = names.allSatisfy { app.follows.isFollowing(browseID: nil, name: $0) }
        Button {
            busy = true
            Task {
                await app.followAll(names: names)
                busy = false
            }
        } label: {
            if busy {
                ProgressView()
            } else {
                Text(all ? "Вы следите за всеми" : "Следить за всеми")
            }
        }
        .disabled(all || busy)
        .accessibilityHint("Новые релизы этих исполнителей появятся на Главной")
    }
}
