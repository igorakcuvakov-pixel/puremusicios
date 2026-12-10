import SwiftUI
import Library

/// План 26: свой блок меню трека — «Перевести в подкасты» / «Вернуть в музыку» (ручной выбор липкий: авто-правило его
/// больше не трогает) и у подкаста — «Отметить прослушанным» / «непрослушанным».
struct PodcastMenuItems: View {
    let track: LibraryTrack
    @Environment(AppModel.self) private var app

    var body: some View {
        if track.isPodcast {
            let played = app.podcastStates[track.id]?.played == true
            Button {
                app.setPodcastPlayed(track, !played)
            } label: {
                Label(played ? "Отметить непрослушанным" : "Отметить прослушанным",
                      systemImage: played ? "circle" : "checkmark.circle")
            }
            Button {
                app.setKind(track, .music)
            } label: {
                Label("Вернуть в музыку", systemImage: "music.note")
            }
        } else {
            Button {
                app.setKind(track, .podcast)
            } label: {
                Label("Перевести в подкасты", systemImage: "mic")
            }
        }
    }
}
