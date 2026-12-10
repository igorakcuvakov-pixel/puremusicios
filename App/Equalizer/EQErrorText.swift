import Equalizer
import Presentation

/// Ошибки эквалайзера на экране: у AutoEQ — свои русские причины, остальное — через `ErrorText`
/// (английский `localizedDescription` системы на экран не попадает).
enum EQErrorText {
    static func describe(_ error: Error, failed action: String) -> String {
        if let autoEQ = error as? AutoEQError, let text = autoEQ.errorDescription { return text }
        return ErrorText.describe(error, failed: action)
    }
}
