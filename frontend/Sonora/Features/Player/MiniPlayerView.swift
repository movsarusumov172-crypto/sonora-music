import SwiftUI

/// Мини-плеер: обложка, название, исполнитель, «Пауза» и «Далее».
///
/// На iOS 26.1+ он живёт в системной нижней панели (`tabViewBottomAccessory`) и получает
/// Liquid Glass от системы. На более старых iOS он висит над панелью вкладок со своим фоном.
struct MiniPlayerView: View {
    let onExpand: () -> Void

    static let expandSwipeDistance: CGFloat = 30

    @Environment(AudioPlaybackManager.self) private var playback

    var body: some View {
        if let track = playback.currentTrack {
            MiniPlayerRow(track: track, artworkSide: ArtworkSize.miniPlayer, onExpand: onExpand)
                .padding(.horizontal, Spacing.small)
                .padding(.vertical, Spacing.xSmall)
                .overlay(alignment: .bottom) {
                    ProgressLine(progress: playback.progress)
                        .padding(.horizontal, Spacing.medium)
                }
                .background(
                    .regularMaterial,
                    in: RoundedRectangle(cornerRadius: CornerRadius.large, style: .continuous)
                )
                .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
                .padding(.horizontal, Spacing.xSmall)
                .padding(.bottom, Spacing.xxSmall)
                .contentShape(Rectangle())
                .onTapGesture(perform: onExpand)
                .accessibilityAction(named: "Открыть плеер", onExpand)
                .gesture(
                    DragGesture(minimumDistance: 16).onEnded { value in
                        if value.translation.height < -Self.expandSwipeDistance {
                            onExpand()
                        }
                    }
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

/// Содержимое мини-плеера без фона: его рисует либо система, либо `MiniPlayerView`.
struct MiniPlayerRow: View {
    let track: Track
    let artworkSide: CGFloat
    let onExpand: () -> Void

    @Environment(AudioPlaybackManager.self) private var playback

    var body: some View {
        HStack(spacing: Spacing.small) {
            SwipeableTrackInfo(track: track, artworkSide: artworkSide, onSwipeUp: onExpand)

            PlayPauseButton()
            Button {
                playback.skipToNext()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.title3)
                    .frame(width: 44, height: 44)
            }
            .disabled(!playback.queue.hasNext)
            .accessibilityLabel("Следующий трек")
        }
        .foregroundStyle(.primary)
    }
}

/// Обложка и название в мини-плеере. Свайп влево — следующая песня, вправо — предыдущая,
/// как листание в Spotify и Apple Music.
private struct SwipeableTrackInfo: View {
    let track: Track
    let artworkSide: CGFloat
    /// Свайп вверх открывает плеер. Жест мини-плеера этот участок не получает: дочерний
    /// жест перехватывает касание раньше, поэтому вертикаль разбирается здесь же.
    let onSwipeUp: () -> Void

    /// Сколько нужно протянуть пальцем, чтобы песня переключилась.
    static let skipDistance: CGFloat = 60
    static let expandDistance: CGFloat = 30
    /// На таком сдвиге надпись почти прозрачна: видно, что песня уходит.
    static let fadeDistance: CGFloat = 160
    static let minimumOpacity = 0.35

    @Environment(AudioPlaybackManager.self) private var playback
    @State private var dragOffset: CGFloat = 0
    /// С какой стороны въезжает новая песня: при свайпе влево — справа.
    @State private var arrivalEdge: Edge = .trailing

    var body: some View {
        content
            .id(track.id)
            .transition(.push(from: arrivalEdge))
            .offset(x: dragOffset)
            .opacity(1 - min(abs(dragOffset) / Self.fadeDistance, 1 - Self.minimumOpacity))
            .animation(.sonoraSpring, value: track.id)
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
            .contentShape(Rectangle())
            .simultaneousGesture(swipeGesture)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Открывает плеер. Смахните, чтобы переключить песню")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: "Следующая песня") {
                if playback.queue.hasNext {
                    playback.skipToNext()
                }
            }
            .accessibilityAction(named: "Предыдущая песня") { playback.goToPreviousTrack() }
    }

    private var content: some View {
        HStack(spacing: Spacing.small) {
            ArtworkView(track: track, pointSize: artworkSide)
                .frame(width: artworkSide, height: artworkSide)
            VStack(alignment: .leading, spacing: 1) {
                Text(track.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(track.artist)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var swipeGesture: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                // Вертикальный жест — это «открыть плеер», его не перехватываем.
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                dragOffset = value.translation.width
            }
            .onEnded { value in
                switch Self.swipeDirection(of: value) {
                case .toNext:
                    arrivalEdge = .trailing
                    if playback.queue.hasNext {
                        playback.skipToNext()
                    }
                case .toPrevious:
                    arrivalEdge = .leading
                    playback.goToPreviousTrack()
                case .up:
                    onSwipeUp()
                case nil:
                    break
                }
                withAnimation(.sonoraSpring) {
                    dragOffset = 0
                }
            }
    }

    private enum SwipeDirection {
        case toNext
        case toPrevious
        case up
    }

    /// Песня переключается, если протянули достаточно далеко или смахнули быстро.
    private static func swipeDirection(of value: DragGesture.Value) -> SwipeDirection? {
        let distance = value.translation.width
        guard abs(distance) > abs(value.translation.height) else {
            return value.translation.height < -expandDistance ? .up : nil
        }
        let predicted = value.predictedEndTranslation.width
        let flickDistance = skipDistance * 2
        if distance < -skipDistance || predicted < -flickDistance {
            return .toNext
        }
        if distance > skipDistance || predicted > flickDistance {
            return .toPrevious
        }
        return nil
    }
}

/// Мини-плеер в системной нижней панели iOS 26.1+.
@available(iOS 26.1, *)
private struct MiniPlayerAccessory: View {
    let onExpand: () -> Void

    /// В свёрнутой панели (`.inline`) места меньше — обложка мельче.
    static let inlineArtworkSide: CGFloat = 28
    static let expandedArtworkSide: CGFloat = 34

    @Environment(AudioPlaybackManager.self) private var playback
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        if let track = playback.currentTrack {
            MiniPlayerRow(
                track: track,
                artworkSide: placement == .inline
                    ? Self.inlineArtworkSide
                    : Self.expandedArtworkSide,
                onExpand: onExpand
            )
            .padding(.horizontal, Spacing.small)
            .contentShape(Rectangle())
            .onTapGesture(perform: onExpand)
            .accessibilityAction(named: "Открыть плеер", onExpand)
        }
    }
}

/// Мини-плеер как системный аксессуар панели вкладок (iOS 26.1+): система сама рисует
/// стекло, сворачивает его при прокрутке и прячет, когда ничего не играет.
private struct SystemMiniPlayerModifier: ViewModifier {
    let onExpand: () -> Void

    @Environment(AudioPlaybackManager.self) private var playback

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content
                .tabBarMinimizeBehavior(.onScrollDown)
                .tabViewBottomAccessory(isEnabled: playback.currentTrack != nil) {
                    MiniPlayerAccessory(onExpand: onExpand)
                }
        } else {
            content
        }
    }
}

/// Мини-плеер над панелью вкладок для iOS до 26.1: содержимое прокручивается под ним.
private struct LegacyMiniPlayerInset: ViewModifier {
    let onExpand: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            // Здесь мини-плеер уже в системной панели (SystemMiniPlayerModifier).
            content
        } else {
            content.safeAreaInset(edge: .bottom, spacing: 0) {
                MiniPlayerView(onExpand: onExpand)
            }
        }
    }
}

extension View {
    /// Ставится на `TabView`.
    func systemMiniPlayer(onExpand: @escaping () -> Void) -> some View {
        modifier(SystemMiniPlayerModifier(onExpand: onExpand))
    }

    /// Ставится на содержимое каждой вкладки.
    func miniPlayerInset(onExpand: @escaping () -> Void) -> some View {
        modifier(LegacyMiniPlayerInset(onExpand: onExpand))
    }
}
