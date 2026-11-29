import SwiftUI

/// Мини-плеер над нижней панелью. Нажатие или свайп вверх раскрывает полный плеер.
struct MiniPlayerView: View {
    let onExpand: () -> Void

    static let expandSwipeDistance: CGFloat = 30

    @Environment(AudioPlaybackManager.self) private var playback

    var body: some View {
        if let track = playback.currentTrack {
            content(for: track)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func content(for track: Track) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: Spacing.small) {
                ArtworkView(track: track, pointSize: ArtworkSize.miniPlayer)
                    .frame(width: ArtworkSize.miniPlayer, height: ArtworkSize.miniPlayer)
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
                .accessibilityElement(children: .combine)
                .accessibilityHint("Открывает плеер")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { onExpand() }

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
            .padding(.horizontal, Spacing.small)
            .padding(.vertical, Spacing.xSmall)

            ProgressLine(progress: playback.progress)
                .padding(.horizontal, Spacing.small)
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
        .gesture(
            DragGesture(minimumDistance: 16).onEnded { value in
                if value.translation.height < -Self.expandSwipeDistance {
                    onExpand()
                }
            }
        )
    }
}

/// Добавляет мини-плеер над нижней панелью: содержимое прокручивается под ним.
private struct MiniPlayerInset: ViewModifier {
    let onExpand: () -> Void

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            MiniPlayerView(onExpand: onExpand)
        }
    }
}

extension View {
    func miniPlayerInset(onExpand: @escaping () -> Void) -> some View {
        modifier(MiniPlayerInset(onExpand: onExpand))
    }
}
