import SwiftUI
import Library
import Presentation

/// ♥ на «Сейчас играет» справа от названия (решение 2): поставить или снять лайк; несохранённый поток ещё
/// и скачивается тем же путём, что ⤓.
struct LikeButton: View {
    let target: ListTarget
    @Environment(AppModel.self) private var app

    var body: some View {
        let liked = app.lists.isLiked(target)
        Button {
            let lists = app.lists
            Task { await lists.toggleLike(target) }
        } label: {
            Image(systemName: liked ? "heart.fill" : "heart")
                .font(.title2)
                .foregroundStyle(liked ? Color.red : Color.white)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: liked)
        .accessibilityLabel(liked ? "Убрать из «Мне нравится»" : "Мне нравится")
    }
}

/// Пункт меню трека: «Мне нравится» / «Убрать из «Мне нравится»».
struct LikeMenuItem: View {
    let target: ListTarget
    @Environment(AppModel.self) private var app
    @Environment(\.onSearchInteract) private var onSearchInteract

    var body: some View {
        let liked = app.lists.isLiked(target)
        Button {
            if !liked { recordLike(target, via: onSearchInteract) }
            let lists = app.lists
            Task { await lists.toggleLike(target) }
        } label: {
            Label(liked ? "Убрать из «Мне нравится»" : "Мне нравится", systemImage: liked ? "heart.slash" : "heart")
        }
    }
}

/// ♥ свайпом от левого края (решение 2).
struct LikeSwipe: View {
    let target: ListTarget
    @Environment(AppModel.self) private var app
    @Environment(\.onSearchInteract) private var onSearchInteract

    var body: some View {
        let liked = app.lists.isLiked(target)
        Button {
            if !liked { recordLike(target, via: onSearchInteract) }
            let lists = app.lists
            Task { await lists.toggleLike(target) }
        } label: {
            Label(liked ? "Убрать" : "Нравится", systemImage: liked ? "heart.slash.fill" : "heart.fill")
        }
        .tint(.pink)
    }
}

private func recordLike(_ target: ListTarget, via handler: ((SearchInteraction) -> Void)?) {
    guard let handler else { return }
    switch target {
    case .candidate(let candidate): handler(.online(candidate))
    case .track(let id): handler(.library(id))
    }
}

/// «Добавить в плейлист…»: лист с плейлистами. Его показывает место меню (`.trackMenu()`); без места пункта нет.
struct AddToPlaylistMenuItem: View {
    let target: ListTarget
    let title: String
    @Environment(TrackMenuState.self) private var menu: TrackMenuState?

    var body: some View {
        if let menu {
            Button {
                menu.adding = PlaylistPick(target: target, title: title)
            } label: {
                Label("Добавить в плейлист…", systemImage: "text.badge.plus")
            }
        }
    }
}

/// Почему не вышло действие со списками (♥, плейлист): сверху, вид тоста очереди, красным; тап — скрыть.
/// Лист «Добавить в плейлист…» показывает причину у себя.
struct ListsErrorToast: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let lists = app.lists
        VStack {
            if let error = lists.actionError {
                Text(error)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .onTapGesture { lists.actionError = nil }
                    .accessibilityHint("Скрыть")
            }
        }
        .animation(.default, value: lists.actionError)
    }
}
