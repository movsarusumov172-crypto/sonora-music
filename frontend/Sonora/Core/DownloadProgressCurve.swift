import Foundation

/// Прогресс скачивания, который видит пользователь.
///
/// Сервер не сообщает точный ход скачивания с YouTube, поэтому индикатор плавно
/// растёт сам и останавливается на 95 %. Если известен настоящий прогресс и он
/// больше, показывается он. 100 % ставит экран, когда песня действительно готова.
enum DownloadProgressCurve {
    /// Докуда индикатор доходит сам, пока песня не готова.
    static let holdFraction = 0.95
    /// Чем больше, тем медленнее растёт индикатор: за это время проходится около
    /// двух третей пути до 95 %. Обычная песня скачивается за 10–15 секунд.
    static let timeConstantSeconds = 6.0

    /// - Parameters:
    ///   - elapsedSeconds: сколько прошло с начала скачивания.
    ///   - realFraction: настоящий прогресс от 0 до 1, если он известен.
    static func displayed(elapsedSeconds: Double, realFraction: Double?) -> Double {
        let time = max(elapsedSeconds, 0)
        let simulated = holdFraction * (1 - exp(-time / timeConstantSeconds))
        let real = min(max(realFraction ?? 0, 0), 1) * holdFraction
        return min(max(simulated, real), holdFraction)
    }
}
