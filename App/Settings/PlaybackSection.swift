import Player
import Settings
import SwiftUI

extension SettingsKey where Value == Bool {
    /// «Новый движок» (план 10b): сохранённые треки играет свой движок без пауз (true) или AVQueuePlayer, как раньше
    /// (false) — аварийный переключатель. По умолчанию включён.
    static var localEngine: Self { .init("player.localEngine", default: true) }

    /// «Продолжать похожим» (план 14): очередь кончается — дальше похожее с YouTube Music по последним сыгранным.
    /// По умолчанию включено. Включённую явно станцию («Радио по треку») не касается.
    static var continueSimilar: Self { .init("player.continueSimilar", default: true) }

    /// «Сводить по битам» (план 12): при перемешивании и в радио соседние треки переходят друг в друга по сильным
    /// долям, порядок подбирается по тональности, темпу и громкости. По умолчанию включено.
    static var beatTransitions: Self { .init("player.beatTransitions", default: true) }
}

extension SettingsKey where Value == Int {
    /// «Подгонка темпа» (план 12): насколько хвост уходящего может ускориться или замедлиться, %: 0, 3 или 6.
    static var tempoNudgeCap: Self { .init("player.tempoNudgeCap", default: 6) }
}

extension SettingsKey where Value == String {
    /// Выравнивание громкости скачанных треков: `off` (исходная громкость, как в других плеерах), `loud` (−11 LUFS),
    /// `standard` (−14 LUFS).
    static var loudnessNormalization: Self {
        .init("player.loudnessNormalization", default: LoudnessNormalization.off.rawValue)
    }
}

/// «Воспроизведение»: «Новый движок», «Продолжать похожим» (план 14), «Сводить по битам» и «Подгонка темпа» (план 12).
/// Плеер следует за настройкой сам (`PlayerEngine.follow`, `AppModel`): переключение посреди трека — тот же трек с той
/// же секунды.
struct PlaybackSection: View {
    @Environment(SettingsStore.self) private var settings

    /// «Подгонка темпа», %.
    static let nudgeCaps = [0, 3, 6]

    var body: some View {
        @Bindable var settings = settings
        Section {
            Toggle("Новый движок", isOn: $settings[.localEngine])
        } header: {
            Text("Воспроизведение")
        } footer: {
            Text("Бесшовное воспроизведение сохранённых треков с эквалайзером. Если на телефоне что-то звучит не так — выключите, плеер вернётся к прежнему.")
        }
        Section {
            Picker("Выравнивание громкости", selection: $settings[.loudnessNormalization]) {
                Text("Выкл").tag(LoudnessNormalization.off.rawValue)
                Text("Громко (−11 LUFS)").tag(LoudnessNormalization.loud.rawValue)
                Text("Стандарт (−14 LUFS)").tag(LoudnessNormalization.standard.rawValue)
            }
        } footer: {
            Text("«Выкл» играет треки на их исходной громкости (как в других плеерах). «Громко» и «Стандарт» приглушают слишком громкие записи, чтобы треки не скакали по громкости.")
        }
        Section {
            Toggle("Продолжать похожим", isOn: $settings[.continueSimilar])
        } footer: {
            Text("Очередь кончилась — дальше играет похожее с YouTube Music по последним трекам, без повторов. Скачанное играет из библиотеки.")
        }
        Section {
            Toggle("Сводить по битам", isOn: $settings[.beatTransitions])
            Picker("Подгонка темпа", selection: $settings[.tempoNudgeCap]) {
                ForEach(Self.nudgeCaps, id: \.self) { cap in
                    Text(cap == 0 ? "Выкл" : "до ±\(cap) %").tag(cap)
                }
            }
            .disabled(!settings[.beatTransitions])
        } footer: {
            if settings[.localEngine] {
                Text("При перемешивании и в радио соседние треки переходят друг в друга по сильным долям, а порядок подбирается по тональности, темпу и громкости. Хвост уходящего ускоряется или замедляется не больше, чем выбрано; не сводится — плавный переход за 2 секунды. Треки без анализа играют как обычно.")
            } else {
                Text("Работает только с новым движком.")
            }
        }
        .disabled(!settings[.localEngine])
    }
}
