import SwiftUI

/// Список плейлистов: создание, переименование и удаление.
struct PlaylistsView: View {
    @Environment(LibraryStore.self) private var library
    @State private var isCreating = false
    @State private var newPlaylistName = ""
    @State private var playlistToRename: Playlist?
    @State private var renamedName = ""
    @State private var playlistToDelete: Playlist?

    var body: some View {
        List {
            ForEach(library.playlists) { playlist in
                NavigationLink {
                    PlaylistDetailView(playlist: playlist)
                } label: {
                    PlaylistRow(playlist: playlist)
                }
                .contextMenu {
                    Button {
                        startRenaming(playlist)
                    } label: {
                        Label("Переименовать", systemImage: "pencil")
                    }
                    Button(role: .destructive) {
                        playlistToDelete = playlist
                    } label: {
                        Label("Удалить плейлист", systemImage: "trash")
                    }
                }
                .swipeActions {
                    Button(role: .destructive) {
                        playlistToDelete = playlist
                    } label: {
                        Label("Удалить", systemImage: "trash")
                    }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("Плейлисты")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    newPlaylistName = ""
                    isCreating = true
                } label: {
                    Label("Новый плейлист", systemImage: "plus")
                }
            }
        }
        .overlay {
            if library.playlists.isEmpty {
                ContentUnavailableView(
                    "Плейлистов пока нет",
                    systemImage: "music.note.list",
                    description: Text("Создайте плейлист кнопкой «+» или из меню любого трека.")
                )
            }
        }
        .refreshable {
            await library.refreshPlaylists()
        }
        .alert("Новый плейлист", isPresented: $isCreating) {
            TextField("Название", text: $newPlaylistName)
            Button("Создать") { create() }
            Button("Отмена", role: .cancel) {}
        }
        .alert("Переименовать плейлист", isPresented: isRenaming) {
            TextField("Название", text: $renamedName)
            Button("Сохранить") { rename() }
            Button("Отмена", role: .cancel) {}
        }
        .playlistDeletionConfirmation($playlistToDelete)
    }

    private var isRenaming: Binding<Bool> {
        Binding(
            get: { playlistToRename != nil },
            set: { isPresented in
                if !isPresented {
                    playlistToRename = nil
                }
            }
        )
    }

    private func startRenaming(_ playlist: Playlist) {
        renamedName = playlist.name
        playlistToRename = playlist
    }

    private func create() {
        let name = newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        Task { _ = await library.createPlaylist(named: name) }
    }

    private func rename() {
        let name = renamedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let playlist = playlistToRename, !name.isEmpty, name != playlist.name else { return }
        Task { await library.renamePlaylist(playlist, to: name) }
    }
}

private struct PlaylistDeletionModifier: ViewModifier {
    @Binding var playlist: Playlist?
    var onDeleted: (() -> Void)?

    @Environment(LibraryStore.self) private var library

    func body(content: Content) -> some View {
        content.confirmationDialog(
            "Удалить плейлист «\(playlist?.name ?? "")»?",
            isPresented: isPresented,
            titleVisibility: .visible,
            presenting: playlist
        ) { playlist in
            Button("Удалить плейлист", role: .destructive) {
                Task {
                    await library.deletePlaylist(playlist)
                    onDeleted?()
                }
            }
        } message: { _ in
            Text("Песни останутся в медиатеке.")
        }
    }

    private var isPresented: Binding<Bool> {
        Binding(
            get: { playlist != nil },
            set: { isShown in
                if !isShown {
                    playlist = nil
                }
            }
        )
    }
}

extension View {
    func playlistDeletionConfirmation(
        _ playlist: Binding<Playlist?>,
        onDeleted: (() -> Void)? = nil
    ) -> some View {
        modifier(PlaylistDeletionModifier(playlist: playlist, onDeleted: onDeleted))
    }
}
