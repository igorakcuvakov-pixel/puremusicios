import AVFoundation
import Combine
import Equalizer
import Presentation
import SwiftUI

/// Полноэкранный тест подбора вкуса (§3.6): условия → отрывки → громкость → 12 проб → подтверждение → итог.
struct EQTestFlow: View {
    @Environment(EQController.self) private var eq
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var runner: TestRunner?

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
            app.player.pause()
            let urls = app.tracks.map { app.paths.url(forRelativePath: $0.fileRelativePath) }
            runner = TestRunner(eq: eq, tracks: urls, describe: { ErrorText.reason($0) })
        }
        .onChange(of: eq.output) { _, output in runner?.routeChanged(output) }
        .onChange(of: eq.volume) { _, volume in runner?.volumeChanged(volume) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await runner?.resumeFromStart() }
            } else {
                runner?.pause()
            }
        }
        // Звонок без ухода в фон останавливает движок стенда: пауза до «Продолжить» (§6.1).
        // Уведомление может прийти не с главного потока — на главный его переносит receive(on:).
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .map { ($0.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue }
            .receive(on: DispatchQueue.main)) { began in
            if began { runner?.interrupt() }
        }
        .onDisappear { runner?.cancel() }
    }

    @ViewBuilder private func content(_ runner: TestRunner) -> some View {
        if runner.isInterrupted {
            VStack(spacing: 16) {
                Text("Звук прервался — проба начнётся сначала")
                Button("Продолжить") { Task { await runner.resumeAfterInterruption() } }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(.black)
            }
        } else {
            stage(runner)
        }
    }

    @ViewBuilder private func stage(_ runner: TestRunner) -> some View {
        switch runner.stage {
        case .intro:
            VStack(spacing: 16) {
                Text(runner.axes == .car
                     ? "Машина на стоянке, двигатель как обычно. 12 коротких сравнений, около 7 минут."
                     : "Тихое место, шумоподавление — как обычно. «Адаптацию наушников» выключи в настройках: её состояние приложению не видно. Пространственный звук — как обычно. 12 коротких сравнений, около 7 минут.")
                Button("Начать") { Task { await runner.prepare() } }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(.black)
            }
        case .preparing:
            ProgressView("Готовлю отрывки…")
        case .volume:
            VStack(spacing: 16) {
                Text("Поставь удобную громкость кнопками громкости. Дальше её не меняй.")
                Button("Готово") { Task { await runner.confirmVolume() } }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(.black)
            }
        case .trial(let number, let confirmation):
            trial(runner, title: confirmation ? "Проверка \(number - 12) из 2" : "Сравнение \(number) из 12")
        case .done(let outcome):
            VStack(spacing: 16) {
                Text("Бас \(EQFormat.db(outcome.result.b, digits: 0)) · Верх \(EQFormat.db(outcome.result.t, digits: 0))")
                    .font(.title2.bold())
                if outcome.weakDifferences { Text("Различия слабые — оставляю ближе к нейтрали") }
                if outcome.rejected { Text("Найденное не победило коррекцию — вкус оставлен нейтральным") }
                Button("Готово") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(.black)
            }
        case .failed(let message):
            VStack(spacing: 16) {
                Text(message).foregroundStyle(.red)
                Button("Закрыть") { dismiss() }
            }
        }
    }

    private func trial(_ runner: TestRunner, title: String) -> some View {
        VStack(spacing: 20) {
            Text(title).font(.headline)
            if let banner = runner.banner {
                Text(banner).foregroundStyle(.orange)
            }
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
            VStack(spacing: 8) {
                answer(runner, "1 заметно лучше", -2)
                answer(runner, "1 чуть лучше", -1)
                answer(runner, "Одинаково", 0)
                answer(runner, "2 чуть лучше", 1)
                answer(runner, "2 заметно лучше", 2)
            }
        }
        .disabled(runner.isRendering)
    }

    private func answer(_ runner: TestRunner, _ title: String, _ value: Int) -> some View {
        Button(title) { Task { await runner.answer(value) } }
            .frame(maxWidth: .infinity)
            .buttonStyle(.bordered)
    }

    private func close() {
        runner?.cancel()
        dismiss()
    }
}
