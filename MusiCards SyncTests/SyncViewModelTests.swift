import XCTest
@testable import MusiCards_Sync

final class SyncViewModelTests: XCTestCase {
    private var suiteName: String!
    private var userDefaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "MusiCardsSyncTests.\(UUID().uuidString)"
        userDefaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        userDefaults.removePersistentDomain(forName: suiteName)
        userDefaults = nil
        suiteName = nil
        super.tearDown()
    }

    @MainActor
    func testCheckRequiresASelectedSource() {
        let model = makeModel()

        XCTAssertFalse(model.canCheck)

        model.selectSource(path: "/tmp/Music")

        XCTAssertFalse(model.canCheck)

        model.addRemoteDestination(remoteDestination())

        XCTAssertTrue(model.canCheck)
        XCTAssertEqual(model.configuration.sourcePath, "/tmp/Music/")
    }

    @MainActor
    func testCheckRequiresASelectedDestination() {
        let model = makeModel()
        model.selectSource(path: "/tmp/Music")

        XCTAssertEqual(model.configuration.destination, .unconfigured)
        XCTAssertFalse(model.canCheck)
    }

    @MainActor
    func testUnsupportedLocalRsyncDisablesCheck() {
        let model = makeModel()
        model.selectSource(path: "/tmp/Music")
        model.localRsyncStatus = .tooOld(
            RsyncVersionInfo(
                version: RsyncVersion(major: 3, minor: 1, patch: 3),
                displayLine: "rsync version 3.1.3",
                supportsIconv: true
            )
        )

        XCTAssertFalse(model.canCheck)
        XCTAssertTrue(model.localRsyncStatusIsError)
        XCTAssertTrue(model.localRsyncVersionText.contains("requires 3.2.6"))
    }

    @MainActor
    func testRemoteRsyncStatusShowsVersionAndDestination() {
        let model = makeModel()
        model.remoteRsyncStatus = .available(
            destinationName: "CasaOS – RPi 4",
            info: RsyncVersionInfo(
                version: RsyncVersion(major: 3, minor: 2, patch: 7),
                displayLine: "rsync version 3.2.7 protocol version 32",
                supportsIconv: true
            )
        )

        XCTAssertEqual(
            model.remoteRsyncVersionText,
            "Remote  rsync version 3.2.7 protocol version 32 · CasaOS – RPi 4"
        )
        XCTAssertFalse(model.remoteRsyncStatusIsError)
    }

    @MainActor
    func testLocalDestinationHidesRemoteRsyncStatus() {
        let model = makeModel()

        model.selectLocalDestination(path: "/tmp/Destination")

        XCTAssertNil(model.remoteRsyncVersionText)
    }

    @MainActor
    func testUnsafeDestinationSelectionKeepsPreviousLocalFolder() throws {
        let folders = try makeSyncFolders()
        defer { try? FileManager.default.removeItem(at: folders.root) }
        let model = makeModel()
        model.selectLocalDestination(path: folders.destination.path)
        let previous = model.configuration.destination
        XCTAssertNil(model.destinationSelectionError)

        model.selectLocalDestination(path: "/")
        XCTAssertEqual(model.configuration.destination, previous)
        XCTAssertEqual(model.destinationSelectionError,
                       SyncConfigurationValidator.ValidationError.localVolumeRoot.errorDescription)
    }

    @MainActor
    func testOverlappingLocalPathsStopBeforeCheckStarts() {
        let model = makeModel()
        model.selectSource(path: "/Volumes/Music")
        model.selectLocalDestination(path: "/Volumes/Music")

        model.checkSync()

        XCTAssertFalse(model.isChecking)
        XCTAssertEqual(
            model.errorMessage,
            "Source and local destination must be different folders."
        )
    }

    @MainActor
    func testSyncStatusDistinguishesVerificationFailure() {
        let model = makeModel()
        model.syncProgress = 1
        model.syncPhase = .verificationFailed

        XCTAssertEqual(
            model.syncStatusText,
            "Synchronization completed — verification failed"
        )
    }

    @MainActor
    func testStoppedSyncKeepsPreviewAndDisplaysOnlyCompletedSummary() {
        let model = makeModel()
        model.preview.newFiles = (1...10).map { "track-\($0).m4a" }
        model.hasChecked = true
        model.syncCompletedSummary = SyncSummary(
            newFiles: 3,
            modifiedFiles: 1,
            newFolders: 2,
            deletedFiles: 0,
            deletedFolders: 0,
            systemCleanup: 1
        )
        model.syncCompletedFileCount = 3
        model.syncTotalFileCount = 10
        model.libraryIndexSyncSummary = LibraryIndexSyncSummary(
            indexGenerated: true,
            previousIndexRemoved: true,
            newIndexPublished: false,
            musicBrainzReadyAlbumCount: 35,
            totalAlbumCount: 1_250
        )
        model.syncPhase = .synchronizationStopped

        XCTAssertEqual(model.preview.newFiles.count, 10)
        XCTAssertEqual(
            model.displayedSyncSummary,
            model.syncCompletedSummary
        )
        XCTAssertEqual(model.syncFileProgressText, "3 files completed")
        XCTAssertEqual(
            model.displayedLibraryIndexSyncSummary,
            LibraryIndexSyncSummary(
                indexGenerated: true,
                previousIndexRemoved: true,
                newIndexPublished: false,
                musicBrainzReadyAlbumCount: 35,
                totalAlbumCount: 1_250
            )
        )
        XCTAssertFalse(model.canSync)

        model.syncPhase = .completed

        XCTAssertEqual(
            model.displayedSyncSummary,
            model.syncCompletedSummary
        )
        XCTAssertEqual(model.preview.newFiles.count, 10)

        model.syncPhase = .synchronizing

        XCTAssertEqual(model.syncFileProgressText, "3 / 10 files")
    }

    @MainActor
    func testLineBufferPreservesOrderAcrossBatches() {
        let buffer = RsyncLineBuffer()

        buffer.append(["one", "two"])
        buffer.append(["three"])

        XCTAssertEqual(buffer.drain(), ["one", "two", "three"])
        XCTAssertTrue(buffer.drain().isEmpty)
    }

    @MainActor
    func testDestinationChangeInvalidatesPreviousPreview() {
        let model = makeModel()
        model.preview.newFiles = ["album/track.m4a"]
        model.hasChecked = true
        model.syncProgress = 0.5

        let destination = remoteDestination()
        model.addRemoteDestination(destination)

        XCTAssertFalse(model.hasChecked)
        XCTAssertFalse(model.preview.hasChanges)
        XCTAssertNil(model.syncProgress)
        XCTAssertEqual(model.configuration.destination, destination)
    }

    @MainActor
    func testPreviouslySelectedRemoteDestinationMigratesIntoProfileStore() {
        let destination = remoteDestination()
        var configuration = SyncConfiguration.defaultConfiguration
        configuration.destination = destination
        SyncConfigurationStore(userDefaults: userDefaults).save(configuration)

        let model = makeModel()

        XCTAssertEqual(model.configuration.destination, destination)
        XCTAssertEqual(model.remoteDestinations, [destination])
        XCTAssertEqual(
            RemoteDestinationStore(userDefaults: userDefaults).load(),
            [destination]
        )
    }

    @MainActor
    func testRemovingSelectedRemoteKeepsNoEndpointInConfiguration() {
        let model = makeModel()
        model.addRemoteDestination(remoteDestination())

        model.removeCurrentRemoteDestination()

        XCTAssertEqual(model.configuration.destination, .unconfigured)
        XCTAssertTrue(model.remoteDestinations.isEmpty)
        XCTAssertFalse(model.canCheck)
    }

    @MainActor
    func testCompletedCheckAllowsIndexOnlySyncWithoutFileChanges() {
        let model = makeModel()
        model.selectSource(path: "/tmp/Music")
        model.hasChecked = true
        model.preview = SyncPreview()

        XCTAssertTrue(model.canSync)
    }

    @MainActor
    func testSyncStopsForDifferentDeletionAtSameCountAndRequiresFreshConfirmation() async throws {
        let folders = try makeSyncFolders()
        defer { try? FileManager.default.removeItem(at: folders.root) }
        let model = makeModel()
        model.selectSource(path: folders.source.path)
        model.selectLocalDestination(path: folders.destination.path)
        let retainedName = "keep.flac"
        let removedFolder = "album"
        let removedName = "\(removedFolder)/other.flac"
        let targetIndex = folders.destination.appendingPathComponent("library.json")
        let original = Data("original destination index".utf8)
        try original.write(to: targetIndex)
        for folder in [folders.source, folders.destination] {
            try FileManager.default.createDirectory(
                at: folder.appendingPathComponent(removedFolder),
                withIntermediateDirectories: false
            )
            try Data().write(to: folder.appendingPathComponent(retainedName))
            try Data().write(to: folder.appendingPathComponent(removedName))
        }
        let earlier = folders.destination.appendingPathComponent("already-approved")
        try FileManager.default.createDirectory(at: earlier, withIntermediateDirectories: false)
        try Data().write(to: earlier.appendingPathComponent("old.flac"))
        model.checkSync()
        try await waitUntil { !model.isChecking }
        XCTAssertEqual(model.preview.deletedFiles, ["already-approved/old.flac"])
        XCTAssertEqual(model.preview.deletedFolders, ["already-approved/"])
        XCTAssertFalse(model.checkLog.isEmpty)

        try FileManager.default.removeItem(at: earlier)
        try FileManager.default.removeItem(at: folders.source.appendingPathComponent(removedFolder))
        model.performSync()
        try await waitUntil { !model.isSyncing }
        XCTAssertEqual(model.preview.deletedFiles, [removedName])
        XCTAssertEqual(model.preview.deletedFolders, ["\(removedFolder)/"])
        XCTAssertTrue(model.errorMessage?.contains("confirm Sync again") == true)
        XCTAssertTrue(model.canSync)
        XCTAssertFalse(model.libraryIndexSyncSummary.previousIndexRemoved)
        XCTAssertEqual(try Data(contentsOf: targetIndex), original)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folders.destination.appendingPathComponent(removedName).path))

        model.performSync()
        try await waitUntil { !model.isSyncing }
        XCTAssertEqual(model.syncPhase, .completed)
        XCTAssertEqual(model.syncCompletedSummary.deletedFiles, 1)
        XCTAssertEqual(model.syncCompletedSummary.deletedFolders, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folders.destination.appendingPathComponent(removedFolder).path))
    }

    @MainActor
    func testSyncStopsWhenApprovedNewFileWouldOverwriteDestination() async throws {
        let folders = try makeSyncFolders()
        defer { try? FileManager.default.removeItem(at: folders.root) }
        let model = makeModel()
        model.selectSource(path: folders.source.path)
        model.selectLocalDestination(path: folders.destination.path)
        let sourceTrack = folders.source.appendingPathComponent("new.flac")
        let destinationTrack = folders.destination.appendingPathComponent("new.flac")
        let targetIndex = folders.destination.appendingPathComponent("library.json")
        let original = Data("destination contents".utf8)
        try Data().write(to: sourceTrack)
        try original.write(to: targetIndex)
        model.checkSync()
        try await waitUntil { !model.isChecking }
        XCTAssertEqual(model.preview.newFiles, ["new.flac"])

        try original.write(to: destinationTrack)
        model.performSync()
        try await waitUntil { !model.isSyncing }
        XCTAssertEqual(model.preview.modifiedFiles, ["new.flac"])
        XCTAssertTrue(model.errorMessage?.contains("confirm Sync again") == true)
        XCTAssertFalse(model.libraryIndexSyncSummary.previousIndexRemoved)
        XCTAssertEqual(try Data(contentsOf: destinationTrack), original)
        XCTAssertEqual(try Data(contentsOf: targetIndex), original)
    }

    @MainActor
    func testEmptySourceBlocksCheckAndSyncButAllowsStandaloneIndex() async throws {
        let folders = try makeSyncFolders()
        defer { try? FileManager.default.removeItem(at: folders.root) }
        let model = makeModel()
        model.selectSource(path: folders.source.path)
        model.selectLocalDestination(path: folders.destination.path)
        let targetIndex = folders.destination.appendingPathComponent("library.json")
        let targetTrack = folders.destination.appendingPathComponent("keep.flac")
        let original = Data("destination contents".utf8)
        try original.write(to: targetIndex)
        try original.write(to: targetTrack)

        model.checkSync()
        try await waitUntil { !model.isChecking }
        XCTAssertFalse(model.hasChecked)
        XCTAssertTrue(model.errorMessage?.contains("no supported audio files") == true)

        model.createSourceLibraryIndex()
        try await waitUntil { !model.isIndexingSource }
        XCTAssertNil(model.errorMessage)
        XCTAssertNotNil(model.sourceIndexSummary)

        // Even an untagged file makes the source eligible for a dry run.
        let track = folders.source.appendingPathComponent("untagged.flac")
        try Data().write(to: track)
        model.checkSync()
        try await waitUntil { !model.isChecking }
        XCTAssertTrue(model.canSync)

        try FileManager.default.removeItem(at: track)
        model.performSync()
        try await waitUntil { !model.isSyncing }
        XCTAssertEqual(model.syncPhase, .synchronizationFailed)
        XCTAssertTrue(model.errorMessage?.contains("no supported audio files") == true)
        XCTAssertEqual(try Data(contentsOf: targetIndex), original)
        XCTAssertEqual(try Data(contentsOf: targetTrack), original)
    }

    @MainActor
    func testStoppingSyncTerminatesIndexWorkerBeforeDestinationChanges() async throws {
        try await checkIndexWorkerStops(whileQuitting: false)
    }

    @MainActor
    func testQuittingWaitsForActiveSyncBeforeDestinationChanges() async throws {
        try await checkIndexWorkerStops(whileQuitting: true)
    }

    @MainActor
    private func checkIndexWorkerStops(whileQuitting: Bool) async throws {
        let folders = try makeSyncFolders()
        defer { try? FileManager.default.removeItem(at: folders.root) }
        let worker = folders.root.appendingPathComponent("worker")
        let marker = folders.root.appendingPathComponent("worker-pid")
        let script = """
        #!/bin/sh
        printf '%s\\n' "$$" > "\(marker.path)"
        exec /bin/sleep 30

        """
        try Data(script.utf8).write(to: worker)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: worker.path)
        let model = makeModel(metadataWorker: MetadataWorkerClient(executableURL: worker))
        model.selectSource(path: folders.source.path)
        model.selectLocalDestination(path: folders.destination.path)
        try Data().write(to: folders.source.appendingPathComponent("track.flac"))
        let targetIndex = folders.destination.appendingPathComponent("library.json")
        let original = Data("original index".utf8)
        try original.write(to: targetIndex)

        model.checkSync()
        try await waitUntil { !model.isChecking }
        XCTAssertTrue(model.canSync)
        model.performSync()
        defer { model.stopCurrentOperation() }
        try await waitUntil { FileManager.default.fileExists(atPath: marker.path) }
        let pid = try XCTUnwrap(pid_t(String(contentsOf: marker, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        XCTAssertEqual(kill(pid, 0), 0)
        XCTAssertEqual(model.syncPhase, .generatingIndex)

        XCTAssertTrue(model.hasWorkToFinish)
        if whileQuitting {
            await model.stopAndWaitForQuit()
            XCTAssertFalse(model.isSyncing)
        } else {
            model.stopCurrentOperation()
        }
        try await waitUntil { !model.isSyncing && kill(pid, 0) != 0 }

        XCTAssertEqual(model.syncPhase, .synchronizationStopped)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.libraryIndexSyncSummary.previousIndexRemoved)
        XCTAssertEqual(try Data(contentsOf: targetIndex), original)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: folders.destination.appendingPathComponent("track.flac").path
        ))
    }

    @MainActor
    func testUnavailableLocalDestinationIsNotOfferedAndInvalidatesPreview() {
        let model = makeModel()
        let missingPath = "/Volumes/Missing-\(UUID().uuidString)"

        model.selectLocalDestination(path: missingPath)
        model.preview.newFiles = ["album/track.m4a"]
        model.hasChecked = true

        XCTAssertFalse(
            model.destinationOptions.contains(model.configuration.destination)
        )

        model.localVolumesDidChange()

        XCTAssertFalse(model.hasChecked)
        XCTAssertFalse(model.preview.hasChanges)
        XCTAssertTrue(
            model.errorMessage?.contains(
                "local destination folder is not available"
            ) == true
        )
    }

    @MainActor
    func testConfirmationMentionsDestinationDeletions() {
        let model = makeModel()
        model.preview.deletedFiles = ["old.m4a", "other.m4a"]
        model.preview.deletedFolders = ["old-album/"]

        XCTAssertTrue(
            model.syncConfirmationMessage.contains(
                "2 file(s) and 1 folder(s) will be deleted"
            )
        )
    }

    @MainActor
    private func makeSyncFolders() throws -> (root: URL, source: URL, destination: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = root.appendingPathComponent("Source")
        let destination = root.appendingPathComponent("Destination")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        return (root, source, destination)
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw WaitError.timeout }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private enum WaitError: Error {
        case timeout
    }

    @MainActor
    private func makeModel(metadataWorker: MetadataWorkerClient = MetadataWorkerClient()) -> SyncViewModel {
        let model = SyncViewModel(
            configurationStore: SyncConfigurationStore(userDefaults: userDefaults),
            remoteDestinationStore: RemoteDestinationStore(
                userDefaults: userDefaults
            ),
            metadataWorker: metadataWorker
        )

        model.localRsyncStatus = .available(
            RsyncVersionInfo(
                version: RsyncVersion(major: 3, minor: 4, patch: 4),
                displayLine: "rsync version 3.4.4",
                supportsIconv: true
            )
        )

        return model
    }

    @MainActor
    private func remoteDestination() -> DestinationProfile {
        DestinationProfile(
            name: "Test server",
            kind: .remote,
            user: "music",
            host: "server.local",
            path: "/srv/music/"
        )
    }
}
