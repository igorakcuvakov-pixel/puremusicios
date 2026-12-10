import AnalysisStore
import UIKit

/// Фоновый догон анализа старых треков (спека миксапов §3.3): идёт, пока приложение активно, с низким приоритетом;
/// уход в фон, режим энергосбережения, сильный нагрев или низкий заряд его останавливают, возврат — продолжает с того же
/// места (что записано, второй раз не считается). Новые треки анализируются при упаковке.
@MainActor
final class AnalysisBackfillRunner {
    let service: AnalysisService
    private var task: Task<Void, Never>?
    private var activePause: Duration?
    private var observers: [NSObjectProtocol] = []
    /// После запуска и возврата — не сразу: первые секунды отдаём интерфейсу и плееру.
    private let startDelay: Duration = .seconds(8)

    init(service: AnalysisService) {
        self.service = service
        UIDevice.current.isBatteryMonitoringEnabled = true
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil,
                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })
        observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil,
                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        })
        for name: Notification.Name in [
            .NSProcessInfoPowerStateDidChange,
            ProcessInfo.thermalStateDidChangeNotification,
            UIDevice.batteryStateDidChangeNotification,
        ] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
    }

    func start() {
        refresh()
    }

    func stop() {
        task?.cancel()
        task = nil
        activePause = nil
    }

    private func refresh() {
        guard UIApplication.shared.applicationState == .active, let pause = desiredPause() else {
            stop()
            return
        }
        if task != nil, activePause == pause { return }
        stop()
        activePause = pause
        let service = service
        let delay = startDelay
        task = Task(priority: .background) { [weak self] in
            try? await Task.sleep(for: delay)
            if !Task.isCancelled { await service.backfill(pause: pause) }
            self?.task = nil
            self?.activePause = nil
        }
    }

    private func desiredPause() -> Duration? {
        let info = ProcessInfo.processInfo
        guard !info.isLowPowerModeEnabled else { return nil }
        switch info.thermalState {
        case .serious, .critical:
            return nil
        case .fair:
            return .seconds(3)
        case .nominal:
            break
        @unknown default:
            return nil
        }
        let device = UIDevice.current
        if device.batteryState == .charging || device.batteryState == .full {
            return .milliseconds(250)
        }
        if device.batteryLevel >= 0, device.batteryLevel < 0.25 {
            return nil
        }
        return .seconds(2)
    }
}
