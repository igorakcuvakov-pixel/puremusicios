/// «Лучшие совпадения» YouTube Music — только пока YouTube включён (выключен — подсказок нет, без запроса).
public struct GatedSuggestions: SuggestionSource {
    let base: any SuggestionSource
    let preferences: SourcePreferencesBox

    public init(base: any SuggestionSource, preferences: SourcePreferencesBox) {
        self.base = base
        self.preferences = preferences
    }

    public func suggestions(for prefix: String) async throws -> TrackSuggestions {
        guard preferences.current.isActive(.youtube) else { return .empty }
        return try await base.suggestions(for: prefix)
    }
}
