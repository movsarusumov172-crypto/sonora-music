import SwiftUI
import UIKit

private struct ArtworkCacheEnvironmentKey: EnvironmentKey {
    static let defaultValue: ArtworkCache? = nil
}

extension EnvironmentValues {
    var artworkCache: ArtworkCache? {
        get { self[ArtworkCacheEnvironmentKey.self] }
        set { self[ArtworkCacheEnvironmentKey.self] = newValue }
    }
}

/// Квадратная обложка с заглушкой, пока изображение грузится или его нет.
///
/// Размер задаёт родитель через `frame`; `pointSize` нужен только для декодирования
/// изображения в подходящем разрешении.
struct ArtworkView: View {
    let key: ArtworkKey?
    let urlString: String?
    let pointSize: CGFloat
    var cornerRadius: CGFloat = CornerRadius.small

    @Environment(\.artworkCache) private var cache
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .background(.quaternary)
            .overlay {
                if let image = image ?? memoryCachedImage {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .transition(.opacity)
                } else {
                    Image(systemName: "music.note")
                        .font(.system(size: max(pointSize * 0.3, 12), weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .accessibilityHidden(true)
            .task(id: loadID) {
                await loadImage()
            }
    }

    /// Обложка из памяти — сразу, в том же кадре, без мигания заглушки.
    private var memoryCachedImage: UIImage? {
        guard let cache, let key else { return nil }
        return cache.cachedImage(for: key, maxPixelSize: pointSize * displayScale)
    }

    private var loadID: String {
        "\(key?.fileName ?? "-")|\(urlString ?? "-")"
    }

    private func loadImage() async {
        guard let cache, let key else {
            image = nil
            return
        }
        let url = urlString.flatMap(URL.init(string:))
        let loaded = await cache.image(for: key, url: url, maxPixelSize: pointSize * displayScale)
        guard !Task.isCancelled else { return }
        withAnimation(.easeOut(duration: 0.2)) {
            image = loaded
        }
    }
}

extension ArtworkView {
    init(track: Track, pointSize: CGFloat, cornerRadius: CGFloat = CornerRadius.small) {
        let youtubeArtwork: String?
        if track.source == "youtube", let id = track.sourceID, YouTubeVideoID.isValid(id) {
            youtubeArtwork = "https://i.ytimg.com/vi/\(id)/hqdefault.jpg"
        } else {
            youtubeArtwork = nil
        }
        self.init(
            key: .track(track.id),
            urlString: track.artworkURL ?? youtubeArtwork,
            pointSize: pointSize,
            cornerRadius: cornerRadius
        )
    }

    init(playlist: Playlist, pointSize: CGFloat, cornerRadius: CGFloat = CornerRadius.medium) {
        self.init(
            key: .playlist(playlist.id),
            urlString: playlist.artworkURL,
            pointSize: pointSize,
            cornerRadius: cornerRadius
        )
    }

    init(
        searchResult: SearchResult,
        pointSize: CGFloat,
        cornerRadius: CGFloat = CornerRadius.small
    ) {
        let key = searchResult.trackID.map { ArtworkKey.track($0) }
            ?? ArtworkKey.searchResult(searchResult.id)
        self.init(
            key: key,
            urlString: searchResult.artworkURL,
            pointSize: pointSize,
            cornerRadius: cornerRadius
        )
    }
}
