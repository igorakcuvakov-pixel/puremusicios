import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import Core
import Library
import Presentation
import Recognizer

/// «Обложка…» (макет covers.html, карточка 2): варианты из каталогов и текущая, Google и Яндекс Картинки,
/// Фото, Файлы; переключатель «Только трек / Весь альбом». Своя картинка проходит обрезку до квадрата.
struct CoverPickerSheet: View {
    let track: LibraryTrack
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var model: CoverPickerModel?
    @State private var engine: ImageSearchWebView.Engine?
    @State private var cropping: CropItem?
    @State private var photo: PhotosPickerItem?
    @State private var pickingPhoto = false
    @State private var pickingFile = false
    @State private var pickFailure: String?

    private static let columns = [GridItem(.adaptive(minimum: 96, maximum: 140), spacing: 12)]

    var body: some View {
        NavigationStack {
            Group {
                if let model {
                    content(model)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle("Обложка")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
            .navigationDestination(item: $engine) { engine in
                ImageSearchScreen(engine: engine, query: model?.searchQuery ?? track.title) { image in
                    cropping = CropItem(image: image, source: .web)
                }
            }
        }
        .sheet(item: $cropping) { item in
            CropView(item: item, onDone: { data in
                cropping = nil
                Task { await model?.apply(data: data, source: item.source) }
            }, onCancel: { cropping = nil })
        }
        .photosPicker(isPresented: $pickingPhoto, selection: $photo, matching: .images)
        .onChange(of: photo) { _, item in
            guard let item else { return }
            photo = nil
            Task { await loadPhoto(item) }
        }
        .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.image]) { result in
            loadFile(result)
        }
        .onChange(of: model?.isDone) { _, done in
            if done == true { dismiss() }
        }
        .task {
            guard model == nil else { return }
            let picker = CoverPickerModel(track: track, dependencies: app.coverPickerDependencies())
            model = picker
            await picker.load()
        }
    }

    private func content(_ model: CoverPickerModel) -> some View {
        @Bindable var model = model
        let busy = model.status == .applying
        return List {
            if model.canChooseAlbum {
                Section {
                    Picker("Чью обложку", selection: $model.wholeAlbum) {
                        Text("Только трек").tag(false)
                        Text("Весь альбом").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                }
            }
            Section {
                LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 12) {
                    tile(caption: "Текущая") {
                        CoverImage(sha256: track.coverSHA256, size: 96)
                    } action: {
                        dismiss()
                    }
                    ForEach(model.options) { option in
                        tile(caption: option.source.displayName) {
                            CoverImage(artwork: .remote(option.previewURL), size: 96)
                        } action: {
                            Task { await model.choose(option) }
                        }
                    }
                }
                .padding(.vertical, 6)
                .disabled(busy)
                if model.status == .loading {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Ищу в iTunes, Deezer и MusicBrainz…").foregroundStyle(.secondary)
                    }
                    .font(.footnote)
                } else if let note = model.note {
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                Text("Варианты")
            }
            Section {
                Button { engine = .google } label: { Label("Найти в Google", systemImage: "magnifyingglass") }
                Button { engine = .yandex } label: { Label("Найти в Яндексе", systemImage: "magnifyingglass") }
                Button { pickingPhoto = true } label: { Label("Из Фото", systemImage: "photo.on.rectangle") }
                Button { pickingFile = true } label: { Label("Из Файлов", systemImage: "folder") }
            }
            .disabled(busy)
            if busy {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Ставлю обложку…").foregroundStyle(.secondary)
                }
            }
            if case .failed(let reason) = model.status {
                Text(reason).font(.footnote).foregroundStyle(.red)
            }
            if let pickFailure {
                Text(pickFailure).font(.footnote).foregroundStyle(.red)
            }
        }
    }

    private func tile(caption: String, @ViewBuilder image: () -> some View, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                image()
                Text(caption).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .buttonStyle(.plain)
    }

    private func loadPhoto(_ item: PhotosPickerItem) async {
        pickFailure = nil
        guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else {
            pickFailure = "Фото не открылось"
            return
        }
        cropping = CropItem(image: image.uprightForCrop(), source: .photos)
    }

    private func loadFile(_ result: Result<URL, Error>) {
        pickFailure = nil
        guard case .success(let url) = result else {
            if case .failure(let error) = result { pickFailure = ErrorText.describe(error, failed: "Файл не открылся") }
            return
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), let image = UIImage(data: data) else {
            pickFailure = "Это не картинка или файл не читается"
            return
        }
        cropping = CropItem(image: image.uprightForCrop(), source: .file)
    }
}
