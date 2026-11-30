import SwiftUI

/// Подсветка за обложкой, как LED-лента за монитором: цвет берётся из самой картинки.
///
/// Три слоя из `GlowLevels`:
/// - дыхание — яркость по тому, насколько сейчас громче обычного для этой песни;
/// - удары баса — короткие вспышки;
/// - «комбо» на мощных местах — свечение раздувается, и по краям расходятся волны света.
///   Есть только у скачанных песен: по их карте свет заранее подводится к мощному месту.
///
/// На паузе и с «Уменьшением движения» подсветка горит ровно и слабо.
struct ArtworkGlow: View {
    let track: Track
    let side: CGFloat
    /// Основной цвет обложки — им светятся волны.
    let color: Color
    let isActive: Bool

    @Environment(AudioPlaybackManager.self) private var playback

    static let restingOpacity = 0.3
    static let breathingOpacity = 0.3
    static let beatOpacity = 0.35
    /// Насколько свечение выходит за края обложки: в покое и прибавки от каждого слоя.
    static let restingSpread: CGFloat = 1.03
    static let breathingSpread: CGFloat = 0.05
    static let beatSpread: CGFloat = 0.05
    static let comboSpread: CGFloat = 0.09
    static let blurRadius: CGFloat = 36
    /// Высветление делает цвета похожими на свет лампы, а не на тень.
    static let brightness = 0.18
    static let saturation = 1.5

    /// Волны «комбо»: сколько одновременно, за сколько секунд волна уходит и как далеко.
    static let rippleCount = 2
    static let rippleSeconds = 1.6
    static let rippleReach: CGFloat = 0.38
    static let rippleOpacity = 0.7
    static let rippleLineWidth: CGFloat = 5
    static let rippleBlur: CGFloat = 7
    static let frameInterval: TimeInterval = 1.0 / 30

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isAnimating = isActive && !reduceMotion
        TimelineView(.animation(minimumInterval: Self.frameInterval, paused: !isAnimating)) {
            context in
            let levels = isAnimating ? playback.currentGlowLevels() : .silent
            ZStack {
                ripples(intensity: CGFloat(levels.intensity), date: context.date)
                glow
                    .scaleEffect(spread(levels))
                    .opacity(brightness(levels))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var glow: some View {
        ArtworkView(track: track, pointSize: side, cornerRadius: CornerRadius.xLarge)
            .frame(width: side, height: side)
            .saturation(Self.saturation)
            .brightness(Self.brightness)
            // Без drawingGroup: он обрезал бы свечение по краям обложки.
            .blur(radius: Self.blurRadius)
    }

    /// Волны света от краёв обложки. Видны только на «комбо» и растут вместе с ним.
    @ViewBuilder
    private func ripples(intensity: CGFloat, date: Date) -> some View {
        if intensity > 0.01 {
            let time = date.timeIntervalSinceReferenceDate
            ForEach(0..<Self.rippleCount, id: \.self) { index in
                let phase = (time / Self.rippleSeconds + Double(index) / Double(Self.rippleCount))
                    .truncatingRemainder(dividingBy: 1)
                RoundedRectangle(cornerRadius: CornerRadius.xLarge, style: .continuous)
                    .stroke(color, lineWidth: Self.rippleLineWidth)
                    .brightness(Self.brightness)
                    .frame(width: side, height: side)
                    .scaleEffect(1 + Self.rippleReach * CGFloat(phase))
                    .opacity(Self.rippleOpacity * intensity * (1 - phase))
                    .blur(radius: Self.rippleBlur)
            }
        }
    }

    private func spread(_ levels: GlowLevels) -> CGFloat {
        Self.restingSpread
            + Self.breathingSpread * CGFloat(levels.energy)
            + Self.beatSpread * CGFloat(levels.beat)
            + Self.comboSpread * CGFloat(levels.intensity)
    }

    private func brightness(_ levels: GlowLevels) -> Double {
        let value = Self.restingOpacity
            + Self.breathingOpacity * Double(levels.energy)
            + Self.beatOpacity * Double(levels.beat)
        return min(value, 1)
    }
}
