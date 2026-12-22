import Foundation
import XCTest
@testable import MusiCards

final class MusicBrainzAnnotationFormatterTests: XCTestCase {
    func testFormatsHeadingListAndEmphasis() throws {
        let annotation = "== Notes ==\r\n    * ''Live'' and '''remastered'''\n----\n        [https://example.org]"
        let formatted = try XCTUnwrap(MusicBrainzAnnotationFormatter.format(annotation))
        XCTAssertEqual(String(formatted.characters), "Notes\n• Live and remastered\n────────\n[https://example.org]")
        XCTAssertTrue(formatted.runs.contains { $0.inlinePresentationIntent == .emphasized })
        XCTAssertTrue(formatted.runs.contains { $0.inlinePresentationIntent == .stronglyEmphasized })
        XCTAssertTrue(formatted.runs.contains { $0.inlinePresentationIntent == .code })
        XCTAssertTrue(formatted.runs.compactMap(\.link).isEmpty)
    }

    func testBracketedAndBareWebLinksKeepTheirDestinations() throws {
        let annotation = "[https://example.org/a|Credits], [http://example.org/b] and https://example.org/c. &#91;unknown&#93;"
        let formatted = try XCTUnwrap(MusicBrainzAnnotationFormatter.format(annotation))
        XCTAssertEqual(String(formatted.characters), "Credits, http://example.org/b and https://example.org/c. [unknown]")
        XCTAssertEqual(formatted.runs.compactMap { $0.link?.absoluteString }, [
            "https://example.org/a", "http://example.org/b", "https://example.org/c"
        ])
        XCTAssertNil(MusicBrainzAnnotationFormatter.format("  \n"))
    }
}
