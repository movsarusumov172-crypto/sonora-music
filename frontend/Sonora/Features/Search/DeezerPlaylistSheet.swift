import SwiftUI

/// Плейлист Deezer: открывает поиск каждой песни для подтверждения подходящей версии.
struct DeezerPlaylistSheet: View {
    let playlistID: String

    @Environment(SearchViewModel.self) private var search
    @Environment(\.dismiss) private var dismiss
    @State private var playlist: YouTubePlaylist?
    @State private var errorMessage: String?
    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("Загружаем плейлист")
                } else if let errorMessage {
                    ContentUnavailableView(
                        "Плейлист не загрузился", systemImage: "exclamationmark.triangle",
                        description: Text(errorMessage)
                    )
                } else if let playlist {
                    List {
                        Section {
                            Text(playlist.title).font(.headline)
                            Text(playlist.channel).foregroundStyle(.secondary)
                        }
                        Section {
                            ForEach(playlist.items) { item in
                                NavigationLink {
                                    DeezerTrackMatches(item: item)
                                } label: {
                                    VStack(alignment: .leading) {
                                        Text(item.title)
                                        Text(item.artist).font(.subheadline).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        } footer: {
                            Text("Выберите песню и подходящую версию в YouTube для прослушивания или сохранения.")
                        }
                        if playlist.truncated {
                            Text("Показаны первые 200 записей плейлиста.")
                                .font(.footnote)
                        }
                    }
                }
            }
            .navigationTitle("Плейлист Deezer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
            .task { await load() }
        }
    }

    private func load() async {
        do {
            let id: String
            if SearchViewModel.isDeezerShortLink(playlistID) {
                id = try await search.resolveDeezerLink(playlistID)
            } else {
                id = playlistID
            }
            playlist = try await search.deezerPlaylist(id: id)
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}

private struct DeezerTrackMatches: View {
    let item: SearchResult
    @Environment(SearchViewModel.self) private var search
    @State private var results: [SearchResult] = []
    @State private var errorMessage: String?
    @State private var isLoading = true

    var body: some View {
        Group {
            if isLoading {
                ProgressView("Ищем версии песни")
            } else if let errorMessage {
                ContentUnavailableView(
                    "Поиск не удался", systemImage: "exclamationmark.triangle",
                    description: Text(errorMessage)
                )
            } else if results.isEmpty {
                ContentUnavailableView.search(text: "\(item.artist) \(item.title)")
            } else {
                List(results) { result in
                    SearchResultRow(result: result, queue: results)
                }
            }
        }
        .navigationTitle(item.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do {
                results = try await search.findPlaylistTrack(item)
            } catch is CancellationError {
                return
            } catch {
                errorMessage = error.localizedDescription
            }
            isLoading = false
        }
    }
}
