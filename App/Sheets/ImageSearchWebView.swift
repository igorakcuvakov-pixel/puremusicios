import SwiftUI
import UIKit
import WebKit
import Recognizer

/// Google и Яндекс Картинки во встроенном браузере (план 04, макет covers.html, карточка 3). Без cookie и истории
/// (`nonPersistent`). Нажатие на большую картинку отдаёт её: https — скачиваем сами (без cookie, User-Agent
/// «Plastinka»), `data:` — декодируем, не вышло (403, защита от хотлинка) — снимок области картинки.
/// Нажатие на маленькую (сетка выдачи) остаётся странице: она открывает просмотр с большой.
struct ImageSearchWebView: UIViewRepresentable {
    enum Engine: String, Identifiable, Hashable {
        case google, yandex

        var id: String { rawValue }

        var title: String {
            switch self {
            case .google: "Google Картинки"
            case .yandex: "Яндекс Картинки"
            }
        }

        func url(for query: String) -> URL {
            var components: URLComponents
            switch self {
            case .google:
                components = URLComponents(string: "https://www.google.com/search")!
                components.queryItems = [URLQueryItem(name: "tbm", value: "isch"), URLQueryItem(name: "q", value: query)]
            case .yandex:
                components = URLComponents(string: "https://yandex.ru/images/search")!
                components.queryItems = [URLQueryItem(name: "text", value: query)]
            }
            return components.url!
        }
    }

    let engine: Engine
    let query: String
    let onPick: (UIImage) -> Void
    let onFailure: (String) -> Void

    /// Ловит нажатие в фазе захвата. Картинка уже́ 60 % ширины окна — это превью в сетке, его открывает страница.
    static let script = """
    document.addEventListener('click', function (e) {
      var img = e.target.closest ? e.target.closest('img') : null;
      if (!img && e.target.querySelector) { img = e.target.querySelector('img'); }
      if (!img) { return; }
      var src = img.currentSrc || img.src;
      if (!src) { return; }
      var r = img.getBoundingClientRect();
      if (r.width < window.innerWidth * 0.6) { return; }
      e.preventDefault(); e.stopPropagation();
      window.webkit.messageHandlers.pick.postMessage({src: src, x: r.x, y: r.y, w: r.width, h: r.height});
    }, true);
    """

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addUserScript(WKUserScript(source: Self.script, injectionTime: .atDocumentEnd,
                                                                forMainFrameOnly: true))
        config.userContentController.add(context.coordinator, name: "pick")
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        context.coordinator.webView = view
        view.load(URLRequest(url: engine.url(for: query)))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.onPick = onPick
        context.coordinator.onFailure = onFailure
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "pick")
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onFailure: onFailure)
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        weak var webView: WKWebView?
        var onPick: (UIImage) -> Void
        var onFailure: (String) -> Void
        private var busy = false

        init(onPick: @escaping (UIImage) -> Void, onFailure: @escaping (String) -> Void) {
            self.onPick = onPick
            self.onFailure = onFailure
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard !busy, let body = message.body as? [String: Any], let src = body["src"] as? String else { return }
            let rect = CGRect(x: body["x"] as? Double ?? 0, y: body["y"] as? Double ?? 0,
                              width: body["w"] as? Double ?? 0, height: body["h"] as? Double ?? 0)
            busy = true
            Task {
                defer { busy = false }
                if let image = await Self.image(from: src) {
                    onPick(image)
                } else if let image = await snapshot(rect) {
                    onPick(image)
                } else {
                    onFailure("Картинку не удалось взять — попробуй другую")
                }
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            onFailure("Страница не открылась: \(MetadataLookup.describe(error))")
        }

        /// https — скачать без cookie; `data:` — декодировать. Не картинка или не вышло — nil.
        static func image(from src: String) async -> UIImage? {
            if src.hasPrefix("data:") {
                guard let comma = src.firstIndex(of: ","), src[..<comma].contains(";base64"),
                      let data = Data(base64Encoded: String(src[src.index(after: comma)...])) else { return nil }
                return UIImage(data: data)
            }
            guard src.hasPrefix("https://"), let url = URL(string: src),
                  let data = try? await MetadataLookup().image(url) else { return nil }
            return UIImage(data: data)
        }

        /// Снимок области картинки (координаты страницы → вида: плюс отступ под панелью навигации).
        private func snapshot(_ rect: CGRect) async -> UIImage? {
            guard let webView, rect.width > 1, rect.height > 1 else { return nil }
            let inset = webView.scrollView.adjustedContentInset
            let config = WKSnapshotConfiguration()
            config.rect = rect.offsetBy(dx: inset.left, dy: inset.top)
            return try? await webView.takeSnapshot(configuration: config)
        }
    }
}

/// Экран поиска картинок: браузер и подсказка снизу.
struct ImageSearchScreen: View {
    let engine: ImageSearchWebView.Engine
    let query: String
    let onPick: (UIImage) -> Void
    @State private var failure: String?

    var body: some View {
        ImageSearchWebView(engine: engine, query: query,
                           onPick: { image in
                               failure = nil
                               onPick(image.uprightForCrop())
                           },
                           onFailure: { failure = $0 })
            .ignoresSafeArea(edges: .bottom)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 4) {
                    Text("Открой картинку и нажми на неё — она станет обложкой. Потом обрежешь до квадрата.")
                    if let failure {
                        Text(failure).foregroundStyle(.red)
                    }
                }
                .font(.footnote)
                .multilineTextAlignment(.center)
                .padding(12)
                .frame(maxWidth: .infinity)
                .background(.regularMaterial)
            }
            .navigationTitle(engine.title)
            .navigationBarTitleDisplayMode(.inline)
    }
}
