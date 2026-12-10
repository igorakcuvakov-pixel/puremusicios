import SwiftUI
import Presentation

/// «Распознать» в панели «Поиска»: микрофон → «Слушаю…».
struct ShazamToolbarButton: ToolbarContent {
    @Environment(AppModel.self) private var app

    var body: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button("Распознать", systemImage: "waveform.badge.magnifyingglass") { app.shazam.start() }
                .disabled(app.shazam.phase == .listening)
        }
    }
}

/// Пустой «Поиск»: «Распознать песню» и «Распознанное».
struct ShazamSearchRows: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let shazam = app.shazam
        Section {
            Button {
                shazam.start()
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Распознать песню")
                        Text("Узнать, что играет рядом").font(.caption).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "waveform.badge.magnifyingglass")
                }
            }
            Button {
                shazam.showsHistory = true
            } label: {
                HStack {
                    Label("Распознанное", systemImage: "clock.arrow.circlepath")
                    Spacer()
                    if !shazam.history.isEmpty {
                        Text("\(shazam.history.count)").foregroundStyle(.secondary).monospacedDigit()
                    }
                    Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}
