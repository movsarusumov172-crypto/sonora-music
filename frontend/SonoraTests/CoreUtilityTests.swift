import XCTest
@testable import Sonora

final class ServerAddressTests: XCTestCase {
    func testAddsHTTPSAndRemovesApiSuffix() throws {
        let url = try ServerAddress.normalize("  Music.Example.com/api/v1/ ")
        XCTAssertEqual(url.absoluteString, "https://music.example.com")
    }

    func testKeepsPortAndSubpath() throws {
        let url = try ServerAddress.normalize("https://example.com:8443/music/")
        XCTAssertEqual(url.absoluteString, "https://example.com:8443/music")
    }

    func testRejectsEmptyAndForeignSchemes() {
        XCTAssertThrowsError(try ServerAddress.normalize("   ")) { error in
            XCTAssertEqual(error as? ServerAddressError, .empty)
        }
        XCTAssertThrowsError(try ServerAddress.normalize("ftp://example.com")) { error in
            XCTAssertEqual(error as? ServerAddressError, .unsupportedScheme)
        }
    }

    func testBuildsEndpointUnderApiV1() throws {
        let connection = ServerConnection(
            baseURL: try ServerAddress.normalize("example.com/music"),
            token: "t"
        )
        let url = connection.endpointURL(path: "tracks/abc")
        XCTAssertEqual(url?.absoluteString, "https://example.com/music/api/v1/tracks/abc")
    }
}

final class FormattingTests: XCTestCase {
    func testFormatsPlaybackTime() {
        XCTAssertEqual(PlaybackTimeFormatter.string(from: 0), "0:00")
        XCTAssertEqual(PlaybackTimeFormatter.string(from: 65.9), "1:05")
        XCTAssertEqual(PlaybackTimeFormatter.string(from: 3723), "1:02:03")
        XCTAssertEqual(PlaybackTimeFormatter.string(from: .nan), "0:00")
        XCTAssertEqual(PlaybackTimeFormatter.remainingString(elapsed: 50, duration: 185), "-2:15")
        XCTAssertEqual(PlaybackTimeFormatter.remainingString(elapsed: 300, duration: 185), "-0:00")
    }

    func testRussianPluralForms() {
        XCTAssertEqual(RussianPlural.tracks(1), "1 трек")
        XCTAssertEqual(RussianPlural.tracks(3), "3 трека")
        XCTAssertEqual(RussianPlural.tracks(5), "5 треков")
        XCTAssertEqual(RussianPlural.tracks(11), "11 треков")
        XCTAssertEqual(RussianPlural.tracks(21), "21 трек")
        XCTAssertEqual(RussianPlural.tracks(112), "112 треков")
    }

    func testMimeTypeToFileExtension() {
        XCTAssertEqual(AudioMimeType.fileExtension(forMimeType: "audio/mpeg"), "mp3")
        XCTAssertEqual(AudioMimeType.fileExtension(forMimeType: "AUDIO/MP4"), "m4a")
        XCTAssertNil(AudioMimeType.fileExtension(forMimeType: "text/html"))
        XCTAssertNil(AudioMimeType.fileExtension(forMimeType: nil))
    }
}

final class DiskCachePolicyTests: XCTestCase {
    private func file(_ name: String, size: Int, age: TimeInterval) -> CachedFile {
        CachedFile(
            url: URL(fileURLWithPath: "/tmp/\(name)"),
            sizeBytes: size,
            lastAccess: TestData.referenceDate.addingTimeInterval(-age)
        )
    }

    func testKeepsEverythingUnderLimit() {
        let files = [file("a", size: 40, age: 10), file("b", size: 50, age: 5)]
        XCTAssertTrue(DiskCachePolicy.filesToEvict(files, limitBytes: 100).isEmpty)
    }

    func testEvictsOldestUntilBelowTarget() {
        let files = [
            file("new", size: 40, age: 1),
            file("oldest", size: 40, age: 100),
            file("middle", size: 40, age: 50),
        ]
        // 120 байт при лимите 100: чистим до 80 % лимита, то есть до 80 байт.
        let evicted = DiskCachePolicy.filesToEvict(files, limitBytes: 100)
        XCTAssertEqual(evicted.map(\.url.lastPathComponent), ["oldest"])
    }
}

final class SearchHistoryTests: XCTestCase {
    func testNewQueryGoesFirstWithoutDuplicates() {
        let history = SearchHistoryStore.recording("кино", in: ["Земфира", "Кино", "ДДТ"])
        XCTAssertEqual(history, ["кино", "Земфира", "ДДТ"])
    }

    func testIgnoresBlankQueryAndCapsLength() {
        XCTAssertEqual(SearchHistoryStore.recording("   ", in: ["a"]), ["a"])
        let long = (1...20).map { "запрос \($0)" }
        let history = SearchHistoryStore.recording("новый", in: long)
        XCTAssertEqual(history.count, SearchHistoryStore.maxEntries)
        XCTAssertEqual(history.first, "новый")
    }
}

final class LibraryGroupingTests: XCTestCase {
    func testGroupsArtistsAndAlbums() {
        let tracks = [
            TestData.track(1, artist: "Б", album: "Альбом"),
            TestData.track(2, artist: "А", album: "Альбом"),
            TestData.track(3, artist: "Б", album: "Альбом"),
            TestData.track(4, artist: "Б", album: nil),
        ]
        let artists = LibraryGrouping.artists(from: tracks)
        XCTAssertEqual(artists.map(\.name), ["А", "Б"])
        XCTAssertEqual(artists.last?.tracks.count, 3)

        let albums = LibraryGrouping.albums(from: tracks)
        // Одинаковое название у разных исполнителей — разные альбомы.
        XCTAssertEqual(albums.count, 2)
    }

    func testSortsByRecentlyAddedAndFilters() {
        let tracks = TestData.tracks(3)
        let sorted = LibraryGrouping.sorted(tracks, by: .recentlyAdded)
        XCTAssertEqual(sorted.first, tracks[2])
        XCTAssertEqual(LibraryGrouping.filtered(tracks, matching: "трек 2"), [tracks[1]])
    }
}

final class ListeningHistoryTests: XCTestCase {
    private func entry(_ track: Track, hoursAgo: Double) -> HistoryEntry {
        HistoryEntry(
            id: UUID(),
            track: track,
            playedAt: TestData.referenceDate.addingTimeInterval(-hoursAgo * 3600),
            positionSeconds: 0,
            completed: true
        )
    }

    func testRecentTracksAreUniqueAndOrdered() {
        let first = TestData.track(1)
        let second = TestData.track(2)
        let entries = [
            entry(first, hoursAgo: 1),
            entry(second, hoursAgo: 2),
            entry(first, hoursAgo: 3),
        ]
        XCTAssertEqual(ListeningHistoryStore.uniqueTracks(in: entries, limit: 10), [first, second])
    }

    func testMostPlayedNeedsRepeatedPlays() {
        let favorite = TestData.track(1)
        let once = TestData.track(2)
        let entries = [
            entry(favorite, hoursAgo: 1),
            entry(once, hoursAgo: 2),
            entry(favorite, hoursAgo: 3),
        ]
        XCTAssertEqual(ListeningHistoryStore.mostPlayedTracks(in: entries, limit: 10), [favorite])
    }
}
