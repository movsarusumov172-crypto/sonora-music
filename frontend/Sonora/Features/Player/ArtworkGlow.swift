import SwiftUI

/// Подсветка за обложкой, как LED-лента за монитором: цвет берётся из самой картинки,
/// а яркость и размах плавно дышат под громкость музыки.
///
/// Это размытая и высветленная копия обложки под ней. Уровень читается каждый кадр
/// из `AudioLevelMeter` (он уже сглажен). На паузе и с «Уменьшением движения» подсветка
/// горит ровно и слабо.
struct ArtworkGlow: View {
    let track: Track
    let side: CGFloat
    let meter: AudioLevelMeter
    let isActive: Bool

    /// Сглаженная громкость, на которой подсветка горит в полную силу.
    static let loudLevel: Float = 0.22
    /// Тише этого подсветка остаётся на ровном минимуме: тихие места и паузы.
    static let quietLevel: Float = 0.03
    static let restingOpacity = 0.35
    static let fullOpacity = 0.85
    /// Насколько свечение выходит за края обложки в покое и на громком месте.
    static let restingSpread: CGFloat = 1.04
    static let fullSpread: CGFloat = 1.16
    static let blurRadius: CGFloat = 36
    /// Высветление делает цвета похожими на свет лампы, а не на тень.
    static let brightness = 0.18
    static let saturation = 1.5
    static let frameInterval: TimeInterval = 1.0 / 30

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isBreathing = isActive && !reduceMotion
        TimelineView(.animation(minimumInterval: Self.frameInterval, paused: !isBreathing)) { _ in
            let strength = isBreathing ? currentStrength : 0
            glow
                .scaleEffect(Self.restingSpread + (Self.fullSpread - Self.restingSpread) * strength)
                .opacity(Self.restingOpacity + (Self.fullOpacity - Self.restingOpacity) * strength)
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

    private var currentStrength: CGFloat {
        let level = meter.level
        guard level > Self.quietLevel else { return 0 }
        let fraction = (level - Self.quietLevel) / (Self.loudLevel - Self.quietLevel)
        return CGFloat(min(fraction, 1))
    }
}
