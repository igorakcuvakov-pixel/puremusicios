import AVFoundation
import Settings
import SwiftUI

@main
struct PlastinkaApp: App {
    /// Библиотека открывается вне главного потока (`AppBoot.start`); до того — пустой экран со спиннером.
    @State private var boot: AppBoot = .starting
    /// План 05b: события фоновой сессии загрузок будят приложение через делегат.
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {
        do {
            // Фон и экран блокировки (UIBackgroundModes: audio). Сессию активирует PlayerEngine при старте игры.
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            // Буфер ~23 мс (1024–1104 кадра @ 48 кГц) вместо дефолтных 5–11 мс: в 2–4× меньше пробуждений CPU.
            try? session.setPreferredIOBufferDuration(0.023)
        } catch {
            print("AVAudioSession: \(error)")
        }
        // План 07: перепаковка в фоне (BGProcessingTask) — регистрация до конца запуска.
        RepackBackground.register()
        // План 05b: загрузки очереди в фоне (BGProcessingTask) — так же до конца запуска.
        DownloadsBackground.register()
        // План 20: фоновая проверка новых релизов (BGAppRefreshTask) и тап по уведомлению, запустивший приложение.
        ReleasesBackground.register()
        ReleaseNotifier.shared.install()
    }

    var body: some Scene {
        WindowGroup {
            Group {
                switch boot {
                case .starting:
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                case .ready(let model):
                    RootView().environment(model).environment(model.settings)
                case .failed(let message):
                    ContentUnavailableView("Н.Музыка не запустилась", systemImage: "exclamationmark.triangle",
                                           description: Text(message))
                }
            }
            .task {
                guard case .starting = boot else { return }
                boot = await AppBoot.startOnce()
                #if DEBUG
                if case .ready(let model) = boot { await DemoLibrary.stage(model) }
                #endif
            }
        }
    }
}
