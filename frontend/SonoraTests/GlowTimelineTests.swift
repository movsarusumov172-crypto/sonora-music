import Foundation
import XCTest
@testable import Sonora

/// Карта подсветки скачанной песни: свет набирается заранее и включается на дропе.
final class GlowTimelineTests: XCTestCase {
    private static let sampleRate: Float = 22_050

    func testLightRampsUpBeforeThePowerfulPart() {
        var targets = [Float](repeating: 0, count: 200)
        for index in 100..<200 {
            targets[index] = 1
        }

        let result = GlowTimeline.anticipate(targets)
        let stepsPerRamp = Int(GlowTimeline.anticipationSeconds / GlowTimeline.stepSeconds)

        XCTAssertEqual(result[100], 1)
        XCTAssertEqual(result[100 - stepsPerRamp / 2], 0.5, accuracy: 0.01, "полпути до дропа")
        XCTAssertEqual(result[100 - stepsPerRamp - 1], 0, "раньше рампы — темно")
    }

    func testLightFadesSlowlyAfterThePowerfulPart() {
        var targets = [Float](repeating: 0, count: 200)
        targets[50] = 1

        let result = GlowTimeline.anticipate(targets)
        let oneSecondLater = 50 + Int(1 / GlowTimeline.stepSeconds)

        XCTAssertGreaterThan(result[oneSecondLater], 0.5)
        XCTAssertLessThan(result[199], result[oneSecondLater])
    }

    func testDropIsAlreadyLitWhenItStarts() {
        let quietSeconds: Float = 10
        let dropSeconds: Float = 4
        let samples = Self.song(quietSeconds: quietSeconds, dropSeconds: dropSeconds)

        let timeline = GlowTimeline.build(samples: samples, sampleRate: Self.sampleRate)
        let atDrop = timeline.levels(at: Double(quietSeconds)).intensity
        let longBefore = timeline.levels(at: Double(quietSeconds - 5)).intensity

        // На лету «комбо» в момент начала дропа ещё на нуле; по карте — уже горит.
        XCTAssertGreaterThan(atDrop, 0.5)
        XCTAssertLessThan(longBefore, 0.05)
    }

    func testOutsideTheSongIsDark() {
        let timeline = GlowTimeline.build(
            samples: Self.song(quietSeconds: 1, dropSeconds: 1),
            sampleRate: Self.sampleRate
        )

        XCTAssertEqual(timeline.levels(at: -1), .silent)
        XCTAssertEqual(timeline.levels(at: 60), .silent)
    }

    /// Тихий куплет, затем плотный громкий дроп с бочкой три раза в секунду.
    private static func song(quietSeconds: Float, dropSeconds: Float) -> [Float] {
        let total = Int((quietSeconds + dropSeconds) * sampleRate)
        return (0..<total).map { index in
            let time = Float(index) / sampleRate
            let tone = sin(2 * Float.pi * 330 * time)
            guard time >= quietSeconds else { return 0.08 * tone }
            let sinceBeat = (time - quietSeconds).truncatingRemainder(dividingBy: 1 / 3)
            let kick = 0.8 * exp(-sinceBeat / 0.08) * sin(2 * Float.pi * 55 * sinceBeat)
            return kick + 0.3 * tone
        }
    }
}
