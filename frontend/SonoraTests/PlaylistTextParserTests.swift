import XCTest
@testable import Sonora

final class PlaylistTextParserTests: XCTestCase {
    func testTextAndQuotedCSV() throws {
        let text = try PlaylistTextParser.parse(Data("Miyagi - Captain\nAndy - Song".utf8))
        XCTAssertEqual(text.map(\.artist), ["Miyagi", "Andy"])
        let csv = "Track Name,Artist Name\n\"Song, One\",Artist"
        let tracks = try PlaylistTextParser.parse(Data(csv.utf8))
        XCTAssertEqual(tracks.first?.title, "Song, One")
    }

    func testSpotifyExportAndInvalidData() throws {
        let json = """
        {"playlists":[{"items":[{"track":{"trackName":"Song","artistName":"Artist"}}]}]}
        """
        XCTAssertEqual(try PlaylistTextParser.parse(Data(json.utf8)).first?.title, "Song")
        XCTAssertThrowsError(try PlaylistTextParser.parse(Data("no songs".utf8)))
    }
}
