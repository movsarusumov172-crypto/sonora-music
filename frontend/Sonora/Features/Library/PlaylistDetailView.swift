import SwiftUI

/// Плейлист: обложка, кнопки воспроизведения, перестановка и удаление треков.
struct PlaylistDetailView: View {
    let playlist: Playlist

    @Environment(LibraryStore.self) private var library
    @Environment(AudioPlaybackManager.self) private var playback
    @Environment(\.dismiss) private var dismiss
    @State private var tracks: [Track] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var isRenaming = false
    @State private var renamedName = ""
    @State private var playlistToDelete: Playlist?
    @State private var sharedLink: SharedLink?
    @State private var isCreatingShareLink = false
    @State private var isConfirmingStopSharing = false

    var body: some View {
        List {
            header
                .listRowSeparator(.hidden)
            if let errorMessage {
                ErrorBanner(
                    message: errorMessage,
                    onRetry: { Task { await loadTracks() } },
                    onDismiss: { self.errorMessage = nil }
                )
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
            }
            ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                Button {
                    playback.play(tracks, startingAt: index)
                } label: {
                    TrackRow(track: track)
                }
                .buttonStyle(.plain)
                .trackActions(track, onRemoveFromPlaylist: { remove(track) })
            }
            .onMove(perform: move)
            .onDelete { offsets in
                offsets.map { tracks[$0] }.forEach(remove)
            }
        }
        .listStyle(.plain)
        .navigationTitle(currentPlaylist.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                EditButton()
                    .disabled(tracks.isEmpty)
                playlistMenu
            }
        }
        .overlay {
            if isLoading && tracks.isEmpty {
                ProgressView()
            } else if !isLoading && tracks.isEmpty && errorMessage == nil {
                ContentUnavailableView(
                    "В плейлисте нет песен",
                    systemImage: "music.note",
                    description: Text("Добавляйте песни через меню трека.")
                )
            }
        }
        .task {
            await loadTracks()
        }
        .refreshable {
            await loadTracks()
        }
        .alert("Переименовать плейлист", isPresented: $isRenaming) {
            TextField("Название", text: $renamedName)
            Button("Сохранить") { rename() }
            Button("Отмена", role: .cancel) {}
        }
        .playlistDeletionConfirmation($playlistToDelete, onDeleted: { dismiss() })
        .sheet(item: $sharedLink) { link in
            ActivityShareSheet(link: link)
                .presentationDetents([.medium, .large])
        }
        .confirmationDialog(
            "Закрыть доступ по ссылке?",
            isPresented: $isConfirmingStopSharing,
            titleVisibility: .visible
        ) {
            Button("Закрыть доступ", role: .destructive) {
                Task { await library.stopSharing(currentPlaylist) }
            }
        } message: {
            Text("Друзья больше не откроют плейлист по старой ссылке. Новая ссылка будет другой.")
        }
    }

    /// Актуальная версия плейлиста: после переименования имя меняется сразу.
    private var currentPlaylist: Playlist {
        library.playlists.first { $0.id == playlist.id } ?? playlist
    }

    private var header: some View {
        VStack(spacing: Spacing.small) {
            ArtworkView(
                playlist: currentPlaylist,
                pointSize: ArtworkSize.header,
                cornerRadius: CornerRadius.large
            )
            .frame(width: ArtworkSize.header, height: ArtworkSize.header)
            .shadow(color: .black.opacity(0.15), radius: 16, y: 8)
            Text(currentPlaylist.name)
                .font(.title2.bold())
                .multilineTextAlignment(.center)
            Text(RussianPlural.tracks(tracks.count))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if !tracks.isEmpty {
                PlayShuffleButtons(
                    onPlay: { playback.play(tracks, startingAt: 0) },
                    onShuffle: { playback.shufflePlay(tracks) }
                )
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Spacing.small)
    }

    private var playlistMenu: some View {
        Menu {
            Button {
                share()
            } label: {
                Label("Поделиться ссылкой", systemImage: "square.and.arrow.up")
            }
            .disabled(isCreatingShareLink)
            if currentPlaylist.shareURL != nil {
                Button {
                    isConfirmingStopSharing = true
                } label: {
                    Label("Закрыть доступ по ссылке", systemImage: "lock")
                }
            }
            Button {
                renamedName = currentPlaylist.name
                isRenaming = true
            } label: {
                Label("Переименовать", systemImage: "pencil")
            }
            Button(role: .destructive) {
                playlistToDelete = currentPlaylist
            } label: {
                Label("Удалить плейлист", systemImage: "trash")
            }
        } label: {
            Label("Ещё", systemImage: "ellipsis.circle")
        }
    }

    private func loadTracks() async {
        isLoading = true
        defer { isLoading = false }
        do {
            tracks = try await library.tracks(in: playlist)
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            errorMessage = "Не удалось загрузить песни плейлиста: \(error.localizedDescription)"
        }
    }

    /// Сервер принимает новый порядок целиком; если он не принят, возвращаем прежний.
    private func move(from source: IndexSet, to destination: Int) {
        let previousOrder = tracks
        tracks.move(fromOffsets: source, toOffset: destination)
        let newOrder = tracks.map(\.id)
        Task {
            do {
                try await library.reorder(playlist, trackIDs: newOrder)
            } catch {
                tracks = previousOrder
                errorMessage = "Не удалось сохранить порядок: \(error.localizedDescription)"
            }
        }
    }

    private func remove(_ track: Track) {
        Task {
            do {
                try await library.remove(track, from: playlist)
                tracks.removeAll { $0.id == track.id }
            } catch {
                errorMessage = "Не удалось убрать «\(track.title)»: \(error.localizedDescription)"
            }
        }
    }

    /// Ссылку создаёт сервер, поэтому окно «Поделиться» открывается после ответа.
    private func share() {
        isCreatingShareLink = true
        Task {
            defer { isCreatingShareLink = false }
            if let url = await library.shareLink(for: currentPlaylist) {
                sharedLink = SharedLink(url: url)
            }
        }
    }

    private func rename() {
        let name = renamedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != currentPlaylist.name else { return }
        Task { await library.renamePlaylist(currentPlaylist, to: name) }
    }
}
