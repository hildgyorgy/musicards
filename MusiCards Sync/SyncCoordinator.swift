import Foundation

@MainActor
protocol SyncTransfer: Sendable {
    func preview(onOutput: @escaping @Sendable ([String]) -> Void) async throws -> SyncPreview
    func invalidateLibraryIndex(onOutput: @escaping @Sendable ([String]) -> Void) async throws
    func sync(maximumDeletions: Int?, onOutput: @escaping @Sendable ([String]) -> Void) async throws
    func publishLibraryIndex(onOutput: @escaping @Sendable ([String]) -> Void) async throws
}

extension SyncEngine: SyncTransfer {}

@MainActor
struct SyncCoordinator {
    struct CheckResult {
        let preview: SyncPreview
        let onlineOnlyModifiedFileCount: Int
    }

    enum Event {
        case generatingIndex
        case indexGenerated(LocalLibraryManifestGenerationSummary)
        case recheckingPreview
        case previewRechecked(SyncPreview)
        case approvalRequired(CheckResult)
        case invalidatingIndex
        case indexInvalidated
        case transferring
        case transferFinished
        case publishingIndex
        case verifying
        case verified(SyncPreview)
    }

    let transfer: any SyncTransfer
    let sourceDirectory: String
    let requireSourceAudio: () async throws -> Void
    let validateRsync: () async throws -> Void
    let generateIndex: () async throws -> LocalLibraryManifestGenerationSummary
    let approvalIsCurrent: () -> Bool

    func check(
        onOutput: @escaping @Sendable ([String]) -> Void,
        onPreviewStarted: () -> Void
    ) async throws -> CheckResult {
        try await prepare()
        onPreviewStarted()
        let preview = try await transfer.preview(onOutput: onOutput)
        try Task.checkCancellation()
        return checkResult(for: preview)
    }

    /// Runs the destination-changing workflow after explicit preview approval.
    func run(
        approvedPreview: SyncPreview,
        onOutput: @escaping @Sendable ([String]) -> Void,
        onEvent: (Event) -> Void
    ) async throws {
        try await prepare()

        onEvent(.generatingIndex)
        let index = try await generateIndex()
        try Task.checkCancellation()
        onEvent(.indexGenerated(index))

        try await requireSourceAudio()
        onEvent(.recheckingPreview)
        let freshPreview = try await transfer.preview(onOutput: onOutput)
        try Task.checkCancellation()
        guard approvalIsCurrent() else {
            throw MusicLibraryIndexError("The source or destination selection changed. Run Check again.")
        }

        if freshPreview.hasNewDestructiveChanges(comparedTo: approvedPreview) {
            onEvent(.approvalRequired(checkResult(for: freshPreview)))
            return
        }
        onEvent(.previewRechecked(freshPreview))

        try Task.checkCancellation()
        onEvent(.invalidatingIndex)
        try await transfer.invalidateLibraryIndex(onOutput: onOutput)
        onEvent(.indexInvalidated)

        try Task.checkCancellation()
        onEvent(.transferring)
        try await transfer.sync(
            maximumDeletions: freshPreview.destinationDeletionCount,
            onOutput: onOutput
        )
        onEvent(.transferFinished)

        try Task.checkCancellation()
        onEvent(.publishingIndex)
        try await transfer.publishLibraryIndex(onOutput: onOutput)

        onEvent(.verifying)
        try Task.checkCancellation()
        let verification = try await transfer.preview(onOutput: onOutput)
        try Task.checkCancellation()
        onEvent(.verified(verification))
    }

    private func prepare() async throws {
        try await requireSourceAudio()
        try await validateRsync()
        try Task.checkCancellation()
    }

    private func checkResult(for preview: SyncPreview) -> CheckResult {
        CheckResult(
            preview: preview,
            onlineOnlyModifiedFileCount: OnlineOnlyFileDetector().countOnlineOnlyFiles(
                modifiedPaths: preview.modifiedFiles, sourceDirectory: sourceDirectory
            )
        )
    }
}
