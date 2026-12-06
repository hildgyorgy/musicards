import XCTest
@testable import MusiCards

final class CarPlayLibraryCatalogTests: XCTestCase {
    private let originalID = "08e344af-03b3-4f3e-8068-91d2e0eb982b"
    private let reissueID = "97a1fdfb-88f6-4d64-9e90-d910c687fb2a"
    private let otherID = "fc874621-cde1-4604-adcf-3922b082fd58"

    func testArtistGroupingKeepsEditionsAndUsesCompleteCredit() throws {
        let catalog = makeCatalog()
        let artist = try XCTUnwrap(catalog.artists.first { $0.albumCount == 2 })

        XCTAssertEqual(catalog.artists.count, 2)
        XCTAssertEqual(Set(catalog.albums(for: artist).map(\.releaseID)), [originalID, reissueID])
        XCTAssertEqual(catalog.albums.count, 3, "A missing MBID has no playable CarPlay row")
    }

    func testSingleInputFindsArtistsAndTitlesWithoutSearchingTracks() {
        let catalog = makeCatalog()

        XCTAssertEqual(albumIDs(catalog.search("moanin")), [originalID, reissueID])
        XCTAssertEqual(catalog.search("art blakey").compactMap { item in
            if case .artist(let artist) = item { return artist.albumCount }
            return nil
        }, [2, 1])
        XCTAssertTrue(catalog.search("Along Came Betty").isEmpty)
        XCTAssertTrue(catalog.search("   ").isEmpty)
    }

    func testCommaAndExactMBIDSearchAndSuggestionLimit() {
        let catalog = makeCatalog()

        XCTAssertEqual(albumIDs(catalog.search("art blakey and the jazz messengers, moanin")), [originalID, reissueID])
        XCTAssertEqual(albumIDs(catalog.search("art blakey,")), [originalID, reissueID, otherID])
        XCTAssertEqual(albumIDs(catalog.search(", moanin")), [originalID, reissueID])
        XCTAssertEqual(albumIDs(catalog.search(reissueID.uppercased())), [reissueID])
        XCTAssertEqual(catalog.search("art blakey", limit: 1).count, 1)
        XCTAssertTrue(catalog.search("moanin", limit: 0).isEmpty)
    }

    private func makeCatalog() -> CarPlayLibraryCatalog {
        CarPlayLibraryCatalog([
            LibraryCatalogRelease(
                releaseID: originalID, title: "Moanin’", artistName: "Art Blakey and the Jazz Messengers",
                date: "1958", trackTitles: ["Along Came Betty"]
            ),
            LibraryCatalogRelease(
                releaseID: reissueID, title: "Moanin’", artistName: "ART BLAKEY AND THE JAZZ MESSENGERS",
                date: "1999"
            ),
            LibraryCatalogRelease(
                releaseID: otherID, title: "Art Blakey's Jazz Messengers", artistName: "Art Blakey Trio"
            ),
            LibraryCatalogRelease(releaseID: "", title: "Untagged", artistName: "Art Blakey")
        ])
    }

    private func albumIDs(_ items: [CarPlayLibraryCatalog.Item]) -> Set<String> {
        Set(items.compactMap { item in
            if case .album(let album) = item { return album.releaseID }
            return nil
        })
    }
}
