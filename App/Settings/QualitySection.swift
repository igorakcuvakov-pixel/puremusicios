import Core
import Presentation
import Repacker
import Settings
import SwiftUI

extension SettingsKey where Value == String {
    /// Ступень качества новых загрузок и цель перепаковки. Имя совпадает с `QualityStep.defaultsKey`
    /// («plastinka.quality.step»): очереди загрузок читают его с любого потока.
    static var qualityStep: Self { .init("quality.step", default: QualityStep.default.rawValue) }
}

extension SettingsKey where Value == Int {
    /// Бюджет места под музыку, ГБ; 0 — не задан («Освободить место» не предлагается).
    static var spaceBudgetGB: Self { .init("storage.budgetGB", default: 0) }
}

/// «Качество и память» (план 07): ступень новых загрузок, прогноз и «Перепаковать» уже сохранённого вниз, «мягкая
/// эвакуация» под бюджет места. Перекодирование только вниз: из 96 в 128 лучше не станет (решение 1).
struct QualitySection: View {
    @Environment(AppModel.self) private var app
    @Environment(SettingsStore.self) private var settings
    @State private var confirmsRepack = false
    @State private var confirmsEvacuation = false
    @State private var confirmsPodcasts = false
    @State private var showsFailures = false

    static let budgets = [0, 2, 5, 10, 20, 40, 80, 128]

