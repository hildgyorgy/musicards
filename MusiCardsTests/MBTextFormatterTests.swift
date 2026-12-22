import XCTest
@testable import MusiCards

final class MBTextFormatterTests: XCTestCase {
    func testDisplayDatePreservesMusicBrainzDatePrecisionAndFallback() {
        for _ in 0..<2 {
            XCTAssertEqual(MBTextFormatter.displayDate(from: "2024-02-29"), "Feb 29, 2024")
            XCTAssertEqual(MBTextFormatter.displayDate(from: "1987-06"), "June 1987")
            XCTAssertEqual(MBTextFormatter.displayDate(from: "1998"), "1998")
            XCTAssertEqual(MBTextFormatter.displayDate(from: "unknown"), "unknown")
            XCTAssertEqual(MBTextFormatter.displayDate(from: nil), "")
        }
    }

    func testArtistLinePreservesMusicBrainzJoinPhrases() throws {
        let credits = try JSONDecoder().decode([MBArtistCredit].self, from: Data("""
        [
            {"name":"A","join-phrase":" & "},
            {"name":"B","join-phrase":" feat. "},
            {"name":"C","join-phrase":", "},
            {"name":"D","join-phrase":" / "}
        ]
        """.utf8))

        XCTAssertEqual(MBTextFormatter.artistLine(from: credits), "A & B feat. C, D")
    }

    func testArtistLineUsesCommaForMissingJoinPhraseAndPreservesEmptyJoinPhrase() {
        let credits = [
            MBArtistCredit(name: "A", artist: nil, joinPhrase: nil),
            MBArtistCredit(name: "B", artist: nil, joinPhrase: ""),
            MBArtistCredit(name: "C", artist: nil, joinPhrase: nil)
        ]

        XCTAssertEqual(MBTextFormatter.artistLine(from: credits), "A, BC")
    }
}
