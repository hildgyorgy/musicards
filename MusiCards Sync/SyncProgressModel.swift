import Foundation
import Observation

nonisolated final class RsyncLineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var pendingLines: [String] = []

    func append(_ lines: [String]) {
        guard !lines.isEmpty else { return }

        lock.lock()
        pendingLines.append(contentsOf: lines)
        lock.unlock()
    }

    func drain() -> [String] {
        lock.lock()
        defer { lock.unlock() }

        let lines = pendingLines
        pendingLines.removeAll(keepingCapacity: true)
        return lines
    }
}

nonisolated struct SyncLog {
    static let lineLimit = 2_000

    private(set) var lines: [String] = []
    private(set) var omittedCount = 0

    var totalCount: Int { omittedCount + lines.count }

    mutating func append(_ batch: [String]) {
        let overflow = max(0, lines.count + batch.count - Self.lineLimit)
        let removed = min(overflow, lines.count)
        lines.removeFirst(removed)
        lines.append(contentsOf: batch.dropFirst(overflow - removed))
        omittedCount += overflow
    }

    func section(startingAt offset: Int) -> SyncLog {
        var section = SyncLog()
        section.lines = Array(lines.dropFirst(max(0, offset - omittedCount)))
        section.omittedCount = max(0, omittedCount - offset)
        return section
    }
}

@MainActor
@Observable
final class SyncProgressModel {
    var title = ""
    private(set) var log = SyncLog()
    var isPresented = false
    private(set) var checkLog = SyncLog()
    var fraction: Double?
    var completedFileCount = 0
    var totalFileCount = 0
    var completedSummary = SyncSummary()
    var indexSummary = LibraryIndexSyncSummary()

    @ObservationIgnored private let completedItemParser = RsyncCompletedItemParser()
    @ObservationIgnored private var progressTracker = RsyncProgressTracker()
    @ObservationIgnored private var recheckLogStart = 0

    func start(title: String, lines: [String] = []) {
        self.title = title
        log = SyncLog()
        log.append(lines)
        recheckLogStart = 0
        isPresented = true
    }

    func appendLog(_ line: String) {
        log.append([line])
    }

    func clearCheckLog() {
        checkLog = SyncLog()
    }

    func startPreviewRecheck() {
        title = "Rechecking the approved preview…"
        recheckLogStart = log.totalCount
        appendLog("— Rechecking destination changes —")
    }

    func saveCheckLog(recheck: Bool = false) {
        checkLog = recheck ? log.section(startingAt: recheckLogStart) : log
    }

    func prepareFileProgress(preview: SyncPreview) {
        progressTracker = RsyncProgressTracker(preview: preview)
        totalFileCount = progressTracker.totalCount
        fraction = totalFileCount > 0 ? 0 : nil
    }

    func completeFileProgress() {
        fraction = totalFileCount > 0 ? 1 : nil
    }

    func resetFileProgress() {
        progressTracker = RsyncProgressTracker()
        completedFileCount = 0
        totalFileCount = 0
        completedSummary = SyncSummary()
        indexSummary = LibraryIndexSyncSummary()
        fraction = nil
    }

    func fileProgressText(for syncPhase: SyncOperationPhase) -> String? {
        guard totalFileCount > 0 else { return nil }

        switch syncPhase {
        case .preparing, .generatingIndex, .invalidatingIndex, .synchronizing, .publishingIndex:
            return "\(completedFileCount) / \(totalFileCount) files"
        case .verifying,
             .completed,
             .completedWithRemainingChanges,
             .synchronizationStopped,
             .verificationStopped,
             .synchronizationFailed,
             .verificationFailed:
            return "\(completedFileCount) files completed"
        case .idle:
            return nil
        }
    }

    func consume(
        _ lines: [String],
        tracksFileProgress: Bool
    ) {
        guard !lines.isEmpty else { return }

        guard tracksFileProgress else {
            log.append(lines)
            return
        }

        var logLines: [String] = []
        logLines.reserveCapacity(lines.count)

        for line in lines {
            guard let record = completedItemParser.parse(line) else {
                logLines.append(line)
                continue
            }

            logLines.append(record.displayLine)

            guard progressTracker.recordCompletion(record) else {
                continue
            }

            completedSummary = progressTracker.completedSummary
            completedFileCount = progressTracker.completedCount
            fraction = progressTracker.progress
        }

        log.append(logLines)
    }

    func appendIndexWarnings(_ summary: LocalLibraryManifestGenerationSummary) {
        if let warning = summary.warningMessage { appendLog(warning) }
        log.append(summary.unreadableFilePaths.map { "Skipped audio file: \($0)" })
        log.append(summary.unreadableDirectoryPaths.map { "Skipped unreadable folder: \($0)" })
        log.append(summary.missingReleaseMBIDFilePaths.map { "Skipped audio file (missing Release MBID): \($0)" })
    }
}
