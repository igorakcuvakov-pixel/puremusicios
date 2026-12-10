import SwiftUI
import Library
import Presentation

/// Что кладут в плейлист: цель и название — для подписи листа.
struct PlaylistPick: Identifiable {
    let id = UUID()
    let target: ListTarget
    let title: String
}

/// Лист «Добавить в плейлист…» (решение 6): «Новый плейлист» (создать и сразу положить) и плейлисты, новые сверху,
/// ✓ — трек уже там. Повтор — «Уже в плейлисте «X»», лист остаётся открытым. «Мне нравится» здесь нет: для него ♥.
struct AddToPlaylistSheet: View {
    let pick: PlaylistPick
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var naming = false
    @State private var name = ""
    @State private var note: String?

    var body: some View {
        let lists = app.lists
        let containing = lists.playlistIDs(containing: pick.target)
        NavigationStack {
            List {
                if let error = lists.actionError ?? lists.readError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.red)
                }
                if let note {
                    Text(note).font(.callout).foregroundStyle(.secondary)
                }
                Section {
                    Button {
                        name = ""
                        naming = true
                    } label: {
                        Label("Новый плейлист", systemImage: "plus")
                    }
                }
                Section {
                    ForEach(lists.shelf.playlists) { playlist in
                        Button {
                            Task { await add(to: playlist) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(playlist.name).foregroundStyle(Color.primary).lineLimit(1)
                                    Text(Formatting.trackCount(playlist.items.count))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if containing.contains(playlist.id) {
                                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                    }
                }
            }
            .navigationTitle("Добавить в плейлист")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
            }
            .alert("Новый плейлист", isPresented: $naming) {
                TextField("Название", text: $name)
                Button("Создать") { Task { await create() } }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("«\(pick.title)» сразу ляжет в него.")
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear { lists.actionError = nil }
    }

    private func add(to playlist: PlaylistSummary) async {
        note = nil
        switch await app.lists.add(pick.target, to: playlist.id) {
        case .added?: dismiss()
        case .alreadyThere?: note = "Уже в плейлисте «\(playlist.name)»"
        case nil: break            // причина — в lists.actionError, видна сверху листа
        }
    }

    private func create() async {
        note = nil
        if await app.lists.createPlaylist(named: name, adding: pick.target) != nil { dismiss() }
    }
}
