import SwiftUI

/// Состояние уже существующей кнопки воспроизведения в строке поиска.
struct RowPlaybackIndicator: View {
    let isCurrent: Bool
    let isLoading: Bool
    let isPlaying: Bool
    let progress: PlaybackProgress

    var body: some View {
        ZStack {
            if isCurrent && !isLoading {
                Circle()
                    .stroke(Color.accentColor.opacity(0.2), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: progress.fraction)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            if isLoading {
                ProgressView()
                    .tint(Color.accentColor)
            } else {
                Image(
                    systemName: isCurrent && isPlaying ? "pause.circle.fill" : "play.circle.fill"
                )
                    .font(.system(size: 32))
                    .foregroundStyle(Color.accentColor)
            }
        }
        .frame(width: 44, height: 44)
        .accessibilityHidden(true)
    }
}
