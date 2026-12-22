import XCTest
@testable import MusiCards_Sync

final class RsyncFileProgressTests: XCTestCase {
    private let parser = RsyncCompletedItemParser()

    func testParsesCompletedFileAndRemovesInternalByteField() {
        XCTAssertEqual(
            parser.parse(">f+++++++++|album/track.m4a|12345"),
            RsyncCompletedItemRecord(
                path: "album/track.m4a",
                displayLine: ">f+++++++++|album/track.m4a"
            )
        )
    }

    func testParserPreservesPipeCharactersInsidePath() {
        XCTAssertEqual(
            parser.parse(">f+++++++++|album/a|b.m4a|987"),
            RsyncCompletedItemRecord(
                path: "album/a|b.m4a",
                displayLine: ">f+++++++++|album/a|b.m4a"
            )
        )
    }

    func testParserRejectsPreviewAndInvalidByteSuffix() {
        XCTAssertNil(parser.parse(">f+++++++++|album/track.m4a"))
        XCTAssertNil(parser.parse(">f+++++++++|album/track.m4a|unknown"))
    }

    func testDestructivePreviewComparisonPreservesExactDeletionPaths() {
        let parser = RsyncPreviewParser()
        let approved = parser.parse("*deleting  |album/*deleting.flac")
        let fresh = parser.parse("*deleting  |album/*deleting.flac ")

        XCTAssertEqual(approved.deletedFiles, ["album/*deleting.flac"])
        XCTAssertEqual(fresh.deletedFiles, ["album/*deleting.flac "])
        XCTAssertTrue(fresh.hasNewDestructiveChanges(comparedTo: approved))
        XCTAssertFalse(approved.hasNewDestructiveChanges(comparedTo: approved))
    }

    func testTrackerBuildsCompletedAndPlannedSummaries() throws {
        var preview = SyncPreview()
        preview.newFiles = ["new.m4a"]
        preview.modifiedFiles = ["modified.m4a"]
        preview.newFolders = ["new-album/"]
        preview.deletedFiles = ["old.m4a"]
        preview.deletedFolders = ["old-album/"]
        preview.systemCleanup = ["._cover.jpg"]

        var tracker = RsyncProgressTracker(preview: preview)

        func record(_ line: String) throws -> Bool {
            tracker.recordCompletion(try XCTUnwrap(parser.parse(line)))
        }

        XCTAssertTrue(try record(">f+++++++++|new.m4a|100"))
        XCTAssertTrue(try record("cd+++++++++|new-album/|0"))
        XCTAssertTrue(try record("*deleting  |._cover.jpg|0"))
        XCTAssertFalse(try record(">f+++++++++|new.m4a|100"))
        XCTAssertTrue(try record(">f+++++++++|unplanned.m4a|100"))
        XCTAssertEqual(tracker.completedCount, 3)
        XCTAssertEqual(tracker.totalCount, 4)
        XCTAssertEqual(tracker.progress, 0.75)
        XCTAssertEqual(
            tracker.completedSummary,
            SyncSummary(
                newFiles: 2,
                modifiedFiles: 0,
                newFolders: 1,
                deletedFiles: 0,
                deletedFolders: 0,
                systemCleanup: 1
            )
        )
        XCTAssertEqual(tracker.plannedSummary, SyncSummary(preview: preview))
    }
}
