import SwiftUI
import UIKit

/// Полноэкранный плеер. Фон берёт цвет обложки; свайп вниз сворачивает плеер,
/// свайп обложки вбок переключает песню.
struct FullPlayerView: View {
    @Binding var isPresented: Bool

    static let dismissDistance: CGFloat = 140
    static let dismissPredictedDistance: CGFloat = 320
    /// С какого сдвига жест считается жестом: до него плеер не двигается. Этот путь
    /// вычитается из сдвига, иначе плеер прыгал бы вниз сразу на это расстояние.
    static let dragActivationDistance: CGFloat = 12
    /// Пока плеер тянут вниз, углы скругляются, а сам он чуть уменьшается — как карточка,
    /// которую снимают со стопки, а не резко отрезанный экран.
    static let draggedCornerRadius: CGFloat = 38
    static let cornerRoundingDistance: CGFloat = 60
    static let draggedMinimumScale: CGFloat = 0.94
    static let scaleDistance: CGFloat = 600
    /// Сколько протянуть обложку вбок, чтобы песня переключилась.
    static let skipDistance: CGFloat = 80
    static let skipPredictedDistance: CGFloat = 220
    static let pausedArtworkScale: CGFloat = 0.86
    static let backgroundArtworkPixels: CGFloat = AudioPlaybackManager.nowPlayingArtworkPixels
    static let defaultBackground = Color(white: 0.16)

    @Environment(AudioPlaybackManager.self) private var playback
    @Environment(\.artworkCache) private var artworkCache
    @State private var backgroundColor = FullPlayerView.defaultBackground
    @State private var dragOffset: CGFloat = 0
    @State private var artworkDragOffset: CGFloat = 0
    /// С какой стороны въезжает новая обложка: при свайпе влево — справа.
    @State private var artworkArrivalEdge: Edge = .trailing
    @State private var isShowingQueue = false
    @State private var isAddingToPlaylist = false
    @State private var isConfirmingDelete = false

    var body: some View {
        ZStack {
            background
            if let track = playback.currentTrack {
                content(for: track)
                    .trackDeletionConfirmation(track, isPresented: $isConfirmingDelete)
            }
        }
        .environment(\.colorScheme, .dark)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .scaleEffect(draggedScale, anchor: .top)
        .offset(y: dragOffset)
        .gesture(dismissGesture)
        .accessibilityAction(.escape) { isPresented = false }
        .sheet(isPresented: $isShowingQueue) {
            QueueView()
        }
        .sheet(isPresented: $isAddingToPlaylist) {
            if let track = playback.currentTrack {
                AddToPlaylistSheet(track: track)
            }
        }
        .task(id: playback.currentTrack?.id) {
            await updateBackground()
        }
        .onChange(of: playback.currentTrack == nil) { _, hasNoTrack in
            if hasNoTrack {
                isPresented = false
            }
        }
    }

    // MARK: - Фон

