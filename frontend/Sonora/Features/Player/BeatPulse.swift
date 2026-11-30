import SwiftUI

/// Обложка слегка увеличивается в такт громкости играющей музыки.
///
/// Уровень читается каждый кадр из `AudioLevelMeter`, без анимаций SwiftUI: так пульс
/// совпадает с ударами, а не догоняет их. С «Уменьшением движения» обложка стоит.
struct BeatPulse: ViewModifier {
    let meter: AudioLevelMeter
    let isActive: Bool

    /// Насколько обложка вырастает на самом громком месте.
    static let maximumGrowth: CGFloat = 0.05
    /// Громкость (среднеквадратичная), на которой пульс достигает максимума.
    static let loudLevel: Float = 0.3
    /// Тише этого обложка не двигается: тихий фон и паузы между песнями.
    static let quietLevel: Float = 0.04
    static let frameInterval: TimeInterval = 1.0 / 30

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let isPulsing = isActive && !reduceMotion
        TimelineView(.animation(minimumInterval: Self.frameInterval, paused: !isPulsing)) { _ in
            content.scaleEffect(isPulsing ? 1 + growth : 1)
        }
    }

    private var growth: CGFloat {
        let level = meter.level
        guard level > Self.quietLevel else { return 0 }
        let strength = min((level - Self.quietLevel) / (Self.loudLevel - Self.quietLevel), 1)
        return CGFloat(strength) * Self.maximumGrowth
    }
}
