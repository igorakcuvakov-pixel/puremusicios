import AppIntents
import SwiftUI
import WidgetKit

/// Пункты управления Пластинки (Пункт управления, экран блокировки, кнопка действия). Расширение ничего не хранит и
/// ничего не делит с приложением: тап открывает приложение, намерение выполняется там.
@main
struct PlastinkaControls: WidgetBundle {
    var body: some Widget {
        RecognizeControl()
    }
}

/// «Распознать песню»: Пластинка открывается сразу на «Слушаю…».
struct RecognizeControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "plastinka.recognize") {
            ControlWidgetButton(action: OpenRecognizeIntent()) {
                Label("Распознать", systemImage: "waveform.badge.magnifyingglass")
            }
        }
        .displayName("Распознать песню")
        .description("Открывает Н.Музыку и сразу слушает, что играет рядом.")
    }
}
