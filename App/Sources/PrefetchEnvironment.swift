import Foundation
import Network
import Observation
import Player
import UIKit

/// Сеть, энергосбережение и «приложение на экране» глазами предзагрузки — наблюдаемые (`AppModel.connectPrefetch`
/// собирает из них `PrefetchConditions`).
/// - Сеть — `NWPathMonitor`: нет пути — офлайн; дорогая (сотовая, точка доступа) или «Экономия данных» — только ссылки;
///   иначе — и файлы.
/// - Энергосбережение — `ProcessInfo.isLowPowerModeEnabled` и его уведомление.
/// - На экране — между `didBecomeActive` и `willResignActive`: с экрана блокировки музыка играет, а предзагрузка стоит.
@MainActor @Observable
final class PrefetchEnvironment {
    private(set) var network: PrefetchConditions.Network = .offline
    private(set) var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    private(set) var active = UIApplication.shared.applicationState == .active
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let network = Self.network(of: path)
            Task { @MainActor in
                if self?.network != network { self?.network = network }
            }
        }
        monitor.start(queue: DispatchQueue(label: "plastinka.prefetch.network", qos: .utility))
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil,
                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled }
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil,
                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.active = true }
        })
        observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil,
                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.active = false }
        })
    }

    /// Страницам для полос (исполнители, релизы) можно в сеть: на экране, есть сеть, без энергосбережения.
    var allowsNetwork: Bool { active && !lowPower && network != .offline }

    nonisolated static func network(of path: NWPath) -> PrefetchConditions.Network {
        guard path.status == .satisfied else { return .offline }
        return path.isExpensive || path.isConstrained ? .metered : .unmetered
    }
}
