import SwiftUI
import Library
import Presentation

/// Альбом из «Моё» → «Альбомы»: страница YouTube Music, если она открылась; иначе — скачанные треки альбома
/// и честная строка почему («Нет связи — показаны только скачанные треки»).
struct LibraryAlbumView: View {
    let route: Route
    let album: LibraryAlbum
    let model: AlbumModel

    var body: some View {
        if let notice = MineModel.fallbackNotice(model.state, offline: model.isOffline) {
            LocalAlbumPage(album: album, notice: notice) { route.retry() }
        } else {
            AlbumView(route: route, model: model)
        }
    }
}

/// Скачанные треки альбома без сети: обложка из библиотеки, «Слушать», нумерованный список с «⋯».
private struct LocalAlbumPage: View {
    let album: LibraryAlbum
    let notice: String
    let onRetry: () -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        // Альбом мог измениться (удалили трек) — берём свежий из библиотеки.
        let current = app.albums.first { $0.id == album.id } ?? album
        let tracks = MineModel.tracks(of: current, in: app.tracks)
        let tint = current.coverTintHex.flatMap { Color(hex: $0) } ?? Color(white: 0.22)
        ScrollView {
            VStack(spacing: 0) {
                CoverImage(sha256: current.coverSHA256, size: 240, thumbnail: false)
                    .shadow(color: .black.opacity(0.5), radius: 28, y: 14)
                    .padding(.top, 8)
                Text(current.title)
                    .font(.title2.weight(.bold))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .padding(.top, 24)
                if let artist = current.artistName {
                    Button {
                        app.openArtist(.name(artist))
                    } label: {
                        Text(artist)
                            .font(.title3.weight(.medium))
                            .foregroundStyle(.white.opacity(0.8))
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 4)
                }
                Text(MineModel.summary(current))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
                Button {
                    app.play(tracks, startAt: 0)
                } label: {
                    Label("Слушать", systemImage: "play.fill")
                        .font(.callout.weight(.semibold))
                        .frame(maxWidth: 220)
                }
                .buttonStyle(.glassProminent)
                .tint(.white)
                .foregroundStyle(.black)
                .controlSize(.large)
                .disabled(tracks.isEmpty)
                .padding(.top, 22)
                noticeBox
                    .padding(.top, 18)
                    .padding(.horizontal, 20)
                LazyVStack(spacing: 0) {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        TrackRow(track: track, number: index + 1) {
                            app.play(tracks, startAt: index)
                        }
                    }
                }
                .padding(.top, 14)
            }
            .padding(.horizontal, 0)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity)
            .background(alignment: .top) {
                LinearGradient(stops: [
                    .init(color: tint, location: 0),
                    .init(color: tint.opacity(0.45), location: 0.6),
                    .init(color: Color(uiColor: .systemBackground), location: 1),
                ], startPoint: .top, endPoint: .bottom)
                .frame(height: 900)
                .offset(y: -380)
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        // План 28: «Поделиться» — скачанные треки альбома списком и карточкой.
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareToolbarButton { CollectionShareRequest(.album(current, tracks: tracks)) }
            }
        }
    }

    private var noticeBox: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "wifi.slash").foregroundStyle(.secondary)
            Text(notice)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Повторить", action: onRetry)
                .font(.footnote.weight(.semibold))
                .buttonStyle(.borderless)
        }
        .padding(12)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Страница стека «Поиска» или «Моё».
struct RouteView: View {
    let route: Route

    var body: some View {
        switch route.screen {
        case .album(let model):
            AlbumView(route: route, model: model)
        case .artist(let model):
            ArtistView(route: route, model: model)
        case .libraryAlbum(let album, let model):
            LibraryAlbumView(route: route, album: album, model: model)
        case .mine(let row):
            MineScreen(row: row)
        case .playlist(let id):
            PlaylistScreen(playlistID: id)
        }
    }
}
