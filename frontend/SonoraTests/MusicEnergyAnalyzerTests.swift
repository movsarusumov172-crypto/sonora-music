import Foundation
import XCTest
@testable import Sonora

/// Подсветка разбирается на синтетическом звуке: тишина, ровный тон, удары баса, дроп.
final class MusicEnergyAnalyzerTests: XCTestCase {
    private static let sampleRate: Float = 44_100
    /// Порция, которую обычно отдаёт перехват звука: ~23 мс.
    private static let bufferFrames = 1024

    func testSilenceKeepsGlowOff() {
        var analyzer = makeAnalyzer()
        feed(&analyzer, seconds: 3) { _ in 0 }

        XCTAssertEqual(analyzer.levels, .silent)
    }

    func testSteadySoundOfAnyVolumeBreathesTheSame() {
        var quiet = makeAnalyzer()
        var loud = makeAnalyzer()
        feed(&quiet, seconds: 8) { time in 0.05 * Self.tone(440, at: time) }
        feed(&loud, seconds: 8) { time in 0.6 * Self.tone(440, at: time) }

        // Сравнение идёт со средним самой песни: ровная громкость — ровное дыхание.
        XCTAssertEqual(quiet.levels.energy, loud.levels.energy, accuracy: 0.05)
        XCTAssertLessThan(loud.levels.intensity, 0.1, "ровный звук — не «комбо»")
    }

    func testBassHitsAreCountedAsBeats() {
        var analyzer = makeAnalyzer()
        var beatFlashes = 0
        var previousBeat: Float = 0
        feed(&analyzer, seconds: 4) { time in
            Self.kickPattern(at: time, beatsPerSecond: 2) + 0.02 * Self.tone(2_000, at: time)
        } after: { levels in
            if levels.beat == 1 && previousBeat < 1 {
                beatFlashes += 1
            }
            previousBeat = levels.beat
        }

        // 8 ударов за 4 секунды; первый может уйти на разгон среднего уровня баса.
        XCTAssertGreaterThanOrEqual(beatFlashes, 6)
        XCTAssertLessThanOrEqual(beatFlashes, 8)
    }

    func testDenseLoudSectionAfterQuietOneBuildsCombo() {
        var analyzer = makeAnalyzer()
        feed(&analyzer, seconds: 10) { time in 0.08 * Self.tone(330, at: time) }
        let beforeDrop = analyzer.levels.intensity

        feed(&analyzer, seconds: 3) { time in
            Self.kickPattern(at: time, beatsPerSecond: 3) + 0.3 * Self.tone(330, at: time)
        }

        XCTAssertLessThan(beforeDrop, 0.05)
        XCTAssertGreaterThan(analyzer.levels.intensity, 0.5, "после дропа подсветка «взрывается»")
    }

    func testComboFadesAfterTheLoudPartEnds() {
        var analyzer = makeAnalyzer()
        feed(&analyzer, seconds: 10) { time in 0.08 * Self.tone(330, at: time) }
        feed(&analyzer, seconds: 3) { time in
            Self.kickPattern(at: time, beatsPerSecond: 3) + 0.3 * Self.tone(330, at: time)
        }
        let atPeak = analyzer.levels.intensity

        feed(&analyzer, seconds: 6) { time in 0.08 * Self.tone(330, at: time) }

        XCTAssertLessThan(analyzer.levels.intensity, atPeak / 3)
    }

    // MARK: - Синтетический звук

    private func makeAnalyzer() -> MusicEnergyAnalyzer {
        var analyzer = MusicEnergyAnalyzer()
        analyzer.reset(sampleRate: Self.sampleRate)
        return analyzer
    }

    /// Отдаёт анализатору звук порциями по два одинаковых канала.
    private func feed(
        _ analyzer: inout MusicEnergyAnalyzer,
        seconds: Float,
        signal: (Float) -> Float,
        after: (GlowLevels) -> Void = { _ in }
    ) {
        let totalFrames = Int(seconds * Self.sampleRate)
        var buffer = [Float](repeating: 0, count: Self.bufferFrames)
        var start = 0
        while start < totalFrames {
            for index in 0..<Self.bufferFrames {
                buffer[index] = signal(Float(start + index) / Self.sampleRate)
            }
            buffer.withUnsafeBufferPointer { samples in
                analyzer.consume(channels: [samples, samples])
            }
            after(analyzer.levels)
            start += Self.bufferFrames
        }
    }

    private static func tone(_ frequency: Float, at time: Float) -> Float {
        sin(2 * Float.pi * frequency * time)
    }

    /// Бочка: короткий низкий удар 55 Гц, затухающий за ~80 мс, в начале каждой доли.
    private static func kickPattern(at time: Float, beatsPerSecond: Float) -> Float {
        let beatLength = 1 / beatsPerSecond
        let sinceBeat = time.truncatingRemainder(dividingBy: beatLength)
        let envelope = exp(-sinceBeat / 0.08)
        return 0.8 * envelope * tone(55, at: sinceBeat)
    }
}
