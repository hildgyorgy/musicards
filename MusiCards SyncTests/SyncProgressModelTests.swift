import XCTest
@testable import MusiCards_Sync

@MainActor
final class SyncProgressModelTests: XCTestCase {
    func testRollingLogKeepsNewestLinesAndReportsOnlyOmittedRecheckLines() async {
        let model = SyncProgressModel()
        let limit = SyncLog.lineLimit
        let original = (0..<limit).map { "Original \($0)" }
        model.start(title: "Sync", lines: original)
        model.startPreviewRecheck()
        let updated = (0...limit).map { "Updated \($0)" }
        model.consume(updated, tracksFileProgress: false)
        model.saveCheckLog(recheck: true)

        XCTAssertEqual(model.log.lines, Array(updated.suffix(limit)))
        XCTAssertEqual(model.log.omittedCount, limit + 2)
        XCTAssertEqual(model.checkLog.lines, model.log.lines)
        XCTAssertEqual(model.checkLog.omittedCount, 2)
        model.appendLog("Final line")
        XCTAssertEqual(model.log.lines.last, "Final line")
        XCTAssertEqual(model.log.lines.count, limit)
        XCTAssertEqual(model.log.omittedCount, limit + 3)
        XCTAssertEqual(model.checkLog.lines.last, updated.last)
    }

    func testCountsTransferRecordsAndKeepsVerificationOutputInLog() async {
        let model = SyncProgressModel()
        var preview = SyncPreview()
        preview.newFiles = ["music.flac", "second.flac"]
        model.prepareFileProgress(preview: preview)
        let transferLine = ">f+++++++++|music.flac|190"
        let verificationLine = ">f+++++++++|second.flac"

        model.consume([transferLine, transferLine], tracksFileProgress: true)
        model.consume([verificationLine], tracksFileProgress: false)

        XCTAssertEqual(model.completedFileCount, 1)
        XCTAssertEqual(model.completedSummary.newFiles, 1)
        XCTAssertEqual(model.fraction, 0.5)
        XCTAssertEqual(model.log.lines, [
            ">f+++++++++|music.flac", ">f+++++++++|music.flac", verificationLine
        ])
    }

    func testRecheckSnapshotExcludesEarlierSyncLogAndSurvivesNextOperation() async {
        let model = SyncProgressModel()
        model.start(title: "Check", lines: ["Original Check"])
        model.saveCheckLog()

        model.start(title: "Sync", lines: ["Source index ready"])
        XCTAssertEqual(model.checkLog.lines, ["Original Check"])
        model.startPreviewRecheck()
        model.consume(["Updated preview"], tracksFileProgress: false)
        model.saveCheckLog(recheck: true)
        model.start(title: "Indexing")

        XCTAssertEqual(model.checkLog.lines, ["— Rechecking destination changes —", "Updated preview"])
        XCTAssertTrue(model.log.lines.isEmpty)
    }
}
