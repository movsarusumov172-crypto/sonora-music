import XCTest
@testable import Sonora

/// Модели декодируют и кодируют JSON ровно в форме `backend/shared/openapi.json`.
final class ModelCodingTests: XCTestCase {
    private let decoder = JSONCoding.makeDecoder()
    private let encoder = JSONCoding.makeEncoder()

    func testDecodesTrackFromContractJSON() throws {
        let id = UUID()
        let data = Data(TestData.trackJSON(id: id, title: "Песня").utf8)
        let track = try decoder.decode(Track.self, from: data)

        XCTAssertEqual(track.id, id)
        XCTAssertEqual(track.title, "Песня")
        XCTAssertNil(track.album)
        XCTAssertEqual(track.durationSeconds, 215.5)
        XCTAssertEqual(track.bitrateKbps, 256)
        XCTAssertTrue(track.isFavorite)
    }

    func testDecodesPageOfSearchResults() throws {
        let json = """
        {
          "items": [{
            "id": "yt:abc",
            "title": "Найдено",
            "artist": "Кто-то",
            "duration_seconds": null,
            "artwork_url": "https://example.com/a.jpg",
            "source": "youtube",
            "source_id": "abc",
            "source_url": null,
            "track_id": null,
            "available_locally": false,
            "can_import": false
          }],
          "total": 1,
          "limit": 50,
          "offset": 0
        }
        """
        let page = try decoder.decode(Page<SearchResult>.self, from: Data(json.utf8))
        let result = try XCTUnwrap(page.items.first)

        XCTAssertEqual(page.total, 1)
        XCTAssertNil(result.durationSeconds)
        XCTAssertFalse(result.canImport)
        XCTAssertEqual(result.importKey, "youtube:abc")
    }

    func testDecodesSearchResultWithSourceDetails() throws {
        let json = """
        {
          "id": "youtube:abc",
          "title": "Найдено",
          "artist": "Канал",
          "duration_seconds": 203.0,
          "artwork_url": null,
          "source": "youtube",
          "source_label": "YouTube",
          "source_id": "abc",
          "source_url": "https://www.youtube.com/watch?v=abc",
          "track_id": null,
          "available_locally": false,
          "can_import": true,
          "search_category": "wide",
          "channel": "Канал",
          "published_at": "2026-05-04T10:00:00Z",
          "album": null,
          "release_year": null
        }
        """
        let result = try decoder.decode(SearchResult.self, from: Data(json.utf8))

        XCTAssertEqual(result.sourceLabel, "YouTube")
        XCTAssertEqual(result.sourceTitle, "YouTube")
        XCTAssertEqual(result.searchCategory, "wide")
        XCTAssertEqual(result.channel, "Канал")
        XCTAssertEqual(result.publishedAt, "2026-05-04T10:00:00Z")
        XCTAssertFalse(result.isCatalogEntry)
    }

    func testDecodesCatalogEntry() throws {
        let json = """
        {
          "id": "musicbrainz:abc",
          "title": "Track",
          "artist": "Artist",
          "duration_seconds": 200.0,
          "artwork_url": null,
          "source": "musicbrainz",
          "source_label": "MusicBrainz",
          "source_id": "abc",
          "source_url": null,
          "track_id": null,
          "available_locally": false,
          "can_import": false,
          "search_category": "catalog",
          "channel": null,
          "published_at": null,
          "album": "Album",
          "release_year": 2024
        }
        """
        let result = try decoder.decode(SearchResult.self, from: Data(json.utf8))

        XCTAssertTrue(result.isCatalogEntry)
        XCTAssertEqual(result.sourceTitle, "MusicBrainz")
        XCTAssertEqual(result.album, "Album")
        XCTAssertEqual(result.releaseYear, 2024)
        XCTAssertFalse(result.canImport)
    }

