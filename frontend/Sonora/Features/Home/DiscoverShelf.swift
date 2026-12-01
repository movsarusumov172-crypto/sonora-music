import SwiftUI

/// Подборки YouTube на главной.
///
/// Порядок задаёт профиль прослушиваний: подборка, из которой слушали чаще, стоит
/// выше. Пустые подборки (сервер не отдал песен) на главную не попадают.
struct DiscoverShelvesView: View {
    @Environment(DiscoverStore.self) private var discover
    @Environment(PersonalRecommendations.self) private var personal
    @Environment(ListeningProfileStore.self) private var profile
    @Environment(AudioPlaybackManager.self) private var playback
    /// Видео, открытое на просмотр. Показывается отсюда, а не из плитки: если подборка
    /// обновится и плитка исчезнет, открытое видео не закроется.
    @State private var openedSong: OpenedYouTubeSong?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.large) {
            if !personal.discoveryItems.isEmpty {
                DiscoverShelf(
                    category: DiscoverCategory(
                        id: "discovery", title: "Новые исполнители для вас",
                        language: .ru, mood: "personal"
                    ),
                    items: personal.discoveryItems,
                    onListen: { song in listen(song, in: personal.discoveryItems) },
                    onWatch: { song in
                        openedSong = OpenedYouTubeSong(result: song, queue: personal.discoveryItems)
                    }
                )
            }
            if !personal.items.isEmpty {
                DiscoverShelf(
                    category: DiscoverCategory(
                        id: "personal", title: "На основе прослушанного",
                        language: .ru, mood: "personal"
                    ),
                    items: personal.items,
                    onListen: { song in listen(song, in: personal.items) },
                    onWatch: { song in
                        openedSong = OpenedYouTubeSong(result: song, queue: personal.items)
                    }
                )
            } else if personal.isLoading {
                ProgressView("Подбираем музыку")
                    .padding(.horizontal, Spacing.medium)
            }
            ForEach(rankedCategories) { category in
                if let items = discover.items[category.id], !items.isEmpty {
                    DiscoverShelf(
                        category: category,
                        items: items,
                        onListen: { song in listen(song, in: items) },
                        onWatch: { song in
                            openedSong = OpenedYouTubeSong(result: song, queue: items)
                        }
                    )
                }
            }
        }
        .fullScreenCover(item: $openedSong) { song in
            YouTubePlayerSheet(result: song.result, in: song.queue)
        }
    }

    private var rankedCategories: [DiscoverCategory] {
        discover.rankedCategories(using: profile.profile)
    }

    /// Песня играет в нашем плеере звуком с сервера; остальные песни подборки — в очереди.
    private func listen(_ song: SearchResult, in items: [SearchResult]) {
        // Плеер не открываем: песня играет, а на её обложке видно загрузку и ход песни.
        // Полный плеер открывается из мини-плеера.
        if !YouTubeListeningAction.play(song, in: items, playback: playback) {
            openedSong = OpenedYouTubeSong(result: song, queue: items)
        }
    }
}

/// Подборка на главной: четыре песни сеткой 2×2 и кнопка «Ещё» с полным списком.
struct DiscoverShelf: View {
    let category: DiscoverCategory
    let items: [SearchResult]
    let onListen: (SearchResult) -> Void
    let onWatch: (SearchResult) -> Void

    /// Сколько песен показываем в сетке на главной.
    static let tileCount = 4

    private let columns = [
        GridItem(.flexible(), spacing: Spacing.small),
        GridItem(.flexible(), spacing: Spacing.small)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.small) {
            SectionHeader(category.title, actionTitle: "Ещё") {
                DiscoverCategoryView(category: category, items: items)
            }
            LazyVGrid(columns: columns, spacing: Spacing.small) {
                ForEach(Array(items.prefix(Self.tileCount))) { item in
                    DiscoverSongTile(
                        result: item,
                        categoryID: category.id,
                        onListen: { onListen(item) },
                        onWatch: { onWatch(item) }
                    )
                }
            }
            .padding(.horizontal, Spacing.medium)
        }
    }
}

/// Плитка песни в подборке: обложка, название и исполнитель.
struct DiscoverSongTile: View {
    let result: SearchResult
    let categoryID: String
    let onListen: () -> Void
    let onWatch: () -> Void

    static let ringDiameter: CGFloat = 64

    @Environment(ListeningProfileStore.self) private var profile
    @Environment(AudioPlaybackManager.self) private var playback

    var body: some View {
        Button(action: listen) {
            VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                ArtworkView(
                    searchResult: result,
                    pointSize: ArtworkSize.shelf,
                    cornerRadius: CornerRadius.medium
                )
                .frame(maxWidth: .infinity)
                .overlay {
                    RowArtworkPlaybackStatus(
                        isCurrent: isCurrent,
                        isLoading: isCurrent && playback.isBuffering,
                        cornerRadius: CornerRadius.medium,
                        ringDiameter: Self.ringDiameter
                    )
                }
                .overlay(alignment: .topTrailing) {
                    YouTubeDownloadBadge(result: result)
                        .padding(Spacing.xxSmall)
                }
                Text(result.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(result.artist)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityLabel("\(result.title), \(result.artist)")
        .accessibilityHint("Слушать звук без видео")
        .contextMenu {
            YouTubeResultMenuItems(result: result, onListen: listen, onWatchVideo: watch)
        }
    }

    /// Играет эта же песня: из YouTube звуком с сервера или уже скачанная в медиатеку.
    /// У звука с сервера свой источник (`youtube_stream`), поэтому сверяем и его.
    private var isCurrent: Bool {
        guard let current = playback.currentTrack, current.sourceID == result.sourceID else {
            return false
        }
        return current.source == result.source
            || (current.isRemoteYouTube && result.source == "youtube")
    }

    private func listen() {
        if isCurrent {
            playback.togglePlayPause()
            return
        }
        profile.recordYouTubePlay(result, categoryID: categoryID)
        onListen()
    }

    private func watch() {
        profile.recordYouTubePlay(result, categoryID: categoryID)
        onWatch()
    }
}

/// Песня YouTube, открытая из подборки, и её подборка — чтобы в плеере можно было листать.
struct OpenedYouTubeSong: Identifiable {
    let id = UUID()
    let result: SearchResult
    let queue: [SearchResult]
}

/// Полный список подборки: те же песни, что и в сетке, но без обрезки.
struct DiscoverCategoryView: View {
    let category: DiscoverCategory
    let items: [SearchResult]

    var body: some View {
        List {
            ForEach(items) { item in
                SearchResultRow(result: item, categoryID: category.id, queue: items)
            }
        }
        .listStyle(.plain)
        .navigationTitle(category.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Компактная карточка подборки для ленты в «Поиске»: четыре обложки и название.
struct DiscoverMiniCard: View {
    let category: DiscoverCategory
    let items: [SearchResult]

    static let coverSize: CGFloat = 72

    private var columns: [GridItem] {
        [
            GridItem(.fixed(Self.coverSize), spacing: Spacing.xxSmall),
            GridItem(.fixed(Self.coverSize), spacing: Spacing.xxSmall)
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xxSmall) {
            LazyVGrid(columns: columns, spacing: Spacing.xxSmall) {
                ForEach(Array(items.prefix(4))) { item in
                    ArtworkView(
                        searchResult: item,
                        pointSize: Self.coverSize,
                        cornerRadius: CornerRadius.small
                    )
                }
            }
            Text(category.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .frame(width: Self.coverSize * 2 + Spacing.xxSmall, alignment: .leading)
    }
}
