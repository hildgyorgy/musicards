import XCTest
@testable import MusiCards

final class AppleMusicReleaseLookupTests: XCTestCase {
    @MainActor
    func testSameAlbumReusesSuccessfulMatchAndRetriesFailure() async {
        var calls: [String] = []
        let lookup = AppleMusicReleaseLookup { album, artist in
            calls.append(artist)
            if calls.count == 1 { throw URLError(.timedOut) }
            return Self.match(album: album, artist: artist)
        }
        await lookup.refresh(album: "Album", artist: "Artist") { XCTAssertNil($0) }
        await lookup.refresh(album: "Album", artist: "Artist") { XCTAssertNotNil($0) }
        await lookup.refresh(album: "Album", artist: "Artist") { XCTAssertNotNil($0) }
        await lookup.refresh(album: "Album", artist: "Another artist") { XCTAssertNotNil($0) }
        XCTAssertEqual(calls, ["Artist", "Artist", "Another artist"])
    }

    @MainActor
    func testOlderLookupCannotPublishAfterNewerSelection() async {
        let started = expectation(description: "Old lookup is suspended")
        var pending: CheckedContinuation<AppleMusicReleaseLookup.Match?, Never>?
        var published: [String] = []
        let lookup = AppleMusicReleaseLookup { album, artist in
            if album == "Old" {
                return await withCheckedContinuation {
                    pending = $0
                    started.fulfill()
                }
            }
            return Self.match(album: album, artist: artist)
        }

        let oldLookup = Task {
            await lookup.refresh(album: "Old", artist: "Artist") {
                if let id = $0?.release.id { published.append(id) }
            }
        }
        await fulfillment(of: [started], timeout: 1)
        await lookup.refresh(album: "New", artist: "Artist") {
            if let id = $0?.release.id { published.append(id) }
        }
        pending?.resume(returning: Self.match(album: "Old", artist: "Artist"))
        await oldLookup.value

        XCTAssertEqual(published, ["New"])
        XCTAssertEqual(lookup.match?.release.id, "New")
    }

    @MainActor
    private static func match(album: String, artist: String) -> AppleMusicReleaseLookup.Match {
        AppleMusicReleaseLookup.Match(
            release: SearchReleaseRow(
                id: album, title: album, artistLine: artist, metaLine: "",
                disambiguation: "", hasCoverArt: false
            ),
            releaseGroupID: nil, releaseGroupTitle: album, artist: artist
        )
    }
}
