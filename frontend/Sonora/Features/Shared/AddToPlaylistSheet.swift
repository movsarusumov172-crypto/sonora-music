import SwiftUI

/// Выбор плейлиста для трека или создание нового.
struct AddToPlaylistSheet: View {
    let track: Track

    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var newPlaylistName = ""
    @State private var isSaving = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    newPlaylistField
                }
                Section("Плейлисты") {
                    if library.playlists.isEmpty {
                        Text("Плейлистов пока нет")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(library.playlists) { playlist in
                        Button {
                            add(to: playlist)
                        } label: {
                            PlaylistRow(playlist: playlist)
                        }
                        .buttonStyle(.plain)
                        .disabled(isSaving)
                    }
                }
            }
            .navigationTitle("В плейлист")
            .navigationBarTitleDisplayMode(.inline)
            .dismissesKeyboard()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var trimmedName: String {
        newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var newPlaylistField: some View {
        HStack {
            TextField("Новый плейлист", text: $newPlaylistName)
                .submitLabel(.done)
                .onSubmit(createAndAdd)
            Button("Создать", action: createAndAdd)
                .disabled(trimmedName.isEmpty || isSaving)
        }
    }

    private func createAndAdd() {
        let name = trimmedName
        guard !name.isEmpty else { return }
        isSaving = true
        Task {
            if let playlist = await library.createPlaylist(named: name) {
                await library.add(track, to: playlist)
            }
            isSaving = false
            dismiss()
        }
    }

    private func add(to playlist: Playlist) {
        isSaving = true
        Task {
            await library.add(track, to: playlist)
            isSaving = false
            dismiss()
        }
    }
}
