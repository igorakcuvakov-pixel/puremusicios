import AVFoundation
import Combine
import Equalizer
import Presentation
import SwiftUI

/// Полноэкранный подбор вкуса поиском по линии (спека 2026-12-07, §3.4): условия → отрывки → громкость → 12–15 шагов
/// → слепая проверка → итог. Только наушники; машина идёт в прежний `EQTestFlow`.
struct EQLineTestFlow: View {
    @Environment(EQController.self) private var eq
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var runner: LineRunner?
    /// Профиль, с которым открыт подбор: сменился выход — итог уже в нём, а кнопки итога не должны попасть в другой.
    @State private var startProfileID: String?

    var body: some View {
        NavigationStack {
            Group {
                if let runner { content(runner) } else { ProgressView() }
            }
            .padding()
            .navigationTitle("Подбор по слуху")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { close() }
                }
            }
        }
        .task {
            guard runner == nil else { return }
            startProfileID = eq.activeProfileID
            app.player.pause()
            let tracks = app.tracks
            runner = LineRunner(eq: eq, tracks: tracks.map { app.paths.url(forRelativePath: $0.fileRelativePath) },
                                titles: tracks.map { [$0.artistName, $0.title].compactMap { $0 }.joined(separator: " — ") },
                                describe: { ErrorText.reason($0) })
        }
        .onChange(of: eq.output) { _, output in
            runner?.routeChanged(output)
            // Итог уже сохранён в профиль наушников; «Вернуть вкус до подбора» остаётся в эквалайзере. Экран итога
            // с кнопками, нацеленными на чужой профиль, закрывается.
            if case .done? = runner?.stage, eq.activeProfileID != startProfileID { close() }
        }
        .onChange(of: eq.volume) { _, volume in runner?.volumeChanged(volume) }
        // Фон — подбор выброшен, ничего не сохранено (§4.9). `.inactive` (Пункт управления, шторка) — не прерывание
        // и ничего не делает; звонок и Siri ловит уведомление ниже.
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { close() }
        }
        // Уведомление может прийти не с главного потока — на главный его переносит receive(on:).
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .map { ($0.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue }
            .receive(on: DispatchQueue.main)) { began in
            if began { runner?.interrupt() }
        }
        .onDisappear { runner?.cancel() }
    }

    @ViewBuilder private func content(_ runner: LineRunner) -> some View {
        if runner.isInterrupted {
            VStack(spacing: 16) {
                Text("Звук прервался — шаг начнётся сначала")
                Button("Продолжить") { Task { await runner.resumeAfterInterruption() } }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(.black)
            }
        } else {
            stage(runner)
        }
    }

    @ViewBuilder private func stage(_ runner: LineRunner) -> some View {
        switch runner.stage {
        case .intro:
            intro(runner)
        case .preparing:
            ProgressView("Готовлю отрывки…")
        case .volume:
            VStack(spacing: 16) {
                Text("Поставь громкость, на которой обычно слушаешь музыку. Дальше её не меняй: AirPods звучат "
                     + "по-разному на разной громкости.")
                Button("Готово") { runner.confirmVolume() }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(.black)
            }
        case .step:
            step(runner)
        case .computing:
            // Шаг остаётся на экране, пока считается следующая линия; проба проверки рендерится — просто ожидание.
            if runner.resultDB.isEmpty { step(runner).disabled(true) } else { ProgressView() }
        case .validation(let number, let count):
            validation(runner, number: number, of: count)
        case .done(let outcome):
            done(runner, outcome)
        case .failed(let message):
            VStack(spacing: 16) {
                Text(message).foregroundStyle(.red)
                Button("Закрыть") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(.black)
            }
        }
    }

    private func intro(_ runner: LineRunner) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Подбор вкуса по слуху: 5 ручек — бас, тепло, присутствие, верх, воздух. На каждом шаге один "
                     + "ползунок меняет звук — найди, где лучше всего. 12–15 шагов и до 3 слепых проверок, около 8 минут.")
                Text(runner.correctionCaption.map { "Основа — коррекция «\($0)», она остаётся." }
                     ?? "Коррекции нет — подбор пойдёт поверх звука наушников как есть.")
                Text("• Тихое место, оба наушника в ушах, шумоподавление — как обычно.\n"
                     + "• «Адаптацию наушников» выключи в настройках: её состояние приложению не видно.\n"
                     + "• Громкость поставишь на следующем шаге — ту, на которой обычно слушаешь.")
                Button("Начать") { Task { await runner.prepare() } }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private func step(_ runner: LineRunner) -> some View {
        VStack(spacing: 20) {
            VStack(spacing: 4) {
                Text(runner.axisTitle.map { "Шаг \(runner.stepNumber) · \($0)" } ?? "Шаг \(runner.stepNumber)")
                    .font(.headline)
                Text("из 12–15").font(.footnote).foregroundStyle(.secondary)
            }
            if let banner = runner.banner {
                Text(banner).foregroundStyle(.orange)
            }
            Text("Веди ползунок и слушай. Отпусти там, где звучит лучше всего.")
            Slider(value: Binding(get: { runner.slider }, set: { runner.slide(to: $0) }), in: 0...1)
                .accessibilityLabel("Звук")
            VStack(spacing: 4) {
                Picker("Отрывок", selection: Binding(get: { runner.excerpt }, set: { runner.select(excerpt: $0) })) {
                    ForEach(runner.excerptTitles.indices, id: \.self) { e in
                        Text("\(e + 1)").tag(e)
                    }
                }
                .pickerStyle(.segmented)
                if runner.excerptTitles.indices.contains(runner.excerpt) {
                    Text(runner.excerptTitles[runner.excerpt]).font(.footnote).foregroundStyle(.secondary)
                }
            }
            Button("Здесь лучше всего") { Task { await runner.choose() } }
                .buttonStyle(.borderedProminent)
                .foregroundStyle(.black)
                .disabled(!runner.canAnswer || !runner.moved)
            Button("Разницы не слышу") { Task { await runner.noDifference() } }
                .buttonStyle(.bordered)
                .disabled(!runner.canAnswer)
        }
    }

    private func validation(_ runner: LineRunner, number: Int, of count: Int) -> some View {
        VStack(spacing: 20) {
            Text("Проверка вслепую · \(number) из \(count)").font(.headline)
            if let banner = runner.banner {
                Text(banner).foregroundStyle(.orange)
            }
            Text("Переключай «1» и «2» сколько угодно. Какой вариант лучше?")
            HStack(spacing: 16) {
                ForEach(0..<2) { side in
                    Button {
                        runner.play(side)
                    } label: {
                        Text("\(side + 1)").font(.largeTitle.bold()).frame(maxWidth: .infinity, minHeight: 80)
                    }
                    .buttonStyle(.bordered)
                    .tint(runner.playing == side ? .accentColor : .secondary)
                }
            }
            HStack(spacing: 16) {
                ForEach(0..<2) { side in
                    Button("Лучше \(side + 1)") { Task { await runner.pick(side) } }
                        .frame(maxWidth: .infinity)
                        .buttonStyle(.bordered)
                        .disabled(runner.banner != nil)
                }
            }
        }
    }

    @ViewBuilder private func done(_ runner: LineRunner, _ outcome: LineOutcome) -> some View {
        switch outcome {
        case .passed:
            applied(runner, message: outcome.message(profileName: runner.profileName))
        case .failed:
            if runner.appliedAnyway {
                // «Поставить новый всё равно» нажата: итог в профиле — тот же экран итога, без текста проверки
                // (он говорит «Оставлен прежний»); «Вернуть как было» откатывает (`LineRunner.appliedAnyway`).
                applied(runner, message: nil)
            } else {
                VStack(spacing: 16) {
                    Text(outcome.message(profileName: runner.profileName))
                    // Проверка «N из N» строгая: безопасное — оставить прежний вкус — главная кнопка.
                    Button("Поставить новый всё равно") { runner.applyAnyway() }
                        .buttonStyle(.bordered)
                    Button("Оставить как было") { dismiss() }
                        .buttonStyle(.borderedProminent)
                        .foregroundStyle(.black)
                }
            }
        case .nothingNeeded:
            VStack(spacing: 16) {
                Text(outcome.message(profileName: runner.profileName))
                Button("Готово") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(.black)
            }
        }
    }

    /// Итог в профиле: график с «Было», оси, текст проверки (если есть), заметки у края; «Готово» и откат.
    private func applied(_ runner: LineRunner, message: String?) -> some View {
        ScrollView {
            VStack(spacing: 16) {
                Text("Вкус подобран").font(.title2.bold())
                EQGraph(points: eq.chain.curve, showsManual: !eq.manual.isFlat, before: before(runner))
                    .frame(height: 220)
                Text(LineSession.summary(runner.resultDB))
                if let message { Text(message) }
                ForEach(runner.edgeNotes, id: \.self) { note in
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                }
                Button("Готово") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(.black)
                Button("Вернуть как было") {
                    runner.rollback()
                    dismiss()
                }
                .buttonStyle(.bordered)
            }
        }
    }

    /// «Было»: итог с прежним вкусом — новый итог минус новый вкус плюс отклик прежнего.
    private func before(_ runner: LineRunner) -> [Double] {
        let previous = runner.previous.sections(car: false)
        return eq.chain.curve.map { $0.total - $0.taste + Equalizer.Section.responseDB(previous, at: $0.hz) }
    }

    private func close() {
        runner?.cancel()
        dismiss()
    }
}
