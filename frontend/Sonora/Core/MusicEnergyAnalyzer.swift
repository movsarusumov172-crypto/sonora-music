import Foundation

/// Чем светит подсветка за обложкой в данный момент, каждое значение от 0 до 1.
struct GlowLevels: Equatable, Sendable {
    /// Насколько сейчас громче обычного для этой песни: ровное «дыхание» подсветки.
    var energy: Float
    /// Вспышка на ударе баса (бочка, 808): резко загорается и быстро гаснет.
    var beat: Float
    /// «Комбо»: удары идут плотно и песня громче своего среднего — дроп, жёсткий припев.
    /// Набирается за секунду-две и так же плавно спадает.
    var intensity: Float

    static let silent = GlowLevels(energy: 0, beat: 0, intensity: 0)
}

/// Разбирает играющий звук на три слоя подсветки, на лету, без знания песни наперёд.
///
/// Громкость сравнивается не с абсолютной, а со средней громкостью самой песни: иначе
/// сплошь громкий фонк держит подсветку на максимуме и разницы не видно. Удары ищутся
/// в низких частотах: всплеск баса заметно выше его недавнего уровня.
///
/// Это эвристика: «мощное место» — это «заметно громче и плотнее обычного», отличить
/// именно припев от громкого куплета по звуку на лету нельзя.
struct MusicEnergyAnalyzer {
    /// Выше этой частоты звук в поиск ударов не идёт: остаются бочка и 808.
    static let bassCutoffHz: Float = 150
    /// Тише этого считаем тишиной: паузы между песнями и затухания.
    static let silenceLevel: Float = 0.004

    /// Сколько секунд сглаживается текущая громкость: дыхание без дрожи.
    static let energySeconds: Float = 0.3
    /// Средняя громкость песни для «дыхания» и для «комбо»: короткая и длинная память.
    static let songAverageSeconds: Float = 6
    static let longAverageSeconds: Float = 15
    /// Отношение к средней, при котором дыхание на нуле и на максимуме.
    static let quietRatio: Float = 0.6
    static let loudRatio: Float = 1.4

    /// Удар — бас выше своего среднего за последнюю секунду во столько раз.
    static let beatThreshold: Float = 1.45
    static let bassAverageSeconds: Float = 1.2
    /// Чаще удары не считаем: иначе один удар баса даёт несколько вспышек.
    static let minimumBeatGapSeconds: Float = 0.18
    static let beatFadeSeconds: Float = 0.22

    /// За сколько секунд считается плотность ударов и сколько ударов в секунду — «комбо».
    static let comboWindowSeconds: Float = 3
    static let comboBeatsPerSecond: Float = 2.2
    /// Насколько песня должна быть громче своего долгого среднего для «комбо».
    static let comboLoudnessStart: Float = 0.95
    static let comboLoudnessFull: Float = 1.3
    /// «Комбо» нарастает, как полоска загрузки, и спадает медленнее.
    static let intensityRiseSeconds: Float = 1.2
    static let intensityFallSeconds: Float = 2.5

    private(set) var levels = GlowLevels.silent
    /// Насколько мощно место прямо сейчас, без плавного набора: нужно карте песни
    /// (`GlowTimeline`), которая сама решает, как заранее подвести к нему свет.
    private(set) var comboTarget: Float = 0

    private var sampleRate: Float = 0
    private var lowPassState: [Float] = []
    private var energy: Float = 0
    private var songAverage: Float = 0
    private var longAverage: Float = 0
    private var bassAverage: Float = 0
    private var beat: Float = 0
    private var beatRate: Float = 0
    private var intensity: Float = 0
    private var secondsSinceBeat = Float.infinity

    mutating func reset(sampleRate: Float) {
        self = MusicEnergyAnalyzer()
        self.sampleRate = sampleRate
    }

