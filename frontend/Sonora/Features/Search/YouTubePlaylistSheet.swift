import SwiftUI

/// Публичный плейлист YouTube: выбор видео для воспроизведения во встроенном плеере.
struct YouTubePlaylistSheet: View {
    let playlistID: String

    @Environment(SearchViewModel.self) private var search
    @Environment(AudioPlaybackManager.self) private var playback
    @Environment(PhoneDownloadService.self) private var downloads
    @Environment(\.dismiss) private var dismiss
    @State private var playlist: YouTubePlaylist?
    @State private var selectedItemIDs: Set<String> = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var isPlayerPresented = false
    @State private var isNowPlayingPresented = false

    /// Выбранные песни играют в нашем плеере звуком с сервера, видео не грузится.
    private func listenToSelection() {
        guard let first = selectedItems.first(where: YouTubeListening.isListenable),
              YouTubeListeningAction.play(first, in: selectedItems, playback: playback)
        else {
            return
        }
        isNowPlayingPresented = true
    }

    private var selectedItems: [SearchResult] {
        guard let playlist else { return [] }
        return playlist.items.filter { selectedItemIDs.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Плейлист YouTube")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Закрыть") { dismiss() }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        if let playlist, !playlist.items.isEmpty {
                            Button(selectionButtonTitle) {
                                toggleAllItems()
                            }
                        }
                    }
                }
        }
        .task {
            await loadPlaylist()
        }
    }

    @ViewBuilder
    private var content: some View {
        if isLoading {
            ProgressView("Загружаем список песен")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage {
            ContentUnavailableView {
                Label("Плейлист не загрузился", systemImage: "exclamationmark.triangle")
            } description: {
                Text(errorMessage)
            } actions: {
                Button("Повторить") {
                    Task { await loadPlaylist() }
                }
            }
        } else if let playlist {
            playlistContents(playlist)
        }
    }

    private func playlistContents(_ playlist: YouTubePlaylist) -> some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                    Text(playlist.title)
                        .font(.headline)
                    Text(playlist.channel)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("Выбрано: \(selectedItems.count) из \(playlist.items.count)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, Spacing.xSmall)
            }

            Section("Видео") {
                ForEach(playlist.items) { item in
                    Button {
                        toggle(item)
                    } label: {
                        playlistRow(item)
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if item.canImport || item.availableLocally {
                            Button {
                                downloads.download(item)
                            } label: {
                                Label("На телефон", systemImage: "arrow.down.circle")
                            }
                            .tint(.blue)
                        }
                    }
                }
                if playlist.truncated {
                    Text("Показаны первые \(playlist.items.count) из \(playlist.totalCount) видео.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Button {
                    downloads.downloadSelected(selectedItems)
                } label: {
                    Label("Скачать выбранное на телефон", systemImage: "arrow.down.circle")
                }
                .disabled(selectedItems.isEmpty)
                Button(action: listenToSelection) {
                    Label("Слушать выбранное", systemImage: "play.fill")
                }
                .disabled(selectedItems.isEmpty)
                .modalNowPlaying(isPresented: $isNowPlayingPresented)
                Button {
                    isPlayerPresented = true
                } label: {
                    Label("Смотреть видео", systemImage: "play.rectangle")
                }
                .disabled(selectedItems.isEmpty)
                .fullScreenCover(isPresented: $isPlayerPresented) {
                    YouTubePlayerSheet(results: selectedItems)
                }
            } footer: {
                Text("Песни скачиваются по 10 сразу: сначала на сервер, затем на телефон.")
            }
        }
        .listStyle(.insetGrouped)
    }

    private func playlistRow(_ item: SearchResult) -> some View {
        HStack(spacing: Spacing.small) {
            ArtworkView(searchResult: item, pointSize: ArtworkSize.row)
                .frame(width: ArtworkSize.row, height: ArtworkSize.row)
            VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                Text(item.title)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(item.artist)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                downloadStatus(item)
            }
            Spacer(minLength: Spacing.xSmall)
            Image(
                systemName: selectedItemIDs.contains(item.id)
                    ? "checkmark.circle.fill"
                    : "circle"
            )
                .font(.title3)
                .foregroundStyle(
                    selectedItemIDs.contains(item.id) ? Color.accentColor : Color.secondary
                )
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func downloadStatus(_ item: SearchResult) -> some View {
        switch downloads.phase(for: item) {
        case .preparing?:
            Text("В очереди")
                .foregroundStyle(.secondary)
        case .processing(let progress)?:
            Text(progress.map { "Загрузка на сервер: \($0)%" } ?? "Загрузка на сервер")
                .foregroundStyle(.secondary)
        case .savingToPhone(let progress)?:
            Text("На телефон: \(Int(progress * 100))%")
                .foregroundStyle(.secondary)
        case .saved?:
            Text("Скачано на телефон")
                .foregroundStyle(.green)
        case .failed(let message)?:
            Text(message)
                .foregroundStyle(.red)
        case nil:
            EmptyView()
        }
    }

    private var selectionButtonTitle: String {
        selectedItemIDs.count == playlist?.items.count ? "Снять все" : "Выбрать все"
    }

    private func toggle(_ item: SearchResult) {
        if selectedItemIDs.contains(item.id) {
            selectedItemIDs.remove(item.id)
        } else {
            selectedItemIDs.insert(item.id)
        }
    }

    private func toggleAllItems() {
        guard let playlist else { return }
        if selectedItemIDs.count == playlist.items.count {
            selectedItemIDs.removeAll()
        } else {
            selectedItemIDs = Set(playlist.items.map(\.id))
        }
    }

    private func loadPlaylist() async {
        isLoading = true
        errorMessage = nil
        do {
            let loadedPlaylist = try await search.youtubePlaylist(id: playlistID)
            try Task.checkCancellation()
            playlist = loadedPlaylist
            selectedItemIDs = Set(loadedPlaylist.items.map(\.id))
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}
