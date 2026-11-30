import SwiftUI

/// Значок существующей кнопки воспроизведения в строке поиска.
struct RowPlaybackIndicator: View {
    let isCurrent: Bool
    let isPlaying: Bool

    var body: some View {
        Image(systemName: isCurrent && isPlaying ? "pause.circle.fill" : "play.circle.fill")
            .font(.system(size: 32))
            .foregroundStyle(Color.accentColor)
            .frame(width: 44, height: 44)
            .accessibilityHidden(true)
    }
}

/// Буферизация и положение текущей песни отображаются поверх её обложки.
struct RowArtworkPlaybackStatus: View {
    let isCurrent: Bool
    let isLoading: Bool
    let progress: PlaybackProgress

    var body: some View {
        if isCurrent || isLoading {
            ZStack {
                RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
                    .fill(.black.opacity(0.4))
                if isLoading {
                    ProgressView()
                        .tint(Color.accentColor)
                } else {
                    ZStack {
                        Circle()
                            .stroke(Color.gray.opacity(0.85), lineWidth: 3)
                        Circle()
                            .trim(from: 0, to: progress.fraction)
                            .stroke(
                                Color.accentColor,
                                style: StrokeStyle(lineWidth: 3, lineCap: .round)
                            )
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 30, height: 30)
                }
            }
            .accessibilityHidden(true)
        }
    }
}
