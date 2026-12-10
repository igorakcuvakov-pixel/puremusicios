import SwiftUI

/// Тост очереди сверху — тот же вид, что у тоста эквалайзера (EQToastView): материал, скругление 16. Тап — скрыть.
struct NoticeToastView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let notice = app.notice
        VStack {
            if let message = notice.message {
                Text(message.text)
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .id(message.id)
                    .onTapGesture { notice.dismiss() }
            }
        }
        .animation(.default, value: notice.message)
    }
}
