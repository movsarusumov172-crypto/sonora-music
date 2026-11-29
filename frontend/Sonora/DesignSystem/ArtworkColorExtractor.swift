import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit

/// Цвет фона полноэкранного плеера из обложки текущего трека.
enum ArtworkColorExtractor {
    /// Фон должен оставаться тёмным, чтобы белый текст читался, и не «кислотным».
    static let maximumSaturation: CGFloat = 0.7
    static let brightnessRange: ClosedRange<CGFloat> = 0.2...0.42

    private static let context = CIContext(options: [.workingColorSpace: NSNull()])

    /// Средний цвет обложки, приглушённый до читаемого фона. Считать вне главного потока.
    static func backgroundColor(for image: UIImage) -> UIColor? {
        guard let input = CIImage(image: image) else { return nil }
        let filter = CIFilter.areaAverage()
        filter.inputImage = input
        filter.extent = input.extent
        guard let output = filter.outputImage else { return nil }

        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(
            output,
            toBitmap: &pixel,
            rowBytes: 4,
            bounds: output.extent,
            format: .RGBA8,
            colorSpace: nil
        )
        let average = UIColor(
            red: CGFloat(pixel[0]) / 255,
            green: CGFloat(pixel[1]) / 255,
            blue: CGFloat(pixel[2]) / 255,
            alpha: 1
        )
        return toned(average)
    }

    static func toned(_ color: UIColor) -> UIColor {
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 0
        color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        let clampedBrightness = min(
            max(brightness, brightnessRange.lowerBound),
            brightnessRange.upperBound
        )
        return UIColor(
            hue: hue,
            saturation: min(saturation * 1.1, maximumSaturation),
            brightness: clampedBrightness,
            alpha: 1
        )
    }
}
