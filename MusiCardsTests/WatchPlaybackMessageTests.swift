import Foundation
import XCTest
@testable import MusiCards

final class WatchPlaybackMessageTests: XCTestCase {
    func testProgressExtrapolatesOnlyWhilePlayingAndStopsAtDuration() {
        let start = Date(timeIntervalSinceReferenceDate: 100)
        let playing = WatchPlaybackSnapshot.Progress(
            duration: 60, position: 45, sampledAt: start, isAdvancing: true, canSeek: true
        )
        let paused = WatchPlaybackSnapshot.Progress(
            duration: 60, position: 45, sampledAt: start, isAdvancing: false, canSeek: true
        )

        XCTAssertEqual(playing.position(at: start.addingTimeInterval(-2)), 45)
        XCTAssertEqual(playing.position(at: start.addingTimeInterval(10)), 55)
        XCTAssertEqual(playing.position(at: start.addingTimeInterval(20)), 60)
        XCTAssertEqual(paused.position(at: start.addingTimeInterval(20)), 45)
    }

    func testExistingTransportMessagesDecodeWithoutSeekData() throws {
        let request = try JSONDecoder().decode(
            WatchPlaybackRequest.self, from: Data(#"{"action":"play"}"#.utf8)
        )
        XCTAssertEqual(request.action, .play)
        XCTAssertNil(request.position)

        let snapshot = try JSONDecoder().decode(
            WatchPlaybackSnapshot.self,
            from: Data("""
            {"isPlaying":false,"isLoading":false,"hasPrevious":false,"hasNext":false,"detailStatus":"unavailable"}
            """.utf8)
        )
        XCTAssertNil(snapshot.progress)
    }

    func testSeekRequestKeepsTrackAndPosition() throws {
        let id = UUID()
        let request = WatchPlaybackRequest(action: .seek, itemID: id, position: 123.5)
        let received = try JSONDecoder().decode(
            WatchPlaybackRequest.self, from: JSONEncoder().encode(request)
        )

        XCTAssertEqual(received.action, .seek)
        XCTAssertEqual(received.itemID, id)
        XCTAssertEqual(received.position, 123.5)
    }

    func testTrackMessagesCanCarryArtworkAndDecodeWithoutIt() throws {
        let original = Data("""
        {"id":"3F0B6A92-2346-4978-A626-181DDCFA6A1C","title":"Track","artist":"Artist","album":"Album","hasRecordingID":true}
        """.utf8)
        let decoder = JSONDecoder()
        let olderTrack = try decoder.decode(WatchPlaybackSnapshot.Track.self, from: original)
        XCTAssertNil(olderTrack.artworkThumbnail)

        let track = WatchPlaybackSnapshot.Track(
            id: olderTrack.id, title: olderTrack.title, artist: olderTrack.artist,
            album: olderTrack.album, hasRecordingID: olderTrack.hasRecordingID,
            artworkThumbnail: Data([1, 2, 3])
        )
        XCTAssertEqual(try decoder.decode(WatchPlaybackSnapshot.Track.self, from: JSONEncoder().encode(track)), track)
    }
}
