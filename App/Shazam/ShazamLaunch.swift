import AppIntents
import Observation

/// «Распознать» пришло снаружи (команда Siri, пункт управления): начать слушать, как только корень готов и сцена
/// активна. Файл общий с расширением пунктов управления (PlastinkaControls): намерение там только описано, выполняется
/// оно в приложении — App Group не нужна.
@MainActor @Observable
final class ShazamLaunch {
    static let shared = ShazamLaunch()
    var pending = false
}

/// Экран, который открывает пункт управления. Пока один — «Распознать».
enum PlastinkaScreen: String, AppEnum {
    case recognize

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Экран" }
    static var caseDisplayRepresentations: [PlastinkaScreen: DisplayRepresentation] {
        [.recognize: "Распознать песню"]
    }
}

/// Пункт управления «Распознать песню»: открывает Пластинку сразу на «Слушаю…».
struct OpenRecognizeIntent: OpenIntent {
    static var title: LocalizedStringResource { "Открыть «Распознать»" }
    static var isDiscoverable: Bool { false }       // в «Быстрых командах» — RecognizeSongIntent

    @Parameter(title: "Экран", default: .recognize)
    var target: PlastinkaScreen

    @MainActor
    func perform() async throws -> some IntentResult {
        ShazamLaunch.shared.pending = true
        return .result()
    }
}
