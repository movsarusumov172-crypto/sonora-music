import SwiftUI

/// Подборки YouTube на главной.
///
/// Порядок задаёт профиль прослушиваний: подборка, из которой слушали чаще, стоит
/// выше. Пустые подборки (сервер не отдал песен) на главную не попадают.
struct DiscoverShelvesView: View {
    @Environment(DiscoverStore.self) private var discover
    @Environment(ListeningProfileStore.self) private var profile
    /// Открытая песня. Плеер показывается отсюда, а не из плитки: если подборка
    /// обновится и плитка исчезнет, открытый плеер не закроется.
    @State private var openedSong: OpenedYouTubeSong?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.large) {
            ForEach(rankedCategories) { category in
                if let items = discover.items[category.id], !items.isEmpty {
                    DiscoverShelf(category: category, items: items) { song in
                        openedSong = OpenedYouTubeSong(result: song, queue: items)
                    }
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
}

/// Подборка на главной: четыре песни сеткой 2×2 и кнопка «Ещё» с полным списком.
struct DiscoverShelf: View {
    let category: DiscoverCategory
    let items: [SearchResult]
    let onOpen: (SearchResult) -> Void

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
                    DiscoverSongTile(result: item, categoryID: category.id) {
                        onOpen(item)
                    }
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
    let onOpen: () -> Void

    @Environment(ListeningProfileStore.self) private var profile

    var body: some View {
        Button(action: openPlayer) {
            VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                ArtworkView(
                    searchResult: result,
                    pointSize: ArtworkSize.shelf,
                    cornerRadius: CornerRadius.medium
                )
                .frame(maxWidth: .infinity)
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
        .accessibilityHint("Слушать во встроенном плеере YouTube")
        .contextMenu {
            YouTubeResultMenuItems(result: result, onListen: openPlayer)
        }
    }

    private func openPlayer() {
        profile.recordYouTubePlay(result, categoryID: categoryID)
        onOpen()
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
