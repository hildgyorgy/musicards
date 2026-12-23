import XCTest
@testable import MusiCards_Sync

@MainActor
final class SyncCoordinatorTests: XCTestCase {
    func testCheckValidatesSourceAndVersionsBeforePreview() async throws {
        let transfer = TransferProbe()
        transfer.previewResult.newFiles = ["track.flac"]
        let lines = RsyncLineBuffer()
        let result = try await makeCoordinator(transfer).check { output in
            lines.append(output)
        } onPreviewStarted: {
            transfer.steps.append("preview started")
        }

        XCTAssertEqual(result.preview.newFiles, ["track.flac"])
        XCTAssertEqual(transfer.steps, ["source", "versions", "preview started", "preview"])
        XCTAssertEqual(lines.drain(), ["preview output"])
    }

    func testCancelledCheckDoesNotReturnPreview() async {
        let transfer = TransferProbe()
        transfer.cancelDuringPreview = true
        let coordinator = makeCoordinator(transfer)
        let task = Task {
            _ = try await coordinator.check(onOutput: { _ in }, onPreviewStarted: {})
        }
        do {
            try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            XCTAssertEqual(transfer.steps, ["source", "versions", "preview"])
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testApprovedSyncInvalidatesTransfersPublishesThenVerifies() async throws {
        let transfer = TransferProbe()
        var sawVerification = false
        try await makeCoordinator(transfer).run(approvedPreview: SyncPreview(), onOutput: { _ in }) {
            if case .verified(let remaining) = $0 {
                sawVerification = true
                XCTAssertFalse(remaining.hasChanges)
            }
        }

        XCTAssertTrue(sawVerification)
        XCTAssertEqual(transfer.maximumDeletions, 0)
        XCTAssertEqual(transfer.steps, [
            "source", "versions", "index", "source", "preview", "invalidate", "transfer", "publish", "preview"
        ])
    }

    func testDeletionLimitUsesFreshPreviewAndPreventsIndexPublication() async throws {
        let transfer = TransferProbe()
        transfer.previewResult.deletedFiles = ["old.flac"]
        transfer.previewResult.deletedFolders = ["old-album/"]
        transfer.previewResult.systemCleanup = [".DS_Store"]
        transfer.transferError = SyncEngine.SyncEngineError.deletionLimitReached
        var approvedPreview = transfer.previewResult
        approvedPreview.deletedFiles.append("already-gone.flac")

        do {
            try await makeCoordinator(transfer).run(
                approvedPreview: approvedPreview, onOutput: { _ in }, onEvent: { _ in }
            )
            XCTFail("Expected the deletion limit to stop the workflow")
        } catch SyncEngine.SyncEngineError.deletionLimitReached {
            XCTAssertEqual(transfer.maximumDeletions, 3)
            XCTAssertEqual(transfer.steps, [
                "source", "versions", "index", "source", "preview", "invalidate", "transfer"
            ])
        }
    }

    func testNewDeletionStopsBeforeDestinationWrites() async throws {
        let transfer = TransferProbe()
        transfer.previewResult.deletedFiles = ["unexpected.flac"]
        var refreshed: SyncPreview?
        try await makeCoordinator(transfer).run(approvedPreview: SyncPreview(), onOutput: { _ in }) {
            if case .approvalRequired(let result) = $0 {
                refreshed = result.preview
            }
        }

        XCTAssertEqual(refreshed?.deletedFiles, ["unexpected.flac"])
        XCTAssertEqual(transfer.steps, ["source", "versions", "index", "source", "preview"])
    }

    func testCancellationDuringIndexingStopsBeforeDestinationWrites() async {
        let transfer = TransferProbe()
        let coordinator = makeCoordinator(transfer, cancelDuringIndex: true)
        let task = Task {
            try await coordinator.run(approvedPreview: SyncPreview(), onOutput: { _ in }, onEvent: { _ in })
        }
        do {
            try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            XCTAssertEqual(transfer.steps, ["source", "versions", "index"])
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    private func makeCoordinator(_ transfer: TransferProbe, cancelDuringIndex: Bool = false) -> SyncCoordinator {
        SyncCoordinator(
            transfer: transfer,
            sourceDirectory: "/unused",
            requireSourceAudio: { transfer.steps.append("source") },
            validateRsync: { transfer.steps.append("versions") },
            generateIndex: {
                transfer.steps.append("index")
                if cancelDuringIndex { withUnsafeCurrentTask { $0?.cancel() } }
                return LocalLibraryManifestGenerationSummary(
                    indexedAlbumCount: 0, indexedTrackCount: 0,
                    missingReleaseMBIDFolderCount: 0, unreadableFolderCount: 0,
                    unreadableFilePaths: [], unreadableDirectoryPaths: [],
                    missingReleaseMBIDFilePaths: [], indexWasUpdated: false
                )
            },
            approvalIsCurrent: { true }
        )
    }

    @MainActor
    private final class TransferProbe: SyncTransfer {
        var steps: [String] = []
        var previewResult = SyncPreview()
        var cancelDuringPreview = false
        var maximumDeletions: Int?
        var transferError: Error?

        func preview(onOutput: @escaping @Sendable ([String]) -> Void) async throws -> SyncPreview {
            steps.append("preview")
            onOutput(["preview output"])
            if cancelDuringPreview { withUnsafeCurrentTask { $0?.cancel() } }
            return previewResult
        }

        func invalidateLibraryIndex(onOutput: @escaping @Sendable ([String]) -> Void) async throws {
            steps.append("invalidate")
        }

        func sync(maximumDeletions: Int?, onOutput: @escaping @Sendable ([String]) -> Void) async throws {
            steps.append("transfer")
            self.maximumDeletions = maximumDeletions
            if let transferError { throw transferError }
        }

        func publishLibraryIndex(onOutput: @escaping @Sendable ([String]) -> Void) async throws {
            steps.append("publish")
        }
    }
}
