import Settings
import SwiftUI
import UIKit

/// «Новые релизы» (план 20): «Уведомления о новых релизах». iOS запретила — честная строка и кнопка в системные
/// настройки приложения; ещё не спрашивала — включение спрашивает разрешение.
struct ReleasesSection: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(\.scenePhase) private var scenePhase
    private let notifier = ReleaseNotifier.shared

    var body: some View {
        @Bindable var settings = settings
        Section {
            if notifier.authorization == .denied {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Уведомления о новых релизах")
                    Text("Уведомления для Н.Музыки выключены в настройках iOS")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Button("Открыть настройки iOS") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
            } else {
                Toggle("Уведомления о новых релизах", isOn: $settings[.releaseNotifications])
                    .onChange(of: settings[.releaseNotifications]) { _, on in
                        if on { Task { await notifier.askIfNeeded() } }
                    }
            }
        } header: {
            Text("Новые релизы")
        } footer: {
            Text("Новые альбомы и синглы исполнителей, за которыми вы следите. Проверка — при запуске, по «потянуть вниз» на Главной и в фоне; когда запускать фоновую проверку, решает iOS.")
        }
        .task(id: scenePhase) { await notifier.refreshAuthorization() }
    }
}
