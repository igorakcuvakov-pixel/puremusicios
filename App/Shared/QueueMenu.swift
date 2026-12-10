import SwiftUI
import Library
import Player
import Presentation
import Sourcing

/// «Играть следующим» и «В конец очереди» — в каждом меню трека (план 16, решение 12).
struct QueueMenuItems: View {
    enum Subject {
        case track(LibraryTrack)
        /// saved — трек библиотеки, найденный страницей альбома.
        case candidate(Candidate, saved: LibraryTrack?)
    }

    let subject: Subject
    @Environment(AppModel.self) private var app

    var body: some View {
        ForEach(QueuePlacement.allCases, id: \.self) { placement in
            Button {
                switch subject {
                case .track(let track): app.queue(track, placement)
                case .candidate(let candidate, let saved): app.queue(candidate, placement, saved: saved)
                }
            } label: {
                Label(placement.title, systemImage: placement.systemImage)
            }
        }
    }
}

extension StreamRequest {
    /// Строка поиска (альбома, исполнителя) → поток очереди.
    init(_ candidate: Candidate) {
        self.init(id: candidate.id, title: candidate.title, artist: candidate.artist, album: candidate.album,
                  durationSeconds: candidate.durationSeconds.map(Double.init), artworkURL: candidate.thumbnailURL)
    }
}
