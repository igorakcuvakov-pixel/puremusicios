import SwiftUI
import Presentation

/// «Обложки» (план 04): заменить кадры из видео YouTube обложками альбомов — только при уверенном совпадении.
/// Ход «Заменено N из M», «Остановить», итог «Заменено 12, не нашлось 3».
struct CoversSection: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let recognition = app.recognition
        Section {
            if recognition.isUpgrading {
                let progress = recognition.upgradeProgress ?? UpgradeProgress(done: 0, total: 0, replaced: 0)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Заменено \(progress.replaced) из \(progress.total)")
                    ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                }
                Button("Остановить", role: .destructive) {
                    recognition.cancelUpgrade()
                }
            } else {
                Button("Подобрать обложки") {
                    Task { await recognition.upgradeVideoFrameCovers() }
                }
                if let error = recognition.upgradeError {
                    Text(error).font(.footnote).foregroundStyle(.red)
                } else if let report = recognition.upgradeReport {
                    Text(report.summary).font(.footnote).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Обложки")
        } footer: {
            Text("Кадры из видео YouTube заменятся обложками альбомов — только там, где совпадение уверенное")
        }
    }
}