    var body: some View {
        @Bindable var settings = settings
        let board = app.storage.repack
        Section {
            Picker("Ступень", selection: stepBinding) {
                ForEach(QualityStep.allCases, id: \.self) { step in
                    Text("\(step.titleRU) · \(step.nominalKbps)").tag(step)
                }
            }
            Text("≈ \(Formatting.storage(bytes: QualityLadder.payloadBytes(kbps: step.nominalKbps, seconds: 240))) на 4 минуты · новые загрузки сразу идут по этой ступени")
                .font(.footnote).foregroundStyle(.secondary)
            repackRows(board)
        } header: {
            Text("Качество и память")
        } footer: {
            Text("Музыка хранится в приложении: при удалении приложения она пропадёт. Папка «Н.Музыка» видна в «Файлах» — скопируйте её.")
        }
        Section {
            // План 26: подкастам — своя ступень (речи хватает «Эконома»).
            Picker("Качество подкастов", selection: $settings[.podcastsQuality]) {
                ForEach(PodcastQuality.allCases, id: \.self) { quality in
                    Text(podcastQualityTitle(quality)).tag(quality.rawValue)
                }
            }
            podcastRows(board)
        } footer: {
            Text("Новые подкасты сохраняются этой ступенью. Перевод в подкасты из меню «⋯» файл не пережимает — для этого «Ужать подкасты».")
        }
        Section {
            Picker("Бюджет места", selection: $settings[.spaceBudgetGB]) {
                ForEach(Self.budgets, id: \.self) { gb in
                    Text(gb == 0 ? "Не задан" : "\(gb) ГБ").tag(gb)
                }
            }
            if let used = board.usedBytes {
                Text(usedText(used)).font(.footnote).foregroundStyle(.secondary)
            }
            evacuationRows(board)
        } footer: {
            Text("Сверх бюджета редко слушаемые треки перепаковываются ступенью ниже — ничего не удаляется. Удалить трек можно только вручную.")
        }
        .task(id: TaskKey(step: step, budget: settings[.spaceBudgetGB], running: board.isRunning)) {
            await board.refresh(step: step)
        }
        .confirmationDialog("Перепаковать в «\(step.titleRU)»?", isPresented: $confirmsRepack, titleVisibility: .visible) {
            Button("Перепаковать") { board.start(step: step) }
        } message: {
            Text("Старые файлы заменятся меньшими. Исходник остаётся, пока новый не записан; перед началом — копия базы.")
        }
        .confirmationDialog("Ужать подкасты?", isPresented: $confirmsPodcasts, titleVisibility: .visible) {
            Button("Перепаковать в «\(RepackBoard.podcastStep.titleRU)»") { board.startPodcasts() }
        } message: {
            Text("Подкасты крупнее «\(RepackBoard.podcastStep.titleRU)» заменятся меньшими файлами, музыка не тронется. Исходник остаётся, пока новый не записан; перед началом — копия базы.")
        }
        .confirmationDialog("Освободить место?", isPresented: $confirmsEvacuation, titleVisibility: .visible) {
            Button("Перепаковать редко слушаемые") { board.startEvacuation() }
        } message: {
            Text(board.evacuation.map(evacuationForecast) ?? "")
        }
        .alert("Не перепаковались", isPresented: $showsFailures) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failuresText(board))
        }
        PrefetchRow()
    }

    private struct TaskKey: Equatable {
        var step: QualityStep
        var budget: Int
        var running: Bool
    }

    private var step: QualityStep {
        QualityStep(rawValue: settings[.qualityStep]) ?? .default
    }

    private var stepBinding: Binding<QualityStep> {
        Binding(get: { step }, set: { settings[.qualityStep] = $0.rawValue })
    }

    // MARK: - Перепаковка

    @ViewBuilder
    private func repackRows(_ board: RepackBoard) -> some View {
        switch board.state {
        case .planning:
            HStack { Text("Перепаковка: считаю…"); Spacer(); ProgressView() }
        case .running(let done, let total):
            VStack(alignment: .leading, spacing: 6) {
                Text("Перепаковка: \(done) из \(total)")
                ProgressView(value: Double(done), total: Double(max(total, 1)))
            }
            Button("Остановить", role: .destructive) { board.cancel() }
        default:
            if let interrupted = board.interrupted, interrupted.remaining > 0 {
                Text(interruptedText(interrupted.goal, remaining: interrupted.remaining))
                Button("Продолжить") { board.resume() }
            } else if case .finished(let report) = board.state {
                Text(resultText(report)).font(.footnote).foregroundStyle(.secondary)
                if !report.failed.isEmpty {
                    Button("Почему не вышло: \(report.failed.count)") { showsFailures = true }
                }
            } else if case .failed(let reason) = board.state {
                Text(reason).font(.footnote).foregroundStyle(.red)
            }
            if let error = board.readError {
                Text(error).font(.footnote).foregroundStyle(.red)
            } else if let plan = board.forecast, plan.target == step {
                Text(forecastText(plan)).font(.footnote).foregroundStyle(.secondary)
                if !plan.jobs.isEmpty {
                    Button("Перепаковать") { confirmsRepack = true }
                }
            }
        }
    }

    private func forecastText(_ plan: RepackPlan) -> String {
        guard !plan.jobs.isEmpty else {
            if plan.skippedAlreadyFine + plan.skippedNotSmaller == 0 { return "В библиотеке пока нечего перепаковывать" }
            return "Перепаковывать нечего: сохранённые треки не крупнее «\(step.titleRU)», а выше сохранённого не поднять. Новые загрузки пойдут в «\(step.titleRU)»."
        }
        var text = "\(tracks(plan.jobs.count)) · освободится \(Formatting.storage(bytes: plan.savedBytes))"
        let skipped = plan.skippedAlreadyFine + plan.skippedNotSmaller
        if skipped > 0 { text += "; ещё \(skipped) уже не крупнее выбранной ступени" }
        return text
    }

    private func resultText(_ report: RepackRunner.Report) -> String {
        if let stop = report.stopReason {
            return "Остановлено: \(stop.messageRU). Перепаковано \(report.done), осталось \(report.remaining)"
        }
        if report.cancelled { return "Прервано: перепаковано \(report.done), осталось \(report.remaining)" }
        var text = "Готово: освобождено \(Formatting.storage(bytes: report.savedBytes))"
        if report.deferred > 0 { text += "; играли во время перепаковки — отложено \(report.deferred)" }
        if !report.failed.isEmpty { text += "; не вышло: \(report.failed.count)" }
        return text
    }

    private func interruptedText(_ goal: RepackBoard.Goal, remaining: Int) -> String {
        switch goal {
        case .step(let target): "Перепаковка в «\(target.titleRU)» прервана — осталось \(tracks(remaining))"
        case .evacuate: "Освобождение места прервано — осталось \(tracks(remaining))"
        case .podcasts: "«Ужать подкасты» прервано — осталось \(tracks(remaining))"
        }
    }

    // MARK: - Подкасты (план 26)

    private func podcastQualityTitle(_ quality: PodcastQuality) -> String {
        switch quality {
        case .economy: "\(quality.titleRU) · \(QualityStep.economy.nominalKbps)"
        case .music: "\(quality.titleRU) · \(step.titleRU)"
        }
    }

    /// «Ужать подкасты»: сколько подкастов крупнее «Эконома» и сколько освободится; нечего — строки нет.
    @ViewBuilder
    private func podcastRows(_ board: RepackBoard) -> some View {
        if !board.isRunning, board.readError == nil, let plan = board.podcastForecast, !plan.jobs.isEmpty {
            Text("Крупнее «\(plan.target.titleRU)»: \(podcasts(plan.jobs.count)) · освободится \(Formatting.storage(bytes: plan.savedBytes))")
                .font(.footnote).foregroundStyle(.secondary)
            Button("Ужать подкасты") { confirmsPodcasts = true }
        }
    }

    /// «1 подкаст», «3 подкаста», «12 подкастов».
    private func podcasts(_ n: Int) -> String {
        let (mod10, mod100) = (n % 10, n % 100)
        let word = mod10 == 1 && mod100 != 11 ? "подкаст"
            : (2...4).contains(mod10) && !(12...14).contains(mod100) ? "подкаста" : "подкастов"
        return "\(n) \(word)"
    }

    private func failuresText(_ board: RepackBoard) -> String {
        guard case .finished(let report) = board.state else { return "" }
        let titles = Dictionary(app.libraryTracks.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        return report.failed.prefix(20).map { "\(titles[$0.trackID] ?? "Трек удалён"): \($0.reason)" }
            .joined(separator: "\n")
    }

    // MARK: - Мягкая эвакуация

    @ViewBuilder
    private func evacuationRows(_ board: RepackBoard) -> some View {
        if let plan = board.evacuation, !board.isRunning {
            if plan.jobs.isEmpty {
                Text("Бюджет превышен на \(Formatting.storage(bytes: plan.neededBytes)), а перепаковывать уже нечего. Освободить место можно только удалением — это решать вам.")
                    .font(.footnote).foregroundStyle(.orange)
            } else {
                Text(evacuationForecast(plan)).font(.footnote).foregroundStyle(.orange)
                Button("Освободить место") { confirmsEvacuation = true }
            }
        }
    }

    private func evacuationForecast(_ plan: EvacuationPlan) -> String {
        var text = "Перепакуется \(tracks(plan.jobs.count)) из редко слушаемых ступенью ниже, освободится ≈ \(Formatting.storage(bytes: plan.savedBytes))"
        if !plan.reachedBudget {
            text += ". До бюджета не хватит ещё \(Formatting.storage(bytes: plan.shortfallBytes)) — это только удалением, решать вам"
        }
        return text
    }

    private func usedText(_ used: Int64) -> String {
        let budget = settings[.spaceBudgetGB]
        guard budget > 0 else { return "Музыка занимает \(Formatting.storage(bytes: used))" }
        return "Занято \(Formatting.storage(bytes: used)) из \(Formatting.storage(bytes: Int64(budget) * 1_000_000_000))"
    }

    /// «1 трек», «3 трека», «12 треков».
    private func tracks(_ n: Int) -> String {
        let (mod10, mod100) = (n % 10, n % 100)
        let word = mod10 == 1 && mod100 != 11 ? "трек"
            : (2...4).contains(mod10) && !(12...14).contains(mod100) ? "трека" : "треков"
        return "\(n) \(word)"
    }
}

/// «Предзагрузка: N МБ» и «Очистить» (2026-12-08): сколько сейчас лежит заранее скачанного (не библиотека — кэш
/// потоков), число — с диска при показе и живое при работе.
private struct PrefetchRow: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let prefetch = app.prefetch
        let megabytes = Int((Double(prefetch.usedBytes) / 1_000_000).rounded())
        Section {
            HStack {
                Text("Предзагрузка: \(megabytes) МБ")
                    .monospacedDigit()
                Spacer()
                Button("Очистить") { prefetch.clear() }
                    .buttonStyle(.borderless)
                    .disabled(prefetch.usedBytes == 0)
            }
        } footer: {
            Text("Что скорее всего включишь следующим — очередь, «Плейлист дня», «Недавнее», «Популярное» любимых исполнителей — заранее скачивается, и тап играет сразу. Только по Wi‑Fi без «Экономии данных», не в энергосбережении, не больше 1 ГБ — давнее вытесняется само. Это кэш, не библиотека.")
        }
        .task { await prefetch.refreshUsage() }
    }
}
