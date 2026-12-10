import BackgroundTasks
import Foundation
import Library
import Presentation

/// План 20: фоновая проверка новых релизов — `BGAppRefreshTask` «plastinka.releases» (Info.plist
/// `BGTaskSchedulerPermittedIdentifiers`, `UIBackgroundModes` += fetch). Та же проверка, что при запуске: не больше
/// 3 исполнителей сразу, проверенные меньше 6 часов назад пропускаются; конец отпущенного iOS времени — отмена
/// (записанное по исполнителям остаётся). Потом — уведомление о новых и следующая заявка. Когда запускать, решает iOS.
enum ReleasesBackground {
    static let identifier = "plastinka.releases"

    /// Из `PlastinkaApp.init` — до конца запуска приложения.
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            let job = UncheckedTask(task: task)
            Task { @MainActor in await run(job) }
        }
    }

    @MainActor static func run(_ job: UncheckedTask) async {
        guard case .ready(let model) = await AppBoot.startOnce() else {
            job.task.setTaskCompleted(success: false)
            return
        }
        let follows = model.follows
        job.task.expirationHandler = { Task { @MainActor in follows.cancelCheck() } }
        let report = await model.checkReleases(force: false)
        job.task.setTaskCompleted(success: report.failed == 0)
    }

    /// Следующая заявка: когда первый исполнитель станет «пора проверять»; никого не отслеживаем — заявку снять.
    @MainActor static func schedule(_ followed: [FollowedArtist]) {
        guard let date = RefreshSchedule.next(after: .now, followed: followed) else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = date
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // Симулятор и выключенное «Обновление контента» фон не дают — проверка идёт при запуске.
            print("BGTaskScheduler: \(error)")
        }
    }
}