    func testDecodesImportJobStatuses() throws {
        let trackID = UUID()
        let json = """
        {"id": "\(UUID().apiString)", "status": "completed", "progress": 100,
         "track_id": "\(trackID.apiString)", "error": null}
        """
        let job = try decoder.decode(ImportJob.self, from: Data(json.utf8))
        XCTAssertEqual(job.status, .completed)
        XCTAssertEqual(job.trackID, trackID)
    }

    func testRejectsUnknownImportStatus() {
        let json = """
        {"id": "\(UUID().apiString)", "status": "paused", "progress": null,
         "track_id": null, "error": null}
        """
        XCTAssertThrowsError(try decoder.decode(ImportJob.self, from: Data(json.utf8)))
    }

    func testDecodesHistoryEntryWithNestedTrack() throws {
        let trackID = UUID()
        let json = """
        {"id": "\(UUID().apiString)", "track": \(TestData.trackJSON(id: trackID)),
         "played_at": "2026-11-29T10:00:00Z", "position_seconds": 42.5, "completed": false}
        """
        let entry = try decoder.decode(HistoryEntry.self, from: Data(json.utf8))
        XCTAssertEqual(entry.track.id, trackID)
        XCTAssertEqual(entry.positionSeconds, 42.5)
        XCTAssertFalse(entry.completed)
    }

    func testDecodesStreamLinkAndStorage() throws {
        let linkJSON = """
        {"stream_url": "https://music.example.com/api/v1/tracks/x/stream?exp=1&sig=abc",
         "expires_at": "2026-11-29T16:00:00Z"}
        """
        let link = try decoder.decode(StreamLink.self, from: Data(linkJSON.utf8))
        XCTAssertEqual(link.streamURL.query, "exp=1&sig=abc")

        let storageJSON = """
        {"used_bytes": 100, "limit_bytes": 1000, "free_bytes": 900, "track_count": 3}
        """
        let storage = try decoder.decode(StorageInfo.self, from: Data(storageJSON.utf8))
        XCTAssertEqual(storage.freeBytes, 900)
        XCTAssertEqual(storage.trackCount, 3)
    }

    func testEncodesEmptyPlaybackUpdateWithExplicitNull() throws {
        let object = try jsonObject(encoder.encode(PlaybackUpdate.empty))
        XCTAssertTrue(object.keys.contains("track_id"))
        XCTAssertTrue(object["track_id"] is NSNull)
        XCTAssertEqual(object["position_seconds"] as? Double, 0)
        XCTAssertEqual(object["is_playing"] as? Bool, false)
    }

    func testEncodesQueueWithLowercaseIDsAndNullIndex() throws {
        let id = UUID()
        let queue = QueueState(trackIDs: [id], currentIndex: nil, shuffle: true, repeatMode: .one)
        let object = try jsonObject(encoder.encode(queue))

        XCTAssertEqual(object["track_ids"] as? [String], [id.uuidString.lowercased()])
        XCTAssertTrue(object["current_index"] is NSNull)
        XCTAssertEqual(object["shuffle"] as? Bool, true)
        XCTAssertEqual(object["repeat_mode"] as? String, "one")
    }

    func testQueueRoundTripsThroughServerFormat() throws {
        let queue = QueueState(
            trackIDs: [UUID(), UUID()],
            currentIndex: 1,
            shuffle: false,
            repeatMode: .all
        )
        let decoded = try decoder.decode(QueueState.self, from: encoder.encode(queue))
        XCTAssertEqual(decoded, queue)
    }

    func testLibrarySnapshotRoundTrips() throws {
        let snapshot = LibrarySnapshot(
            tracks: TestData.tracks(2),
            favoriteIDs: [],
            playlists: [],
            savedAt: TestData.referenceDate
        )
        let decoded = try decoder.decode(LibrarySnapshot.self, from: encoder.encode(snapshot))
        XCTAssertEqual(decoded.tracks, snapshot.tracks)
        XCTAssertEqual(decoded.savedAt, snapshot.savedAt)
    }

    private func jsonObject(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
