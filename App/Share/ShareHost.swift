import SwiftUI
import Library
import Packer
import Presentation
import Sourcing

/// Трек для листа «Поделиться» (план 28): что показать, обложка карточки и — у сохранённого — трек библиотеки,
/// из файла которого собирается M4A.
struct TrackShareRequest: Identifiable {
    let id = UUID()
    let track: ShareTrack
    let artwork: Artwork?
    let library: LibraryTrack?

    init(_ track: LibraryTrack) {
        self.track = .library(track)
        artwork = track.coverSHA256.map { .library(sha256: $0) }
        library = track
    }

    init(stream candidate: Candidate, artwork: Artwork?) {
        track = .stream(candidate)
        self.artwork = artwork ?? candidate.thumbnailURL.map { .remote($0) }
        library = nil
    }
}

/// Альбом, плейлист или исполнитель для листа «Поделиться»; `custom` — своя обложка плейлиста вместо коллажа.
struct CollectionShareRequest: Identifiable {
    let id = UUID()
    let collection: ShareCollection
    var custom: Artwork?

    init(_ collection: ShareCollection, custom: Artwork? = nil) {
        self.collection = collection
        self.custom = custom
    }
}

/// Что открыто в «Поделиться». Своё у каждого места меню трека (`trackMenu()`): лист «Сейчас играет» не должен
/// показывать то, что выбрано под ним.
@MainActor @Observable
final class ShareState {
    var track: TrackShareRequest?
    var collection: CollectionShareRequest?
}

extension View {
    /// Место листа «Поделиться»: подключается там же, где живёт меню трека.
    func shareHost() -> some View {
        modifier(ShareHost())
    }
}

private struct ShareHost: ViewModifier {
    @State private var share = ShareState()
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        @Bindable var share = share
        let files = ShareFiles(caches: app.paths.caches)
        content
            .environment(share)
            // Лист закрыт — временные файлы (карточка, M4A) больше не нужны никому.
            .sheet(item: $share.track, onDismiss: { files.sweep() }) { request in
                TrackSharePanel(request: request)
            }
            .sheet(item: $share.collection, onDismiss: { files.sweep() }) { request in
                CollectionSharePanel(request: request)
            }
    }
}

/// «Поделиться» в меню трека (ссылка, карточка, файл) или плейлиста (список, карточка). Нет места листа — нет и
/// пункта (без мёртвых кнопок).
struct ShareMenuItem: View {
    private let open: (ShareState) -> Void
    @Environment(ShareState.self) private var share: ShareState?

    init(track: LibraryTrack) {
        open = { $0.track = TrackShareRequest(track) }
    }

    init(stream candidate: Candidate, artwork: Artwork?) {
        open = { $0.track = TrackShareRequest(stream: candidate, artwork: artwork) }
    }

    init(collection: @escaping () -> CollectionShareRequest) {
        open = { $0.collection = collection() }
    }

    var body: some View {
        if let share {
            Button {
                open(share)
            } label: {
                Label("Поделиться", systemImage: "square.and.arrow.up")
            }
        }
    }
}

/// «Поделиться» в навигации страницы альбома или исполнителя.
struct ShareToolbarButton: View {
    let request: () -> CollectionShareRequest
    @Environment(ShareState.self) private var share: ShareState?

    var body: some View {
        if let share {
            Button {
                share.collection = request()
            } label: {
                Image(systemName: "square.and.arrow.up")
            }
            .accessibilityLabel("Поделиться")
        }
    }
}
