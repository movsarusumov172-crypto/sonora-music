import Foundation
import XCTest
@testable import Sonora

// Методы классов @MainActor объявляем только async: SwiftPM на Linux собирает список
// тестов приведением типа, и синхронный @MainActor-метод роняет весь прогон.
@MainActor
final class YouTubeAudioRouterTests: XCTestCase {
    private let serverURL = URL(string: "https://vps.example.com/api/v1/youtube/a/audio")!
    private let helperURL = URL(string: "https://192.168.0.57:58001/api/v1/youtube/a/audio")!
    private var clock = Date(timeIntervalSince1970: 1_790_000_000)
    private var probes = 0

    private func makeRouter(
        configured: Bool = true,
        reachable: Bool = true,
        helperFails: Bool = false
    ) -> YouTubeAudioRouter {
        let server = TestMusicAPI()
        let serverURL = self.serverURL
        server.onYouTubeAudioLink = { _ in StreamLink(streamURL: serverURL, expiresAt: Date()) }
        let helper = TestMusicAPI()
        let helperURL = self.helperURL
        helper.onYouTubeAudioLink = { _ in
            if helperFails {
                throw APIError.transport(.cannotConnectToHost)
            }
            return StreamLink(streamURL: helperURL, expiresAt: Date())
        }
        return YouTubeAudioRouter(
            server: server,
            helper: helper,
            isHelperConfigured: { configured },
            probe: { [unowned self] in
                self.probes += 1
                return reachable
            },
            now: { [unowned self] in self.clock }
        )
    }

    func testWithoutHelperEverythingGoesThroughVPS() async throws {
        let router = makeRouter(configured: false)

        let link = try await router.audioLink(videoID: "abcdefghijk")

        XCTAssertEqual(link.streamURL, serverURL)
        XCTAssertEqual(probes, 0, "ПК не настроен — не спрашиваем")
    }

    func testReachableHelperServesSoundAndIsAskedOnceIn30Seconds() async throws {
        let router = makeRouter()

        let first = try await router.audioLink(videoID: "abcdefghijk")
        clock.addTimeInterval(10)
        let second = try await router.audioLink(videoID: "bcdefghijkl")
        clock.addTimeInterval(YouTubeAudioRouter.probeMemorySeconds)
        _ = try await router.audioLink(videoID: "cdefghijklm")

        XCTAssertEqual(first.streamURL, helperURL)
        XCTAssertEqual(second.streamURL, helperURL)
        XCTAssertEqual(probes, 2, "через 30 секунд ПК спрашиваем снова")
    }

    func testUnreachableHelperFallsBackToVPS() async throws {
        let router = makeRouter(reachable: false)

        let link = try await router.audioLink(videoID: "abcdefghijk")

        XCTAssertEqual(link.streamURL, serverURL)
    }

    func testHelperErrorFallsBackAndPausesHelper() async throws {
        let router = makeRouter(helperFails: true)

        let link = try await router.audioLink(videoID: "abcdefghijk")
        let usesHelperNow = await router.shouldUseHelper()
        clock.addTimeInterval(YouTubeAudioRouter.helperPauseSeconds + 1)
        let usesHelperLater = await router.shouldUseHelper()

        XCTAssertEqual(link.streamURL, serverURL)
        XCTAssertFalse(usesHelperNow, "после сбоя ПК на время не используется")
        XCTAssertTrue(usesHelperLater)
    }

    func testFailedStreamFromHelperPausesIt() async throws {
        let router = makeRouter()
        _ = try await router.audioLink(videoID: "abcdefghijk")

        router.streamFailed(videoID: "abcdefghijk")
        let next = try await router.audioLink(videoID: "bcdefghijkl")

        XCTAssertEqual(next.streamURL, serverURL)
    }

    func testFailedStreamFromVPSDoesNotBlameHelper() async throws {
        let router = makeRouter(reachable: false)
        _ = try await router.audioLink(videoID: "abcdefghijk")

        router.streamFailed(videoID: "abcdefghijk")
        router.helperDidChange()
        let usesHelper = await router.shouldUseHelper()

        XCTAssertFalse(usesHelper, "ПК по-прежнему не отвечает, но и не на паузе")
        XCTAssertEqual(probes, 2)
    }
}
