import SwiftUI

/// Поиск песни на YouTube, который открывается лупой в правом верхнем углу главной.
///
/// Отдельный экран, а не вкладка «Поиск»: здесь нужен только YouTube и одно поле.
struct YouTubeQuickSearchSheet: View {
    @Environment(YouTubeQuickSearchModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @FocusState private var isFieldFocused: Bool
    @State private var playlistSelection: YouTubePlaylistSelection?
    @State private var deezerSelection: YouTubePlaylistSelection?
    @State private var spotifySelection: YouTubePlaylistSelection?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchField
                stateView
            }
            .navigationTitle("Поиск на YouTube")
            .navigationBarTitleDisplayMode(.inline)
            // Экран — лист: наш плеер показывается поверх него, а не под ним.
            .environment(\.presentsPlayerModally, true)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .sheet(item: $playlistSelection) { selection in
            YouTubePlaylistSheet(playlistID: selection.id)
        }
        .sheet(item: $spotifySelection) { selection in
            PlaylistImportSheet(spotifyPlaylistID: selection.id)
        }
        .sheet(item: $deezerSelection) { selection in
            DeezerPlaylistSheet(playlistID: selection.id)
        }
        .task {
            isFieldFocused = true
        }
    }

    @ViewBuilder
    private var searchField: some View {
        @Bindable var model = model
        HStack(spacing: Spacing.small) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Песня, исполнитель или ссылка на плейлист", text: $model.query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($isFieldFocused)
                .onSubmit {
                    if let id = SearchViewModel.spotifyPlaylistID(from: model.query) {
                        spotifySelection = YouTubePlaylistSelection(id: id)
                    } else if let id = SearchViewModel.youtubePlaylistID(from: model.query) {
                        playlistSelection = YouTubePlaylistSelection(id: id)
                    } else if let id = SearchViewModel.deezerPlaylistID(from: model.query) {
                        deezerSelection = YouTubePlaylistSelection(id: id)
                    } else if SearchViewModel.isDeezerShortLink(model.trimmedQuery) {
                        deezerSelection = YouTubePlaylistSelection(id: model.trimmedQuery)
                    } else {
                        model.submit()
                    }
                }
            if !model.query.isEmpty {
                Button {
                    model.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel("Очистить запрос")
            }
        }
        .padding(Spacing.small)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: CornerRadius.medium))
        .padding(Spacing.medium)
    }

    @ViewBuilder
    private var stateView: some View {
        switch model.state {
        case .idle:
            ContentUnavailableView(
                "Что послушать?",
                systemImage: "music.note.list",
                description: Text("Введите песню или вставьте ссылку на YouTube-плейлист.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loading:
            ProgressView("Ищем на YouTube")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView {
                Label("Поиск не удался", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Повторить") { model.submit() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loaded:
            resultsList
        }
    }

    private var resultsList: some View {
        List {
            ForEach(model.results) { result in
                SearchResultRow(result: result, queue: model.results)
            }
        }
        .listStyle(.plain)
        .overlay {
            if model.results.isEmpty {
                ContentUnavailableView.search(text: model.trimmedQuery)
            }
        }
    }
}
