import XCTest
@testable import Sonora

final class DateParsingTests: XCTestCase {
    /// 2026-11-29T10:15:30Z
    private let expected = Date(timeIntervalSince1970: 1_795_947_330)

    func testParsesUTCWithZ() throws {
        let date = try XCTUnwrap(ISO8601DateParser.date(from: "2026-11-29T10:15:30Z"))
        XCTAssertEqual(date.timeIntervalSince1970, expected.timeIntervalSince1970, accuracy: 0.001)
    }

    func testParsesExplicitZeroOffset() throws {
        let date = try XCTUnwrap(ISO8601DateParser.date(from: "2026-11-29T10:15:30+00:00"))
        XCTAssertEqual(date.timeIntervalSince1970, expected.timeIntervalSince1970, accuracy: 0.001)
    }

    func testDateWithoutOffsetIsUTC() throws {
        let date = try XCTUnwrap(ISO8601DateParser.date(from: "2026-11-29T10:15:30"))
        XCTAssertEqual(date.timeIntervalSince1970, expected.timeIntervalSince1970, accuracy: 0.001)
    }

    func testParsesMillisecondsAndMicroseconds() throws {
        let milliseconds = try XCTUnwrap(
            ISO8601DateParser.date(from: "2026-11-29T10:15:30.250Z")
        )
        let microseconds = try XCTUnwrap(
            ISO8601DateParser.date(from: "2026-11-29T10:15:30.123456+00:00")
        )
        XCTAssertEqual(milliseconds.timeIntervalSince(expected), 0.25, accuracy: 0.0001)
        XCTAssertEqual(microseconds.timeIntervalSince(expected), 0.123456, accuracy: 0.000_01)
    }

    func testAppliesNonZeroOffset() throws {
        let date = try XCTUnwrap(ISO8601DateParser.date(from: "2026-11-29T13:15:30+03:00"))
        XCTAssertEqual(date.timeIntervalSince1970, expected.timeIntervalSince1970, accuracy: 0.001)
        let western = try XCTUnwrap(ISO8601DateParser.date(from: "2026-11-29T05:15:30-0500"))
        XCTAssertEqual(western.timeIntervalSince(expected), 0, accuracy: 0.001)
    }

    func testAcceptsSpaceSeparator() throws {
        let date = try XCTUnwrap(ISO8601DateParser.date(from: "2026-11-29 10:15:30"))
        XCTAssertEqual(date.timeIntervalSince1970, expected.timeIntervalSince1970, accuracy: 0.001)
    }

    func testRejectsMalformedDates() {
        XCTAssertNil(ISO8601DateParser.date(from: ""))
        XCTAssertNil(ISO8601DateParser.date(from: "2026-11-29"))
        XCTAssertNil(ISO8601DateParser.date(from: "2026-13-29T10:15:30Z"))
        XCTAssertNil(ISO8601DateParser.date(from: "2026-11-29T25:15:30Z"))
        XCTAssertNil(ISO8601DateParser.date(from: "2026-11-29T10:15:30.Z"))
        XCTAssertNil(ISO8601DateParser.date(from: "вчера"))
    }
}
