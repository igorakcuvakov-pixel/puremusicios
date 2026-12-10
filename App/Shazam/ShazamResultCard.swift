import SwiftUI
import Core
import Library
import Presentation
import Sourcing

/// Карточка узнанной песни: обложка, название, исполнитель, альбом; «Слушать» и «Сохранить» — по её строке YouTube
/// Music, «Открыть артиста» и «Следить» — по исполнителю этой строки (а не нашли строку — по имени).
struct ShazamResultCard: View {
    let result: ShazamModel.Result
    @Environment(AppModel.self) private var app

    var body: some View {
        let song = result.song
        let shazam = app.shazam
        ScrollView {
            VStack(spacing: 20) {
                CoverImage(artwork: song.coverURL.map(Artwork.remote), size: 240, thumbnail: false)
                    .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
                    .accessibilityHidden(true)
                VStack(spacing: 4) {
                    Text(song.title)
                        .font(.title2.weight(.bold))
                    Text(song.artist)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    if let album = song.album, !album.isEmpty {
                        Text(album)
                            .font(.subheadline)
                            .foregroundStyle(.tertiary)
                    }
                    if shazam.showsHistory {
                        Text("Распознано \(song.recognizedAt.formatted(.relative(presentation: .named)))")
                            .font(.footnote)
                            .foregroundStyle(.tertiary)
                            .padding(.top, 2)
                    }
                }
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
                actions(song: song)
                if let error = shazam.historyError {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Узнал")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if shazam.showsHistory {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Распознанное", systemImage: "chevron.backward") { shazam.dismiss() }
                }
            } else {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово", role: .confirm) { shazam.dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private func actions(song: RecognizedSong) -> some View {
        switch result.lookup {
        case .searching:
            HStack(spacing: 10) {
                ProgressView()
                Text("Ищу на YouTube Music…").foregroundStyle(.secondary)
            }
            .frame(minHeight: 50)
            artistButtons(browseID: nil, name: Self.primaryArtist(song.artist))
        case .found(let candidate):
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    Button {
                        close()
                        app.listen(candidate)
                    } label: {
                        Label("Слушать", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .foregroundStyle(.black)
                    .controlSize(.large)
                    RecognizedSaveButton(candidate: candidate)
                }
                SaveCaption(candidate: candidate)
            }
            let credit = candidate.artists.first
            artistButtons(browseID: credit?.browseID, name: credit?.name ?? Self.primaryArtist(song.artist))
        case .notFound:
            Text("На YouTube Music этой песни не нашёл")
                .foregroundStyle(.secondary)
                .frame(minHeight: 50)
            artistButtons(browseID: nil, name: Self.primaryArtist(song.artist))
        case .failed(let reason):
            Text(reason)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(minHeight: 50)
            artistButtons(browseID: nil, name: Self.primaryArtist(song.artist))
        }
    }

    private func artistButtons(browseID: String?, name: String) -> some View {
        HStack(spacing: 12) {
            Button {
                close()
                app.openArtist(browseID.map { .browseID($0, name: name) } ?? .name(name))
            } label: {
                Label("Открыть артиста", systemImage: "person.crop.circle")
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            .controlSize(.large)
            RecognizedFollowButton(browseID: browseID, name: name)
        }
        .disabled(name.isEmpty)
    }

    /// Лист закрывается целиком: дальше — страница или мини-плеер.
    private func close() {
        app.shazam.dismiss()
        app.shazam.showsHistory = false
    }

    /// Первый из «A & B», «A feat. B»: страница и подписка — его.
    static func primaryArtist(_ artist: String) -> String {
        ArtistCredit.split(artist).first ?? artist
    }
}

/// «Сохранить» строки YouTube Music: ход загрузки, «Сохранено», «Повторить» — с той же доски, что у строк поиска.
private struct RecognizedSaveButton: View {
    let candidate: Candidate
    @Environment(AppModel.self) private var app

    var body: some View {
        let board = app.board
        let saved = board.isSaved(candidate)
        let status = board.entry(for: candidate.id).status
        Button {
            board.save(candidate)
        } label: {
            Group {
                if saved {
                    Label("Сохранено", systemImage: "checkmark")
                } else if case .active = status {
                    Label("Сохраняю…", systemImage: "arrow.down")
                } else if case .failed = status {
                    Label("Повторить", systemImage: "arrow.clockwise")
                } else {
                    Label("Сохранить", systemImage: "arrow.down")
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
        .controlSize(.large)
        .disabled(saved || status?.isActive == true)
    }
}

/// «Следить» / «Вы следите» за исполнителем узнанной песни (план 20): канал, если строка YouTube Music его знает,
/// иначе — по имени (канал найдётся при первой проверке). Повторный тап — «Не следить».
private struct RecognizedFollowButton: View {
    let browseID: String?
    let name: String
    @Environment(AppModel.self) private var app
    @State private var busy = false

    var body: some View {
        let following = app.follows.isFollowing(browseID: browseID, name: name)
        Button {
            busy = true
            Task {
                if following, let artist = app.follows.followedArtist(browseID: browseID, name: name) {
                    await app.follows.unfollow(artist)
                } else {
                    await app.follow(browseID: browseID, name: name)
                }
                busy = false
            }
        } label: {
            Label(following ? "Вы следите" : "Следить", systemImage: following ? "checkmark" : "plus")
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
        .controlSize(.large)
        .disabled(busy)
        .accessibilityHint(following ? "Не следить за новыми релизами" : "Новые релизы появятся на Главной")
    }
}
