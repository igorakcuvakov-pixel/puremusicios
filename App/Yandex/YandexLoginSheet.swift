import SwiftUI
import WebKit
import Sourcing

/// Вход в Яндекс внутри приложения (implicit flow, как у сторонних клиентов): страница oauth.yandex.ru в WKWebView
/// без сохранённых cookie. Редирект на music.yandex.* с токеном перехватывается и не открывается. Пароль вводится на
/// странице Яндекса — приложение его не видит. Адреса страниц не логируются.
struct YandexLoginSheet: View {
    let onToken: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    var body: some View {
        NavigationStack {
            YandexLoginWebView(onToken: { token in
                onToken(token)
                dismiss()
            }, onDenied: {
                error = "Вход отменён на странице Яндекса"
            }, onFailure: { error = $0 })
            .overlay(alignment: .bottom) {
                if let error {
                    Text(error)
                        .foregroundStyle(.red)
                        .padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                        .padding()
                }
            }
            .navigationTitle("Вход в Яндекс")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
            }
        }
    }
}

struct YandexLoginWebView: UIViewRepresentable {
    let onToken: (String) -> Void
    let onDenied: () -> Void
    let onFailure: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()     // «Выйти» — и следующий вход снова спросит пароль
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.load(URLRequest(url: YandexOAuth.authorizeURL))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let parent: YandexLoginWebView
        private var done = false

        init(_ parent: YandexLoginWebView) { self.parent = parent }

        /// Редиректы сервера и переходы страницы — сюда же: токен или отказ → навигация отменяется.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url else { return .allow }
            if let token = YandexOAuth.token(fromRedirect: url) {
                if !done {
                    done = true
                    parent.onToken(token)
                }
                return .cancel
            }
            if YandexOAuth.isDenied(url) {
                parent.onDenied()
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            // 102 — WebKit «прервано политикой»: это наша же отмена редиректа.
            guard !done, (error as NSError).code != 102, (error as? URLError)?.code != .cancelled else { return }
            parent.onFailure("Страница входа не открылась — проверь сеть или VPN")
        }
    }
}
