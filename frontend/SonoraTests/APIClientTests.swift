import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Sonora

final class APIClientTests: XCTestCase {
    private let baseURL = URL(string: "https://music.example.com")!
    private var client: APIClient!

    override func setUp() {
        super.setUp()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let connection = ServerConnection(baseURL: baseURL, token: "secret-token")
        client = APIClient(
            connectionStore: ConnectionStore(connection: connection),
            session: URLSession(configuration: configuration)
        )
    }

    func testSendsBearerTokenAndPaginationToTracks() async throws {
        StubURLProtocol.reset(responses: [.init(status: 200, body: emptyPageJSON)])
        _ = try await client.tracks(limit: 100, offset: 200)

        let request = try XCTUnwrap(StubURLProtocol.requests.first)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer secret-token")
        let url = try XCTUnwrap(request.url)
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.path, "/api/v1/tracks")
        XCTAssertEqual(components.queryItems?.first { $0.name == "limit" }?.value, "100")
        XCTAssertEqual(components.queryItems?.first { $0.name == "offset" }?.value, "200")
    }

    func testUsesLowercaseIdentifiersInPaths() async throws {
        let trackID = UUID()
        StubURLProtocol.reset(responses: [.init(status: 204, body: Data())])
        try await client.addFavorite(trackID: trackID)

        let request = try XCTUnwrap(StubURLProtocol.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/v1/favorites/\(trackID.uuidString.lowercased())")
    }

    func testRequestsStreamLinkWithPost() async throws {
        let trackID = UUID()
        let body = """
        {"stream_url":
          "https://music.example.com/api/v1/tracks/\(trackID.apiString)/stream?exp=9&sig=s",
         "expires_at": "2026-11-29T16:00:00Z"}
        """
        StubURLProtocol.reset(responses: [.init(status: 200, body: Data(body.utf8))])
        let link = try await client.streamLink(trackID: trackID)

        let request = try XCTUnwrap(StubURLProtocol.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/v1/tracks/\(trackID.apiString)/stream-link")
        XCTAssertEqual(link.streamURL.query, "exp=9&sig=s")
    }

    func testSendsSearchQueryWithAllSources() async throws {
        StubURLProtocol.reset(responses: [.init(status: 200, body: emptyPageJSON)])
        _ = try await client.search(query: "Кино", source: .all, searchMode: .all, limit: 50, offset: 0)

        let url = try XCTUnwrap(StubURLProtocol.requests.first?.url)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.first { $0.name == "q" }?.value, "Кино")
        XCTAssertEqual(items.first { $0.name == "source" }?.value, "all")
    }

    func testSearchCanUseLibraryWithoutExternalProvider() async throws {
        StubURLProtocol.reset(responses: [.init(status: 200, body: emptyPageJSON)])
        _ = try await client.search(query: "Кино", source: .library, searchMode: .all, limit: 50, offset: 0)

        let url = try XCTUnwrap(StubURLProtocol.requests.first?.url)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.first { $0.name == "source" }?.value, "library")
    }

    func testSearchSendsIntentMode() async throws {
        StubURLProtocol.reset(responses: [.init(status: 200, body: emptyPageJSON)])
        _ = try await client.search(query: "drift", source: .all, searchMode: .phonk, limit: 50, offset: 0)

        let url = try XCTUnwrap(StubURLProtocol.requests.first?.url)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.first { $0.name == "search_mode" }?.value, "phonk")
    }

    func testSearchCanAskForCatalogOnly() async throws {
        StubURLProtocol.reset(responses: [.init(status: 200, body: emptyPageJSON)])
        _ = try await client.search(
            query: "radiohead",
            source: .musicbrainz,
            searchMode: .all,
            limit: 50,
            offset: 0
        )

        let url = try XCTUnwrap(StubURLProtocol.requests.first?.url)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.first { $0.name == "source" }?.value, "musicbrainz")
    }

    func testEncodesPlusSignInSearchQuery() async throws {
        StubURLProtocol.reset(responses: [.init(status: 200, body: emptyPageJSON)])
        _ = try await client.search(query: "C++", source: .all, searchMode: .all, limit: 50, offset: 0)

        let url = try XCTUnwrap(StubURLProtocol.requests.first?.url)
        let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            .percentEncodedQuery
        XCTAssertTrue(query?.contains("q=C%2B%2B") == true, "«+» иначе сервер прочтёт как пробел")
    }

    func testEncodesImportRequestBody() async throws {
        let job = """
        {"id": "\(UUID().apiString)", "status": "queued", "progress": null,
         "track_id": null, "error": null}
        """
        StubURLProtocol.reset(responses: [.init(status: 202, body: Data(job.utf8))])
        let created = try await client.startImport(source: "provider", sourceID: "abc")

        XCTAssertEqual(created.status, .queued)
        let body = try XCTUnwrap(StubURLProtocol.bodies.first)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
        XCTAssertEqual(object, ["source": "provider", "source_id": "abc"])
    }

    func testMapsUnauthorizedStatus() async {
        StubURLProtocol.reset(responses: [.init(status: 401, body: Data())])
        do {
            _ = try await client.storage()
            XCTFail("Ожидалась ошибка авторизации")
        } catch {
            XCTAssertEqual(error as? APIError, .unauthorized)
        }
    }

    func testUsesServerErrorMessage() async {
        let body = #"{"code": "track_not_found", "message": "Трек не найден", "details": null}"#
        StubURLProtocol.reset(responses: [.init(status: 404, body: Data(body.utf8))])
        do {
            _ = try await client.track(id: UUID())
            XCTFail("Ожидалась ошибка 404")
        } catch {
            XCTAssertEqual(
                error as? APIError,
                .server(status: 404, code: "track_not_found", message: "Трек не найден")
            )
            XCTAssertEqual(error.localizedDescription, "Трек не найден")
        }
    }

    func testRetriesGetOnTemporaryServerError() async throws {
        StubURLProtocol.reset(responses: [
            .init(status: 503, body: Data()),
            .init(status: 200, body: emptyPageJSON),
        ])
        _ = try await client.playlists(limit: 10, offset: 0)
        XCTAssertEqual(StubURLProtocol.requests.count, 2)
    }

    func testDoesNotRetryPost() async {
        StubURLProtocol.reset(responses: [
            .init(status: 503, body: Data()),
            .init(status: 201, body: Data()),
        ])
        do {
            _ = try await client.createPlaylist(name: "Новый")
            XCTFail("POST не должен повторяться")
        } catch {
            XCTAssertEqual(StubURLProtocol.requests.count, 1)
        }
    }

    func testRetriesPostRejectedByRateLimit() async throws {
        let link = """
        {"stream_url": "https://example.com/a.m4a", "expires_at": "2026-12-01T00:00:00Z"}
        """
        StubURLProtocol.reset(responses: [
            .init(status: 429, body: Data()),
            .init(status: 200, body: Data(link.utf8)),
        ])

        _ = try await client.youtubeAudioLink(videoID: "abcdefghijk")

        XCTAssertEqual(StubURLProtocol.requests.count, 2, "429 — запрос до сервера не дошёл")
    }

    func testFailsWithoutConfiguredServer() async {
        let unconfigured = APIClient(connectionStore: ConnectionStore())
        do {
            _ = try await unconfigured.checkHealth()
            XCTFail("Без адреса запрос невозможен")
        } catch {
            XCTAssertEqual(error as? APIError, .notConfigured)
        }
    }

    func testFetchAllPagesFollowsReceivedCount() async throws {
        let tracks = TestData.tracks(5)
        let api = TestMusicAPI()
        api.onTracks = { limit, offset in
            // Сервер урезает limit до 2 — клиент должен дойти до конца.
            let items = Array(tracks.dropFirst(offset).prefix(min(limit, 2)))
            return Page(items: items, total: tracks.count, limit: 2, offset: offset)
        }
        let loaded = try await api.fetchAllPages { limit, offset in
            try await api.tracks(limit: limit, offset: offset)
        }
        XCTAssertEqual(loaded, tracks)
    }

    private var emptyPageJSON: Data {
        Data(#"{"items": [], "total": 0, "limit": 100, "offset": 0}"#.utf8)
    }
}
