import SwiftUI
import Library
import Sourcing

/// «Радио по треку» (план 14) — в каждом меню трека: строка или трек библиотеки. Трек играет первым, следом — его
/// волна YouTube Music; кончится очередь — следующая порция той же волны.
struct RadioMenuItem: View {
    enum Seed {
        case track(LibraryTrack)
        case candidate(Candidate)
    }

    let seed: Seed
    @Environment(AppModel.self) private var app

    var body: some View {
        Button {
            switch seed {
            case .track(let track): app.startRadio(track: track)
            case .candidate(let candidate): app.startRadio(candidate: candidate)
            }
        } label: {
            Label("Радио по треку", systemImage: "dot.radiowaves.left.and.right")
        }
    }
}

/// Метка «радио» у элемента, который поставило радио (на «Сейчас играет» — перед подписью качества или потока).
struct RadioBadge: View {
    var body: some View {
        Text("радио")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(.quaternary, in: Capsule())      // от цвета текста: читается и на сцене, и в светлом листе
            .accessibilityLabel("Поставлено радио")
    }
}
