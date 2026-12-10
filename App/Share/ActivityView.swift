import SwiftUI
import UIKit
import LinkPresentation

/// Что отдать системному листу (план 28) и какие временные файлы убрать, когда он закроется.
struct ActivityRequest: Identifiable {
    let id = UUID()
    let items: [ShareActivityItem]
    /// Файлы из `ShareFiles`: удаляются, как только лист закрыт (поделились или передумали).
    var files: [URL] = []
}

/// Один элемент листа: ссылка, текст или файл. Шапка листа (название и картинка) — у первого элемента с `title`.
final class ShareActivityItem: NSObject, UIActivityItemSource {
    let value: Any
    let title: String?
    let icon: UIImage?

    init(url: URL, title: String? = nil, icon: UIImage? = nil) {
        value = url
        self.title = title
        self.icon = icon
    }

    init(text: String) {
        value = text
        title = nil
        icon = nil
    }

    func activityViewControllerPlaceholderItem(_ controller: UIActivityViewController) -> Any { value }

    func activityViewController(_ controller: UIActivityViewController,
                                itemForActivityType activityType: UIActivity.ActivityType?) -> Any? { value }

    /// Тема письма в «Почте».
    func activityViewController(_ controller: UIActivityViewController,
                                subjectForActivityType activityType: UIActivity.ActivityType?) -> String { title ?? "" }

    func activityViewControllerLinkMetadata(_ controller: UIActivityViewController) -> LPLinkMetadata? {
        guard let title else { return nil }
        let metadata = LPLinkMetadata()
        metadata.title = title
        if let url = value as? URL {
            metadata.originalURL = url
            if !url.isFileURL { metadata.url = url }
        }
        if let icon {
            metadata.iconProvider = NSItemProvider(object: icon)
            metadata.imageProvider = NSItemProvider(object: icon)
        }
        return metadata
    }
}

/// Системный лист «Поделиться» (`UIActivityViewController`): куда отправить — решает пользователь.
struct ActivityView: UIViewControllerRepresentable {
    let request: ActivityRequest

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: request.items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

extension View {
    /// Системный лист поверх: закрылся — временные файлы запроса удалены.
    func activitySheet(_ request: Binding<ActivityRequest?>, discard: @escaping ([URL]) -> Void) -> some View {
        modifier(ActivitySheetHost(request: request, discard: discard))
    }
}

private struct ActivitySheetHost: ViewModifier {
    @Binding var request: ActivityRequest?
    let discard: ([URL]) -> Void
    /// Файлы показанного листа: `onDismiss` зовётся, когда `request` уже nil.
    @State private var shown: [URL] = []

    func body(content: Content) -> some View {
        content
            .onChange(of: request?.id) {
                if let request { shown = request.files }
            }
            .sheet(item: $request, onDismiss: {
                discard(shown)
                shown = []
            }) { request in
                ActivityView(request: request)
                    .presentationDetents([.medium, .large])
                    .ignoresSafeArea()
            }
    }
}
