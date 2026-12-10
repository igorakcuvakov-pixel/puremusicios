import SwiftUI
import Presentation

/// «О приложении»: версия и сборка из Info.plist, сколько треков в библиотеке и сколько они занимают.
/// Треки уже в памяти (`AppModel.tracks` наблюдает базу), поэтому сумма размеров — без запроса к базе.
struct AboutSection: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Section {
            LabeledContent("Версия", value: Self.version)
            LabeledContent("Треков в библиотеке", value: "\(app.libraryTracks.count)")
            LabeledContent("Занимают",
                           value: Formatting.storage(bytes: app.libraryTracks.reduce(0) { $0 + $1.sizeBytes }))
        } header: {
            Text("О приложении")
        } footer: {
            Text("Сделано Nikita Alutis")
        }
    }

    /// «0.2 (4)»: CFBundleShortVersionString и CFBundleVersion.
    static let version: String = {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }()
}
