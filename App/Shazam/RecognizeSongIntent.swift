import AppIntents

/// «Распознать песню» из Siri, «Быстрых команд» и Spotlight: приложение открывается и сразу слушает. Расширения нет —
/// команда только ставит флаг, корень подхватывает его, когда сцена активна (`ShazamSheetHost`).
struct RecognizeSongIntent: AppIntent {
    static var title: LocalizedStringResource { "Распознать песню" }
    static var description: IntentDescription {
        IntentDescription("Открывает Н.Музыку и слушает микрофон, чтобы узнать, что играет рядом.")
    }
    static var supportedModes: IntentModes { .foreground(.immediate) }

    @MainActor
    func perform() async throws -> some IntentResult {
        ShazamLaunch.shared.pending = true
        return .result()
    }
}

/// Команда без настройки: появляется в «Быстрых командах», Spotlight и Siri сама.
struct PlastinkaShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: RecognizeSongIntent(),
                    phrases: ["\(.applicationName), распознай песню",
                              "\(.applicationName), что играет",
                              "Распознать песню \(.applicationName)"],
                    shortTitle: "Распознать песню",
                    systemImageName: "waveform.badge.magnifyingglass")
    }
}
