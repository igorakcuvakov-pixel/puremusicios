import SwiftUI

/// «Следить» / «Вы следите» на странице исполнителя (план 20): новые релизы — на Главной. Повторный тап — «Не следить».
struct FollowButton: View {
    let browseID: String
    let name: String
    @Environment(AppModel.self) private var app
    /// Подписка пишется: кнопка ждёт, второй тап не проходит.
    @State private var busy = false

    var body: some View {
        let following = app.follows.isFollowing(browseID: browseID, name: name)
        Button {
            toggle(following)
        } label: {
            Label(following ? "Вы следите" : "Следить", systemImage: following ? "checkmark" : "plus")
                .font(.callout.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
        .controlSize(.large)
        .disabled(busy)
        .accessibilityHint(following ? "Не следить за новыми релизами" : "Новые релизы появятся на Главной")
        .sensoryFeedback(.selection, trigger: following)
    }

    private func toggle(_ following: Bool) {
        busy = true
        Task {
            if following, let artist = app.follows.followedArtist(browseID: browseID, name: name) {
                await app.follows.unfollow(artist)
            } else {
                await app.follow(browseID: browseID, name: name)
            }
            busy = false
        }
    }
}
