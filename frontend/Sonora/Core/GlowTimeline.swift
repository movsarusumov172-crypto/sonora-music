import Foundation

/// Карта подсветки на всю песню, посчитанная заранее по скачанному файлу.
///
/// Разбор на лету узнаёт о дропе только через секунду-две после его начала. Карта видит
/// песню целиком, поэтому свет перед мощным местом заранее набирается, как полоска
/// загрузки, и в полную силу включается ровно на нём, а удары не опаздывают.
struct GlowTimeline: Codable, Sendable {
    /// Шаг карты: 50 мс — точнее глаз не заметит, а песня в 4 минуты весит ~60 КБ.
    static let stepSeconds: Float = 0.05
    /// За сколько секунд до мощного места свет начинает набираться.
    static let anticipationSeconds: Float = 2.5
    /// Как медленно «комбо» спадает после мощного места.
    static let fadeSeconds: Float = 2.5
    /// На сколько разбор на лету опаздывает с «комбо»: плотность ударов копится около
    /// секунды. Карта знает будущее и сдвигает «комбо» на это время раньше.
    static let comboLagSeconds: Float = 1

    let energy: [Float]
    let beat: [Float]
    let intensity: [Float]

    /// Свет на этой секунде песни; за пределами песни — темно.
    func levels(at seconds: Double) -> GlowLevels {
        guard seconds >= 0 else { return .silent }
        let index = Int(seconds / Double(Self.stepSeconds))
        guard index < energy.count else { return .silent }
        return GlowLevels(energy: energy[index], beat: beat[index], intensity: intensity[index])
    }

    /// Строит карту по звуку песни (один канал).
    static func build(samples: [Float], sampleRate: Float) -> GlowTimeline {
        var analyzer = MusicEnergyAnalyzer()
        analyzer.reset(sampleRate: sampleRate)
        let stepFrames = max(Int(stepSeconds * sampleRate), 1)
        var energy: [Float] = []
        var beat: [Float] = []
        var targets: [Float] = []
        samples.withUnsafeBufferPointer { all in
            var start = 0
            while start < all.count {
                let end = min(start + stepFrames, all.count)
                analyzer.consume(channels: [UnsafeBufferPointer(rebasing: all[start..<end])])
                energy.append(analyzer.levels.energy)
                beat.append(analyzer.levels.beat)
                targets.append(analyzer.comboTarget)
                start = end
            }
        }
        let lagSteps = min(Int(comboLagSeconds / stepSeconds), targets.count)
        return GlowTimeline(
            energy: energy,
            // Удар найден в конце своего шага: сдвигаем на шаг раньше, чтобы не опаздывал.
            beat: shiftedEarlier(beat, by: 1),
            intensity: anticipate(shiftedEarlier(targets, by: lagSteps))
        )
    }

    private static func shiftedEarlier(_ values: [Float], by steps: Int) -> [Float] {
        let count = min(steps, values.count)
        return Array(values.dropFirst(count)) + Array(repeating: 0, count: count)
    }

    /// Перед мощным местом свет нарастает по прямой за `anticipationSeconds`,
    /// после него спадает за `fadeSeconds`.
    static func anticipate(_ targets: [Float]) -> [Float] {
        guard !targets.isEmpty else { return [] }
        let rampStep = stepSeconds / anticipationSeconds
        var result = targets
        for index in stride(from: result.count - 2, through: 0, by: -1) {
            result[index] = max(result[index], result[index + 1] - rampStep)
        }
        let fade = exp(-stepSeconds / fadeSeconds)
        for index in 1..<result.count {
            result[index] = max(result[index], result[index - 1] * fade)
        }
        return result
    }
}
