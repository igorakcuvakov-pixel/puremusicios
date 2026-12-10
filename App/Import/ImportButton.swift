import SwiftUI
import UniformTypeIdentifiers
import Presentation

/// «Добавить файлы» в «Моё»: свои MP3, M4A, FLAC, WAV, Opus из «Файлов». Пока идёт импорт — крутилка.
struct ImportButton: View {
    @Environment(AppModel.self) private var app
    @State private var picking = false

    /// FLAC и Opus объявлены в project.yml (UTImportedTypeDeclarations): в системе их UTI может не быть.
    static let types: [UTType] = [.audio] + ["org.xiph.flac", "org.xiph.opus"].compactMap { UTType($0) }

    var body: some View {
        Group {
            if app.importer.isImporting {
                ProgressView()
            } else {
                Button {
                    picking = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Добавить файлы")
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: Self.types, allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): app.importFiles(urls)
            case .failure(let error): app.importer.report(ErrorText.describe(error, failed: "Файлы не открылись"))
            }
        }
    }
}
