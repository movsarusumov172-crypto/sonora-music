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

/// Буферизация и положение текущей песни отображаются поверх её обложки: обложка
/// затемняется, пока звук грузится — крутилка, потом тёмно-фиолетовое кольцо и яркий
/// фирменный цвет поверх, который идёт вслед за песней.
///
/// Положение песни читается здесь, а не передаётся снаружи: тогда каждую долю секунды
/// перерисовывается только обложка играющей песни, а не весь список.
struct RowArtworkPlaybackStatus: View {
    let isCurrent: Bool
    let isLoading: Bool
    var cornerRadius: CGFloat = CornerRadius.small
    var ringDiameter: CGFloat = 30

    /// Толщина кольца растёт вместе с ним: на большой плитке тонкое кольцо теряется.
    static let lineWidthRatio: CGFloat = 0.1
    static let dimmingOpacity = 0.45
    /// «Тень» фирменного цвета: видно, сколько песни осталось.
    static let trackOpacity = 0.3

    @Environment(AudioPlaybackManager.self) private var playback

    var body: some View {
        if isCurrent || isLoading {
            ZStack {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.black.opacity(Self.dimmingOpacity))
                if isLoading {
                    ProgressView()
                        .tint(Color.accentColor)
                        .controlSize(ringDiameter > 40 ? .large : .regular)
                } else {
                    progressRing
                }
            }
            .accessibilityHidden(true)
        }
    }

    private var progressRing: some View {
        let lineWidth = max(3, ringDiameter * Self.lineWidthRatio)
        return ZStack {
            Circle()
                .stroke(Color.accentColor.opacity(Self.trackOpacity), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: playback.progress.fraction)
                .stroke(
                    Color.accentColor,
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
        }
        .frame(width: ringDiameter, height: ringDiameter)
    }
}