    /// Порция звука: по буферу сэмплов на канал, одинаковой длины.
    mutating func consume(channels: [UnsafeBufferPointer<Float>]) {
        guard sampleRate > 0, let frameCount = channels.first?.count, frameCount > 0 else {
            return
        }
        let seconds = Float(frameCount) / sampleRate
        let loudness = measure(channels)
        let level = loudness.overall
        let bass = loudness.bass

        energy = Self.follow(energy, toward: level, seconds: seconds, over: Self.energySeconds)
        songAverage = Self.average(songAverage, level, seconds, Self.songAverageSeconds)
        longAverage = Self.average(longAverage, level, seconds, Self.longAverageSeconds)

        let isBeat = detectBeat(bass: bass, seconds: seconds)
        bassAverage = Self.average(bassAverage, bass, seconds, Self.bassAverageSeconds)
        let impulse = isBeat ? 1 / seconds : 0
        beatRate = Self.follow(
            beatRate, toward: impulse, seconds: seconds, over: Self.comboWindowSeconds
        )

        comboTarget = level < Self.silenceLevel ? 0 : comboStrength()
        let intensitySeconds = comboTarget > intensity
            ? Self.intensityRiseSeconds
            : Self.intensityFallSeconds
        intensity = Self.follow(
            intensity, toward: comboTarget, seconds: seconds, over: intensitySeconds
        )

        levels = GlowLevels(
            energy: level < Self.silenceLevel ? 0 : breathing(),
            beat: beat,
            intensity: intensity
        )
    }

    // MARK: - Слои

    private mutating func detectBeat(bass: Float, seconds: Float) -> Bool {
        secondsSinceBeat += seconds
        let isBeat = bass > Self.silenceLevel
            && bass > bassAverage * Self.beatThreshold
            && secondsSinceBeat >= Self.minimumBeatGapSeconds
        if isBeat {
            beat = 1
            secondsSinceBeat = 0
        } else {
            beat *= exp(-seconds / Self.beatFadeSeconds)
        }
        return isBeat
    }

    private func breathing() -> Float {
        guard songAverage > Self.silenceLevel else { return 0 }
        return Self.progress(energy / songAverage, from: Self.quietRatio, to: Self.loudRatio)
    }

    private func comboStrength() -> Float {
        guard longAverage > Self.silenceLevel else { return 0 }
        let density = min(beatRate / Self.comboBeatsPerSecond, 1)
        let surge = Self.progress(
            energy / longAverage,
            from: Self.comboLoudnessStart,
            to: Self.comboLoudnessFull
        )
        return density * surge
    }

    // MARK: - Звук

    private mutating func measure(
        _ channels: [UnsafeBufferPointer<Float>]
    ) -> (overall: Float, bass: Float) {
        if lowPassState.count != channels.count {
            lowPassState = Array(repeating: 0, count: channels.count)
        }
        // Однополюсный фильтр низких частот: дёшево и для поиска ударов достаточно.
        let filterStep = 1 - exp(-2 * Float.pi * Self.bassCutoffHz / sampleRate)
        var sumOfSquares: Float = 0
        var bassSumOfSquares: Float = 0
        var sampleCount = 0
        for (channel, samples) in channels.enumerated() {
            var lowPassed = lowPassState[channel]
            for sample in samples {
                sumOfSquares += sample * sample
                lowPassed += (sample - lowPassed) * filterStep
                bassSumOfSquares += lowPassed * lowPassed
            }
            lowPassState[channel] = lowPassed
            sampleCount += samples.count
        }
        guard sampleCount > 0 else { return (0, 0) }
        let count = Float(sampleCount)
        return ((sumOfSquares / count).squareRoot(), (bassSumOfSquares / count).squareRoot())
    }

    /// Плавно ведёт значение к цели: за `over` секунд проходит ~63% пути.
    private static func follow(
        _ value: Float, toward target: Float, seconds: Float, over timeConstant: Float
    ) -> Float {
        value + (target - value) * (1 - exp(-seconds / timeConstant))
    }

    /// Среднее, которое в начале песни сразу берёт первое значение, а не растёт с нуля.
    private static func average(
        _ value: Float, _ sample: Float, _ seconds: Float, _ timeConstant: Float
    ) -> Float {
        value == 0 ? sample : follow(value, toward: sample, seconds: seconds, over: timeConstant)
    }

    private static func progress(_ value: Float, from start: Float, to end: Float) -> Float {
        min(max((value - start) / (end - start), 0), 1)
    }
}
