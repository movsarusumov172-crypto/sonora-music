import Foundation
import XCTest
@testable import Sonora

/// Явно запускается только когда заданы адрес и токен отдельного тестового сервера.
final class ServerIntegrationTests: XCTestCase {
    func testConnectsToRealBackend() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["SONORA_INTEGRATION_URL"],
              let token = environment["SONORA_INTEGRATION_TOKEN"],
              !address.isEmpty, !token.isEmpty
        else {
            throw XCTSkip("Тестовый сервер не настроен")
        }
        let url = try ServerAddress.normalize(address)
        let connection = ServerConnection(baseURL: url, token: token)
        let client = APIClient(connectionStore: ConnectionStore(connection: connection))

        let health = try await client.checkHealth()
        XCTAssertEqual(health.status, "ok")
        let storage = try await client.storage()
        XCTAssertGreaterThanOrEqual(storage.trackCount, 0)
        let tracks = try await client.tracks(limit: 10, offset: 0)
        XCTAssertGreaterThanOrEqual(tracks.total, tracks.items.count)
        let search = try await client.search(query: "integration-test", source: .library,
                                             searchMode: .all, limit: 10, offset: 0)
        XCTAssertGreaterThanOrEqual(search.total, search.items.count)
    }
}