    private var background: some View {
        ZStack {
            backgroundColor
            LinearGradient(
                colors: [.clear, .black.opacity(0.45)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        // Скругление до ignoresSafeArea: так оно растягивается вместе с фоном на весь экран.
        // После него фон обрезался бы по безопасной зоне — сверху и снизу были бы полосы.
        .clipShape(RoundedRectangle(cornerRadius: draggedCornerRadius, style: .continuous))
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.6), value: backgroundColor)
    }

    private func updateBackground() async {
        guard let track = playback.currentTrack, let artworkCache else { return }
        let url = track.artworkURL.flatMap(URL.init(string:))
        let image = await artworkCache.image(
            for: .track(track.id),
            url: url,
            maxPixelSize: Self.backgroundArtworkPixels
        )
        guard let image else {
            backgroundColor = Self.defaultBackground
            return
        }
        let color = await Task.detached(priority: .utility) {
            ArtworkColorExtractor.backgroundColor(for: image)
        }.value
        guard !Task.isCancelled else { return }
        backgroundColor = color.map(Color.init(uiColor:)) ?? Self.defaultBackground
    }

    // MARK: - Содержимое

    private func content(for track: Track) -> some View {
        GeometryReader { geometry in
            let artworkSide = min(
                geometry.size.width - Spacing.large * 2,
                geometry.size.height * 0.45,
                ArtworkSize.playerMaximum
            )
            VStack(spacing: Spacing.large) {
                header(for: track)
                Spacer(minLength: 0)
                artwork(for: track, side: artworkSide)
                Spacer(minLength: 0)
                if let errorMessage = playback.errorMessage {
                    ErrorBanner(
                        message: errorMessage,
                        onRetry: { playback.resume() },
                        onDismiss: { playback.errorMessage = nil }
                    )
                    .padding(.horizontal, -Spacing.medium)
                }
                titleRow(for: track)
                SeekBar(progress: playback.progress) { seconds in
                    playback.seek(to: seconds)
                }
                transportControls
                secondaryControls
            }
            .padding(.horizontal, Spacing.large)
            .padding(.bottom, Spacing.medium)
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .foregroundStyle(.white)
    }

    private func header(for track: Track) -> some View {
        HStack {
            Button {
                isPresented = false
            } label: {
                Image(systemName: "chevron.down")
                    .font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Свернуть плеер")

            Spacer()
            Capsule()
                .fill(.white.opacity(0.35))
                .frame(width: 40, height: 5)
                .accessibilityHidden(true)
            Spacer()

            Menu {
                if let youtubeResult = track.youtubeSearchResult {
                    // Песни YouTube нет в медиатеке: из действий только скачивание.
                    YouTubeDownloadMenuItem(result: youtubeResult)
                } else {
                    TrackMenuItems(
                        track: track,
                        onAddToPlaylist: { isAddingToPlaylist = true },
                        onDelete: { isConfirmingDelete = true },
                        showsQueueActions: false
                    )
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Действия с треком")
        }
        .padding(.top, Spacing.xSmall)
    }

    private func artwork(for track: Track, side: CGFloat) -> some View {
        ArtworkView(track: track, pointSize: side, cornerRadius: CornerRadius.xLarge)
            .frame(width: side, height: side)
            .background {
                ArtworkGlow(
                    track: track,
                    side: side,
                    color: backgroundColor,
                    isActive: playback.isPlaying
                )
            }
            .scaleEffect(playback.isPlaying ? 1 : Self.pausedArtworkScale)
            .animation(.sonoraSpring, value: playback.isPlaying)
            .id(track.id)
            .transition(.push(from: artworkArrivalEdge))
            .offset(x: artworkDragOffset)
            .animation(.sonoraSpring, value: track.id)
            .contentShape(Rectangle())
            .simultaneousGesture(artworkSwipeGesture)
            .accessibilityAction(named: "Следующая песня") {
                if playback.queue.hasNext {
                    playback.skipToNext()
                }
            }
            .accessibilityAction(named: "Предыдущая песня") { playback.goToPreviousTrack() }
    }

    private func titleRow(for track: Track) -> some View {
        HStack(alignment: .center, spacing: Spacing.small) {
            VStack(alignment: .leading, spacing: Spacing.xxSmall) {
                Text(track.title)
                    .font(.title2.bold())
                    .lineLimit(2)
                Text(track.artist)
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            if let youtubeResult = track.youtubeSearchResult {
                YouTubeDownloadIconButton(result: youtubeResult)
            } else {
                FavoriteButton(track: track)
            }
        }
    }

    private var transportControls: some View {
        HStack(spacing: Spacing.xLarge) {
            Button {
                playback.skipToPrevious()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.title)
                    .frame(width: 56, height: 56)
            }
            .accessibilityLabel("Предыдущий трек")

            PlayPauseButton(iconFont: .system(size: 44, weight: .semibold), frameSize: 76)

            Button {
                playback.skipToNext()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.title)
                    .frame(width: 56, height: 56)
            }
            .disabled(!playback.queue.hasNext)
            .accessibilityLabel("Следующий трек")
        }
        .buttonStyle(PressableButtonStyle())
    }

    private var secondaryControls: some View {
        HStack {
            ShuffleButton(activeColor: .white, inactiveColor: .white.opacity(0.5))
            Spacer()
            RepeatButton(activeColor: .white, inactiveColor: .white.opacity(0.5))
            Spacer()
            PlaybackSpeedMenu()
            Spacer()
            SleepTimerMenu()
            Spacer()
            AirPlayButton()
                .frame(width: 44, height: 44)
            Spacer()
            Button {
                isShowingQueue = true
            } label: {
                Image(systemName: "list.bullet")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Очередь")
        }
        .foregroundStyle(.white.opacity(0.85))
    }

    private var draggedCornerRadius: CGFloat {
        Self.draggedCornerRadius * min(dragOffset / Self.cornerRoundingDistance, 1)
    }

    private var draggedScale: CGFloat {
        let shrink = (1 - Self.draggedMinimumScale) * min(dragOffset / Self.scaleDistance, 1)
        return 1 - shrink
    }

    private var dismissGesture: some Gesture {
        DragGesture(minimumDistance: Self.dragActivationDistance)
            .onChanged { value in
                // Смахивание вбок — это смена песни на обложке, плеер не сворачиваем.
                guard abs(value.translation.height) > abs(value.translation.width) else { return }
                dragOffset = max(value.translation.height - Self.dragActivationDistance, 0)
            }
            .onEnded { value in
                let shouldDismiss = dragOffset > Self.dismissDistance
                    || value.predictedEndTranslation.height > Self.dismissPredictedDistance
                if shouldDismiss {
                    isPresented = false
                }
                withAnimation(.sonoraSpring) {
                    dragOffset = 0
                }
            }
    }

    private var artworkSwipeGesture: some Gesture {
        DragGesture(minimumDistance: Self.dragActivationDistance)
            .onChanged { value in
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                artworkDragOffset = value.translation.width
            }
            .onEnded { value in
                let isHorizontal = abs(value.translation.width) > abs(value.translation.height)
                let distance = value.translation.width
                let predicted = value.predictedEndTranslation.width
                if isHorizontal && (distance < -Self.skipDistance
                    || predicted < -Self.skipPredictedDistance)
                {
                    artworkArrivalEdge = .trailing
                    if playback.queue.hasNext {
                        playback.skipToNext()
                    }
                } else if isHorizontal && (distance > Self.skipDistance
                    || predicted > Self.skipPredictedDistance)
                {
                    artworkArrivalEdge = .leading
                    playback.goToPreviousTrack()
                }
                withAnimation(.sonoraSpring) {
                    artworkDragOffset = 0
                }
            }
    }
}

/// Сердце «В избранное» с откликом и анимацией.
struct FavoriteButton: View {
    let track: Track

    @Environment(LibraryStore.self) private var library

    var body: some View {
        let isFavorite = library.isFavorite(track.id)
        Button {
            Task { await library.toggleFavorite(track) }
        } label: {
            Image(systemName: isFavorite ? "heart.fill" : "heart")
                .font(.title2)
                .symbolEffect(.bounce, value: isFavorite)
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel(isFavorite ? "Убрать из избранного" : "Добавить в избранное")
        .sensoryFeedback(.success, trigger: isFavorite)
    }
}
