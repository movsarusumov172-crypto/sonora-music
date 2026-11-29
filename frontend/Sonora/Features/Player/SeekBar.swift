import SwiftUI

/// Шкала перемотки полноэкранного плеера: текущее и оставшееся время.
///
/// Во время перетаскивания показывает выбранную позицию, а перематывает только при
/// отпускании, чтобы не дёргать поток на каждом движении пальца.
struct SeekBar: View {
    let progress: PlaybackProgress
    let onSeek: (Double) -> Void

    static let idleBarHeight: CGFloat = 6
    static let draggingBarHeight: CGFloat = 10
    static let touchAreaHeight: CGFloat = 28

    @State private var dragFraction: Double?

    var body: some View {
        VStack(spacing: Spacing.xSmall) {
            GeometryReader { geometry in
                bar(width: geometry.size.width)
            }
            .frame(height: Self.touchAreaHeight)

            HStack {
                Text(PlaybackTimeFormatter.string(from: displayedSeconds))
                Spacer()
                Text(
                    PlaybackTimeFormatter.remainingString(
                        elapsed: displayedSeconds,
                        duration: progress.durationSeconds
                    )
                )
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.white.opacity(0.7))
        }
        .animation(.easeOut(duration: 0.15), value: dragFraction == nil)
        .sensoryFeedback(.selection, trigger: dragFraction == nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Позиция воспроизведения")
        .accessibilityValue(accessibilityValue)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                onSeek(progress.elapsedSeconds + AudioPlaybackManager.seekStepSeconds)
            case .decrement:
                onSeek(progress.elapsedSeconds - AudioPlaybackManager.seekStepSeconds)
            @unknown default:
                break
            }
        }
    }

    private var displayedFraction: Double {
        dragFraction ?? progress.fraction
    }

    private var displayedSeconds: Double {
        displayedFraction * progress.durationSeconds
    }

    private var accessibilityValue: String {
        let elapsed = PlaybackTimeFormatter.string(from: displayedSeconds)
        let duration = PlaybackTimeFormatter.string(from: progress.durationSeconds)
        return "\(elapsed) из \(duration)"
    }

    private func bar(width: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            Capsule()
                .fill(.white.opacity(0.25))
            Capsule()
                .fill(.white)
                .frame(width: width * displayedFraction)
        }
        .frame(height: dragFraction == nil ? Self.idleBarHeight : Self.draggingBarHeight)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    dragFraction = Self.fraction(at: value.location.x, width: width)
                }
                .onEnded { value in
                    let fraction = Self.fraction(at: value.location.x, width: width)
                    dragFraction = nil
                    onSeek(fraction * progress.durationSeconds)
                }
        )
    }

    private static func fraction(at x: CGFloat, width: CGFloat) -> Double {
        guard width > 0 else { return 0 }
        return Double(min(max(x / width, 0), 1))
    }
}
