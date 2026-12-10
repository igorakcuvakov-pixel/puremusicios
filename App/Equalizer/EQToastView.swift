import Equalizer
import SwiftUI

/// Тост эквалайзера сверху (2,5 с, с кнопками — 6 с), разовый баннер о файле настроек и ошибка записи настроек.
struct EQToastView: View {
    @Environment(EQController.self) private var eq

    var body: some View {
        VStack(spacing: 8) {
            if let banner = eq.banner {
                card(banner, buttons: [("Понятно", { eq.banner = nil })])
            }
            if let error = eq.saveError {
                card(EQErrorText.describe(error, failed: "Настройки эквалайзера не сохранились"),
                     buttons: [("Понятно", { eq.saveError = nil })])
            }
            if let toast = eq.toast {
                card(toast.text, buttons: toast.buttons.map { button in (button.title, { eq.perform(button.action) }) })
                    .id(toast.id)
            }
        }
        .padding(.top, 8)
        .animation(.default, value: eq.toast)
    }

    private func card(_ text: String, buttons: [(String, () -> Void)]) -> some View {
        VStack(spacing: 8) {
            Text(text).font(.subheadline.weight(.semibold)).multilineTextAlignment(.center)
            if !buttons.isEmpty {
                HStack {
                    ForEach(buttons.indices, id: \.self) { i in
                        Button(buttons[i].0, action: buttons[i].1).buttonStyle(.bordered)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 16)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}
