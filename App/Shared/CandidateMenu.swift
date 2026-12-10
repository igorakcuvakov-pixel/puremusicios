import SwiftUI
import Library
import Presentation
import Sourcing

/// Меню строки (поиск, «Видео», альбом, исполнитель; в задаче 9 — ожидающие строки списков). Открывается долгим
/// нажатием (решение 13): откуда сохранится и откуда играет, очередь, ♥ и плейлист, исполнители.
struct CandidateMenuItems: View {
    let candidate: Candidate
    /// Строка уже в библиотеке (страница альбома: LibraryMatch) — в очередь ставится файл, ♥ и плейлист берут её трек.
    var saved: LibraryTrack?
    @Environment(AppModel.self) private var app

    var body: some View {
        // Откуда сохранится и откуда играет — решение пользователя 2026-12-06 (план 06).
        ForEach(app.sourceLines(for: candidate), id: \.self) { Text($0) }
        Divider()
        QueueMenuItems(subject: .candidate(candidate, saved: saved))
        // Строка, найденная в библиотеке, — радио от её трека (играет файлом).
        RadioMenuItem(seed: saved.map { .track($0) } ?? .candidate(candidate))
        Divider()
        // Строка, найденная в библиотеке, — её трек; иначе строка (♥ и плейлист её скачают).
        let target: ListTarget = saved.map { .track($0.id) } ?? .candidate(candidate)
        LikeMenuItem(target: target)
        AddToPlaylistMenuItem(target: target, title: candidate.title)
        Divider()
        ArtistMenuItems(artist: candidate.artist, credits: candidate.artists)
    }
}
