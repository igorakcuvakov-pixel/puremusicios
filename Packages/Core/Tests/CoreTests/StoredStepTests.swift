import Foundation
import Testing
import Core

/// Выбранная ступень в UserDefaults (план 07): чтение с любого потока, тот же ключ, что у настроек приложения.
struct StoredStepTests {
    func suite() -> (UserDefaults, String) {
        let name = "stored-step-\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    @Test func missingOrGarbageIsDefault() {
        let (defaults, name) = suite()
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(QualityStep.stored(in: defaults) == .transparent)
        defaults.set("loud", forKey: QualityStep.defaultsKey)
        #expect(QualityStep.stored(in: defaults) == .transparent)
    }

    @Test func storedStepIsRead() {
        let (defaults, name) = suite()
        defer { defaults.removePersistentDomain(forName: name) }
        QualityStep.compact.store(in: defaults)
        #expect(QualityStep.stored(in: defaults) == .compact)
        #expect(defaults.string(forKey: "plastinka.quality.step") == "compact")
    }

    @Test func lowerStep() {
        #expect(QualityStep.max.lower == .transparent)
        #expect(QualityStep.transparent.lower == .compact)
        #expect(QualityStep.compact.lower == .economy)
        #expect(QualityStep.economy.lower == nil)
    }
}
