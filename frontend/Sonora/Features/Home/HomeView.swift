import SwiftUI

/// Главная: продолжить прослушивание, полки из истории и медиатеки, рекомендации, плейлисты.
struct HomeView: View {
    let onOpenSettings: () -> Void

    @Environment(SettingsStore.self) private var settings
    @Environment(LibraryStore.self) private var library
    @Environment(ListeningHistoryStore.self) private var history
    @Environment(HomeViewModel.self) private var home
    @Environment(DiscoverStore.self) private var discover
    @Environment(PersonalRecommendations.self) private var personalRecommendations
    @Environment(YouTubeQuickSearchModel.self) private var quickSearch
    @Environment(AudioPlaybackManager.self) private var playback
    @Environment(\.appDependencies) private var dependencies
    @State private var isQuickSearchPresented = false

    var body: some View {
        NavigationStack {
            Group {
                if settings.isConfigured {
                    content
                } else {
                    notConfiguredView
                }
            }
            .navigationTitle("Главная")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        quickSearch.reset()
                        isQuickSearchPresented = true
                    } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .accessibilityLabel("Поиск на YouTube")
                }
            }
        }
        .sheet(isPresented: $isQuickSearchPresented) {
            YouTubeQuickSearchSheet()
        }
    }

    private var content: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Spacing.large) {
                if case .failed(let message) = library.loadState {
                    ErrorBanner(message: message, onRetry: refresh)
                }
                if playback.currentTrack != nil && !playback.isPlaying {
                    ContinueListeningCard()
                }
                // Подборки YouTube: порядок задаёт профиль прослушиваний.
                DiscoverShelvesView()
                shelf("Недавно прослушанные", tracks: history.recentTracks)
                shelf("Любимые песни", tracks: library.favoriteTracks)
                shelf("Недавно добавленные", tracks: library.recentlyAdded)
                shelf("Часто слушаете", tracks: history.frequentTracks)
                shelf("Для вас", tracks: home.recommendations)
                if !library.playlists.isEmpty {
                    PlaylistShelf(playlists: library.playlists)
                }
                sectionErrors
                if library.loadState == .loaded && library.tracks.isEmpty {
                    emptyLibraryView
                }
            }
            .padding(.vertical, Spacing.medium)
        }
        .refreshable {
            await dependencies?.refreshAll()
        }
        .task {
            await history.refreshIfStale()
        }
        .overlay {
            if library.loadState == .loading && library.tracks.isEmpty {
                ProgressView("Загружаем медиатеку")
            }
        }
    }

    @ViewBuilder
    private func shelf(_ title: String, tracks: [Track]) -> some View {
        if !tracks.isEmpty {
            TrackShelf(title: title, tracks: tracks)
        }
    }

    /// Ошибки второстепенных секций — без баннера на весь экран, но и не молча.
    @ViewBuilder
    private var sectionErrors: some View {
        let messages = [
            history.errorMessage,
            home.recommendationsError,
            discover.errorMessage,
            personalRecommendations.errorMessage,
            personalRecommendations.discoveryError
        ]
        .compactMap { $0 }
        if !messages.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                ForEach(messages, id: \.self) { message in
                    Label(message, systemImage: "exclamationmark.circle")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, Spacing.medium)
        }
    }

    private var emptyLibraryView: some View {
        ContentUnavailableView(
            "Медиатека пуста",
            systemImage: "music.note.list",
            description: Text(
                "Найдите музыку во вкладке «Поиск» или загрузите свои файлы в «Медиатеке»."
            )
        )
    }

    private var notConfiguredView: some View {
        ContentUnavailableView {
            Label("Сервер не подключён", systemImage: "server.rack")
        } description: {
            Text("Укажите адрес VPS и токен доступа в настройках.")
        } actions: {
            Button("Открыть настройки", action: onOpenSettings)
                .buttonStyle(.borderedProminent)
        }
    }

    private func refresh() {
        Task { await dependencies?.refreshAll() }
    }
}

/// Карточка «Продолжить прослушивание»: трек на паузе с сохранённой позиции.
private struct ContinueListeningCard: View {
    static let artworkSide: CGFloat = 72

    @Environment(AudioPlaybackManager.self) private var playback

    var body: some View {
        if let track = playback.currentTrack {
            Button {
                playback.resume()
            } label: {
                card(for: track)
            }
            .buttonStyle(PressableButtonStyle())
            .padding(.horizontal, Spacing.medium)
            .accessibilityLabel("Продолжить: \(track.title), \(track.artist)")
        }
    }

    private func card(for track: Track) -> some View {
        HStack(spacing: Spacing.small) {
            ArtworkView(
                track: track,
                pointSize: Self.artworkSide,
                cornerRadius: CornerRadius.medium
            )
            .frame(width: Self.artworkSide, height: Self.artworkSide)
            VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                Text("Продолжить прослушивание")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(track.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(track.artist)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                ProgressLine(progress: playback.progress)
                    .padding(.top, Spacing.xxSmall)
            }
            Image(systemName: "play.circle.fill")
                .font(.largeTitle)
                .foregroundStyle(Color.accentColor)
        }
        .padding(Spacing.small)
        .background(
            HierarchicalShapeStyle.quaternary.opacity(0.5),
            in: RoundedRectangle(cornerRadius: CornerRadius.large)
        )
    }
}
