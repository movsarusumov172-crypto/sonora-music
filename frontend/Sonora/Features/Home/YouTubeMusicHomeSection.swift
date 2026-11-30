import SwiftUI

/// Главная из аккаунта YouTube Music: полки песен сеткой и миксы лентой.
///
/// Порядок и названия полок — как их отдаёт YouTube Music, без перестановок.
struct YouTubeMusicHomeSection: View {
    @Environment(YouTubeMusicHomeStore.self) private var store
    @Environment(AudioPlaybackManager.self) private var playback
    @Environment(\.expandPlayer) private var expandPlayer
    /// Видео, открытое на просмотр: показывается отсюда, чтобы не закрылось при обновлении.
    @State private var openedSong: OpenedYouTubeSong?
    /// Микс, открытый списком песен.
    @State private var openedMix: OpenedMix?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.large) {
            if let message = store.errorMessage {
                ErrorBanner(
                    message: message,
                    onRetry: { Task { await store.load(refresh: true) } },
                    onDismiss: { store.dismissError() }
                )
                .padding(.horizontal, Spacing.medium)
            }
            if store.shelves.isEmpty && store.isLoading {
                ProgressView("Загружаем YouTube Music")
                    .frame(maxWidth: .infinity)
                    .padding(.top, Spacing.xLarge)
            }
            ForEach(store.shelves) { shelf in
                shelfView(shelf)
            }
        }
        .fullScreenCover(item: $openedSong) { song in
            YouTubePlayerSheet(result: song.result, in: song.queue)
        }
        .navigationDestination(item: $openedMix) { mix in
            DiscoverCategoryView(category: mix.category, items: mix.songs)
        }
    }

    @ViewBuilder
    private func shelfView(_ shelf: YouTubeMusicShelf) -> some View {
        VStack(alignment: .leading, spacing: Spacing.small) {
            if !shelf.songs.isEmpty {
                DiscoverShelf(
                    category: Self.category(id: shelf.id, title: shelf.title),
                    items: shelf.songs,
                    onListen: { song in listen(song, in: shelf.songs) },
                    onWatch: { song in
                        openedSong = OpenedYouTubeSong(result: song, queue: shelf.songs)
                    }
                )
            }
            if !shelf.playlists.isEmpty {
                MixRow(
                    title: shelf.songs.isEmpty ? shelf.title : nil,
                    cards: shelf.playlists,
                    loadingID: store.loadingPlaylistID,
                    onPlay: { card in Task { await playMix(card, shuffled: false) } },
                    onShuffle: { card in Task { await playMix(card, shuffled: true) } },
                    onShowSongs: { card in Task { await showSongs(of: card) } }
                )
            }
        }
    }

    /// Песня играет в нашем плеере звуком с сервера; остальные песни полки — в очереди.
    private func listen(_ song: SearchResult, in songs: [SearchResult]) {
        if YouTubeListeningAction.play(song, in: songs, playback: playback) {
            expandPlayer()
        } else {
            openedSong = OpenedYouTubeSong(result: song, queue: songs)
        }
    }

    private func playMix(_ card: YouTubeMusicPlaylistCard, shuffled: Bool) async {
        guard let songs = await store.songs(of: card) else { return }
        if shuffled {
            playback.shufflePlay(YouTubeListening.tracks(for: songs))
            expandPlayer()
        } else if let first = songs.first {
            listen(first, in: songs)
        }
    }

    private func showSongs(of card: YouTubeMusicPlaylistCard) async {
        guard let songs = await store.songs(of: card) else { return }
        openedMix = OpenedMix(
            category: Self.category(id: card.playlistID, title: card.title),
            songs: songs
        )
    }

    /// Полки YouTube Music показываются теми же плитками, что подборки.
    /// Идентификатор с приставкой, чтобы профиль прослушиваний не путал их с подборками.
    private static func category(id: String, title: String) -> DiscoverCategory {
        DiscoverCategory(id: "ytmusic-\(id)", title: title, language: .ru, mood: "ytmusic")
    }
}

/// Микс, открытый списком песен.
private struct OpenedMix: Hashable {
    let category: DiscoverCategory
    let songs: [SearchResult]
}

/// Лента миксов и плейлистов: нажатие — играет весь микс, долгое нажатие — ещё действия.
private struct MixRow: View {
    let title: String?
    let cards: [YouTubeMusicPlaylistCard]
    let loadingID: String?
    let onPlay: (YouTubeMusicPlaylistCard) -> Void
    let onShuffle: (YouTubeMusicPlaylistCard) -> Void
    let onShowSongs: (YouTubeMusicPlaylistCard) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.small) {
            if let title {
                Text(title)
                    .font(.title3.bold())
                    .padding(.horizontal, Spacing.medium)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: Spacing.small) {
                    ForEach(cards) { card in
                        MixCard(card: card, isLoading: loadingID == card.playlistID) {
                            onPlay(card)
                        }
                        .contextMenu {
                            Button("Слушать", systemImage: "play.fill") { onPlay(card) }
                            Button("Перемешать", systemImage: "shuffle") { onShuffle(card) }
                            Button("Показать песни", systemImage: "list.bullet") {
                                onShowSongs(card)
                            }
                        }
                    }
                }
                .padding(.horizontal, Spacing.medium)
            }
        }
    }
}

/// Карточка микса: квадратная обложка, название и пара строк описания.
private struct MixCard: View {
    let card: YouTubeMusicPlaylistCard
    let isLoading: Bool
    let onPlay: () -> Void

    static let side: CGFloat = 148

    var body: some View {
        Button(action: onPlay) {
            VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                ArtworkView(
                    key: .searchResult("ytmusic-playlist:\(card.playlistID)"),
                    urlString: card.artworkURL,
                    pointSize: Self.side,
                    cornerRadius: CornerRadius.medium
                )
                .frame(width: Self.side, height: Self.side)
                .overlay {
                    if isLoading {
                        ProgressView()
                            .padding(Spacing.small)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                }
                Text(card.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                if let subtitle = card.subtitle {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(width: Self.side, alignment: .leading)
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(isLoading)
        .accessibilityLabel(card.title)
        .accessibilityHint("Слушать весь микс")
    }
}
