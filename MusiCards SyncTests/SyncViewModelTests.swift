import XCTest
@testable import MusiCards_Sync

final class SyncViewModelTests: XCTestCase {
    func testRunsInIsolatedHost() {
        XCTAssertTrue(HostedTestProcess.isRunning)
    }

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
        model.rsyncStatus.localRsyncStatus = .tooOld(
            RsyncVersionInfo(
                version: RsyncVersion(major: 3, minor: 1, patch: 3),
                displayLine: "rsync version 3.1.3",
                supportsIconv: true
            )
        )

        XCTAssertFalse(model.canCheck)
        XCTAssertTrue(model.rsyncStatus.localRsyncStatusIsError)
        XCTAssertTrue(model.rsyncStatus.localRsyncVersionText.contains("requires 3.2.6"))
    }

    @MainActor
    func testPairingWaitsForHostApprovalBeforeInstallingAndSaving() async throws {
        let setup = PairingProbe()
        let fingerprint = "SHA256:" + String(repeating: "A", count: 43)
        let profile = remoteDestination()
        let model = makePairingModel(setup: setup) { _ in
            setup.steps.append("probe")
            if !setup.steps.contains("approve") {
                throw SSHInvocation.PairingFailure.unknownHost(fingerprint: fingerprint)
            }
            if !setup.steps.contains("install") {
                throw SSHInvocation.PairingFailure.authenticationRequired
            }
        }

        do {
            try await model.pairAndAddRemoteDestination(profile, password: "fixture-password", approvedHostFingerprint: nil)
            XCTFail("Expected host approval to be required")
        } catch let error as SSHInvocation.PairingFailure {
            XCTAssertEqual(error, .unknownHost(fingerprint: fingerprint))
        }
        XCTAssertEqual(setup.steps, ["key pair", "probe"])
        XCTAssertTrue(model.remoteDestinations.isEmpty)

        try await model.pairAndAddRemoteDestination(profile, password: "fixture-password", approvedHostFingerprint: fingerprint)
        XCTAssertEqual(setup.steps, ["key pair", "probe", "key pair", "approve", "probe", "install", "probe"])
        XCTAssertEqual(setup.approvedFingerprint, fingerprint)
        XCTAssertEqual(setup.installedForFingerprint, fingerprint)
        XCTAssertEqual(model.remoteDestinations, [profile])
        XCTAssertEqual(RemoteDestinationStore(userDefaults: userDefaults).load(), [profile])
    }

    @MainActor
    func testNetworkAndRsyncVersionErrorsDoNotTriggerPasswordSetup() async {
        let failures: [any Error] = [
            SSHInvocation.PairingFailure.network,
            SyncEngine.SyncEngineError.rsyncTooOld(
                location: "remote", found: RsyncVersion(major: 3, minor: 0, patch: 0),
                required: RsyncRequirements.remoteMinimum
            )
        ]
        for expectedError in failures {
            let setup = PairingProbe()
            let model = makePairingModel(setup: setup) { _ in throw expectedError }
            do {
                try await model.pairAndAddRemoteDestination(
                    remoteDestination(), password: "fixture-password", approvedHostFingerprint: nil
                )
                XCTFail("Expected pairing to fail")
            } catch {
                XCTAssertEqual(error.localizedDescription, expectedError.localizedDescription)
            }
            XCTAssertEqual(setup.steps, ["key pair"])
            XCTAssertTrue(model.remoteDestinations.isEmpty)
        }
    }

    @MainActor
    private func makePairingModel(
        setup: PairingProbe, probe: @escaping (SyncEngine) async throws -> Void
    ) -> SyncViewModel {
        SyncViewModel(
            configurationStore: SyncConfigurationStore(userDefaults: userDefaults),
            remoteDestinationStore: RemoteDestinationStore(userDefaults: userDefaults),
            remoteLocationSetupService: setup,
            probeRemoteForPairing: probe
        )
    }

    @MainActor
    private final class PairingProbe: RemoteLocationSettingUp {
        var steps: [String] = []
        var approvedFingerprint: String?
        var installedForFingerprint: String?

        func ensureKeyPair(at privateKeyPath: String) async throws {
            steps.append("key pair")
        }

        func approveHostKey(for profile: DestinationProfile, fingerprint: String) async throws {
            steps.append("approve")
            approvedFingerprint = fingerprint
        }

        func installPublicKey(
            for profile: DestinationProfile, password: String, privateKeyPath: String, fingerprint: String?
        ) async throws {
            steps.append("install")
            installedForFingerprint = fingerprint
        }
    }

    @MainActor
    func testRemoteRsyncStatusShowsVersionAndDestination() {
        let model = makeModel()
        model.rsyncStatus.remoteRsyncStatus = .available(
            destinationName: "CasaOS – RPi 4",
            info: RsyncVersionInfo(
                version: RsyncVersion(major: 3, minor: 2, patch: 7),
                displayLine: "rsync version 3.2.7 protocol version 32",
                supportsIconv: true
            )
        )

        XCTAssertEqual(
            model.rsyncStatus.remoteRsyncVersionText,
            "Remote  rsync version 3.2.7 protocol version 32 · CasaOS – RPi 4"
        )
        XCTAssertFalse(model.rsyncStatus.remoteRsyncStatusIsError)
    }

    @MainActor
    func testLocalDestinationHidesRemoteRsyncStatus() {
        let model = makeModel()

        model.selectLocalDestination(path: "/tmp/Destination")

        XCTAssertNil(model.rsyncStatus.remoteRsyncVersionText)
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
        model.progress.fraction = 1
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
        model.progress.completedSummary = SyncSummary(
            newFiles: 3,
            modifiedFiles: 1,
            newFolders: 2,
            deletedFiles: 0,
            deletedFolders: 0,
            systemCleanup: 1
        )
        model.progress.completedFileCount = 3
        model.progress.totalFileCount = 10
        model.progress.indexSummary = LibraryIndexSyncSummary(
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
            model.progress.completedSummary
        )
        XCTAssertEqual(model.progress.fileProgressText(for: model.syncPhase), "3 files completed")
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
            model.progress.completedSummary
        )
        XCTAssertEqual(model.preview.newFiles.count, 10)

        model.syncPhase = .synchronizing

        XCTAssertEqual(model.progress.fileProgressText(for: model.syncPhase), "3 / 10 files")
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
        model.progress.fraction = 0.5

        let destination = remoteDestination()
        model.addRemoteDestination(destination)

        XCTAssertFalse(model.hasChecked)
        XCTAssertFalse(model.preview.hasChanges)
        XCTAssertNil(model.progress.fraction)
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
    func testLargeDeletionRequiresSecondApprovalAboveOneHundredFiles() async throws {
        for count in [100, 101] {
            let folders = try makeSyncFolders()
            defer { try? FileManager.default.removeItem(at: folders.root) }
            let model = makeModel()
            model.selectSource(path: folders.source.path)
            model.selectLocalDestination(path: folders.destination.path)
            try taggedTrack().write(to: folders.source.appendingPathComponent("source.flac"))
            for index in 0..<count {
                try Data("obsolete".utf8).write(to: folders.destination.appendingPathComponent("old-\(index).flac"))
            }
            model.checkSync()
            await eventually { !model.isChecking && model.canSync }
            XCTAssertEqual(model.preview.deletedFiles.count, count)

            model.performSync()
            if count == 101 {
                XCTAssertTrue(model.showLargeDeletionConfirmation)
                XCTAssertEqual(model.largeDeletionFileCount, count)
                XCTAssertFalse(model.isSyncing)
                XCTAssertTrue(FileManager.default.fileExists(atPath: folders.destination.appendingPathComponent("old-0.flac").path))
                model.cancelLargeDeletion()
                model.confirmLargeDeletion()
                XCTAssertFalse(model.isSyncing)
                model.performSync()
                model.confirmLargeDeletion()
            } else {
                XCTAssertFalse(model.showLargeDeletionConfirmation)
            }
            await eventually { !model.isSyncing && model.syncPhase == .completed }
            XCTAssertEqual(model.progress.completedSummary.deletedFiles, count)
        }
    }

    @MainActor
    func testApprovedSyncCopiesTrackDeletesObsoleteTrackAndPublishesVerifiedIndex() async throws {
        try await checkApprovedSync(destinationHasSyncthing: false)
    }

    @MainActor
    func testApprovedSyncPreservesDestinationSyncthingEntries() async throws {
        try await checkApprovedSync(destinationHasSyncthing: true)
    }

    @MainActor
    private func checkApprovedSync(destinationHasSyncthing: Bool) async throws {
        let manager = FileManager.default
        let folders = try makeSyncFolders()
        defer { try? manager.removeItem(at: folders.root) }
        let model = makeModel()
        model.selectSource(path: folders.source.path)
        model.selectLocalDestination(path: folders.destination.path)

        let syncthingEntries = [".stfolder/marker", ".stignore", ".stversions/archived.flac"]
        let destinationMetadata = Data("destination metadata".utf8)
        for path in syncthingEntries {
            let source = folders.source.appendingPathComponent(path)
            try manager.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("source metadata".utf8).write(to: source)
            if destinationHasSyncthing {
                let destination = folders.destination.appendingPathComponent(path)
                try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try destinationMetadata.write(to: destination)
            }
        }

        let track = taggedTrack()
        try track.write(to: folders.source.appendingPathComponent("new.flac"))
        for folder in [folders.source, folders.destination] {
            try manager.createDirectory(at: folder.appendingPathComponent("album"), withIntermediateDirectories: false)
        }
        try track.write(to: folders.source.appendingPathComponent("album/updated.flac"))
        let updatedTrack = folders.destination.appendingPathComponent("album/updated.flac")
        let oldTrack = Data("old track".utf8)
        try oldTrack.write(to: updatedTrack)
        let obsolete = folders.destination.appendingPathComponent("obsolete.flac")
        let nestedIgnore = folders.destination.appendingPathComponent("album/.stignore")
        for file in [obsolete, nestedIgnore] {
            try Data("obsolete".utf8).write(to: file)
        }
        let targetIndex = folders.destination.appendingPathComponent("library.json")
        let oldIndex = Data("old index".utf8)
        try oldIndex.write(to: targetIndex)

        model.checkSync()
        await eventually { !model.isChecking }
        XCTAssertEqual(model.preview.newFiles, ["new.flac"])
        XCTAssertEqual(model.preview.modifiedFiles, ["album/updated.flac"])
        XCTAssertEqual(Set(model.preview.deletedFiles), ["album/.stignore", "obsolete.flac"])
        XCTAssertTrue(model.preview.newFolders.isEmpty)
        XCTAssertEqual(model.preview.destinationDeletionCount, 2)
        XCTAssertTrue(model.canSync)
        XCTAssertTrue(manager.fileExists(atPath: obsolete.path))
        XCTAssertTrue(manager.fileExists(atPath: nestedIgnore.path))
        XCTAssertFalse(manager.fileExists(atPath: folders.destination.appendingPathComponent("new.flac").path))
        XCTAssertEqual(try Data(contentsOf: updatedTrack), oldTrack)
        XCTAssertEqual(try Data(contentsOf: targetIndex), oldIndex)

        model.performSync()
        await eventually { !model.isSyncing }
        XCTAssertEqual(model.syncPhase, .completed)
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.progress.indexSummary.previousIndexRemoved)
        XCTAssertTrue(model.progress.indexSummary.newIndexPublished)
        XCTAssertEqual(model.progress.completedSummary.newFiles, 1)
        XCTAssertEqual(model.progress.completedSummary.modifiedFiles, 1)
        XCTAssertEqual(model.progress.completedSummary.deletedFiles, 2)
        XCTAssertFalse(manager.fileExists(atPath: obsolete.path))
        XCTAssertFalse(manager.fileExists(atPath: nestedIgnore.path))
        XCTAssertEqual(try Data(contentsOf: folders.destination.appendingPathComponent("new.flac")), track)
        XCTAssertEqual(try Data(contentsOf: updatedTrack), track)
        XCTAssertEqual(try Data(contentsOf: targetIndex), try Data(contentsOf: folders.source.appendingPathComponent("library.json")))
        let index = try await LocalLibraryManifestLoader.load(from: folders.destination)
        XCTAssertEqual(Set(index.files.map(\.relativePath)), ["album/updated.flac", "new.flac"])
        if destinationHasSyncthing {
            for path in syncthingEntries {
                XCTAssertEqual(try Data(contentsOf: folders.destination.appendingPathComponent(path)), destinationMetadata)
            }
        } else {
            for name in [".stfolder", ".stignore", ".stversions"] {
                XCTAssertFalse(manager.fileExists(atPath: folders.destination.appendingPathComponent(name).path))
            }
        }
    }

    @MainActor
    func testFailedTransferLeavesInvalidatedDestinationIndexUnpublished() async throws {
        try await checkInterruptedTransfer(stop: false)
    }

    @MainActor
    func testStopDuringActiveTransferWaitsAndLeavesDestinationIndexUnpublished() async throws {
        try await checkInterruptedTransfer(stop: true)
    }

    @MainActor
    private func checkInterruptedTransfer(stop: Bool) async throws {
        let manager = FileManager.default
        let folders = try makeSyncFolders()
        defer { try? manager.removeItem(at: folders.root) }
        let targetIndex = folders.destination.appendingPathComponent("library.json")
        try Data("stale index".utf8).write(to: targetIndex)
        try taggedTrack().write(to: folders.source.appendingPathComponent("new.flac"))

        let realRsync = try XCTUnwrap(BundledRsync.executableURL())
        try manager.createSymbolicLink(at: folders.root.appendingPathComponent("bundled-rsync"), withDestinationURL: realRsync)
        let marker = folders.root.appendingPathComponent("transfer-pid")
        let executable = folders.root.appendingPathComponent("rsync-fixture")
        let script = """
        #!/bin/sh
        fixture=$(/usr/bin/dirname "$0")
        for argument do
            if [ "$argument" = --no-inc-recursive ]; then
                printf '%s\\n' "$$" > "$fixture/transfer-pid"
                \(stop ? "exec /bin/sleep 30" : "echo 'Simulated transfer failure' >&2; exit 23")
            fi
        done
        exec "$fixture/bundled-rsync" "$@"

        """
        try Data(script.utf8).write(to: executable)
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)

        let model = makeModel(rsyncExecutableURL: executable)
        model.selectSource(path: folders.source.path)
        model.selectLocalDestination(path: folders.destination.path)
        model.checkSync()
        await eventually { !model.isChecking }
        XCTAssertTrue(model.canSync)
        model.performSync()
        defer { model.stopCurrentOperation() }

        if stop {
            var transferPID: pid_t?
            await eventually {
                transferPID = (try? String(contentsOf: marker, encoding: .utf8))
                    .flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                return transferPID != nil
            }
            let pid = try XCTUnwrap(transferPID)
            XCTAssertEqual(model.syncPhase, .synchronizing)
            XCTAssertEqual(kill(pid, 0), 0)
            model.stopCurrentOperation()
            await eventually { !model.isSyncing }
            XCTAssertEqual(kill(pid, 0), -1)
            XCTAssertEqual(model.syncPhase, .synchronizationStopped)
            XCTAssertNil(model.errorMessage)
        } else {
            await eventually { !model.isSyncing }
            XCTAssertEqual(model.syncPhase, .synchronizationFailed)
            XCTAssertTrue(model.errorMessage?.contains("exit code 23") == true)
        }

        XCTAssertTrue(manager.fileExists(atPath: marker.path))
        XCTAssertTrue(model.progress.indexSummary.previousIndexRemoved)
        XCTAssertFalse(model.progress.indexSummary.newIndexPublished)
        XCTAssertFalse(manager.fileExists(atPath: targetIndex.path))
        XCTAssertFalse(manager.fileExists(atPath: folders.destination.appendingPathComponent("new.flac").path))
        let sourceIndex = try await LocalLibraryManifestLoader.load(from: folders.source)
        XCTAssertEqual(sourceIndex.files.map(\.relativePath), ["new.flac"])
    }

    private func taggedTrack() -> Data {
        let comment = Data("MUSICBRAINZ_ALBUMID=aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa".utf8)
        var length = UInt32(comment.count).littleEndian
        var payload = Data([0, 0, 0, 0, 1, 0, 0, 0])
        payload.append(withUnsafeBytes(of: &length) { Data($0) })
        payload.append(comment)
        return Data("fLaC".utf8) + Data([0x84, 0, 0, UInt8(payload.count)]) + payload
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
        await eventually { !model.isChecking }
        XCTAssertEqual(model.preview.deletedFiles, ["already-approved/old.flac"])
        XCTAssertEqual(model.preview.deletedFolders, ["already-approved/"])
        XCTAssertFalse(model.progress.checkLog.lines.isEmpty)

        try FileManager.default.removeItem(at: earlier)
        try FileManager.default.removeItem(at: folders.source.appendingPathComponent(removedFolder))
        model.performSync()
        await eventually { !model.isSyncing }
        XCTAssertEqual(model.preview.deletedFiles, [removedName])
        XCTAssertEqual(model.preview.deletedFolders, ["\(removedFolder)/"])
        XCTAssertTrue(model.errorMessage?.contains("confirm Sync again") == true)
        XCTAssertTrue(model.canSync)
        XCTAssertFalse(model.progress.indexSummary.previousIndexRemoved)
        XCTAssertEqual(try Data(contentsOf: targetIndex), original)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folders.destination.appendingPathComponent(removedName).path))

        model.performSync()
        await eventually { !model.isSyncing }
        XCTAssertEqual(model.syncPhase, .completed)
        XCTAssertEqual(model.progress.completedSummary.deletedFiles, 1)
        XCTAssertEqual(model.progress.completedSummary.deletedFolders, 1)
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
        await eventually { !model.isChecking }
        XCTAssertEqual(model.preview.newFiles, ["new.flac"])

        try original.write(to: destinationTrack)
        model.performSync()
        await eventually { !model.isSyncing }
        XCTAssertEqual(model.preview.modifiedFiles, ["new.flac"])
        XCTAssertTrue(model.errorMessage?.contains("confirm Sync again") == true)
        XCTAssertFalse(model.progress.indexSummary.previousIndexRemoved)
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
        await eventually { !model.isChecking }
        XCTAssertFalse(model.hasChecked)
        XCTAssertTrue(model.errorMessage?.contains("no supported audio files") == true)

        model.createSourceLibraryIndex()
        await eventually { !model.isIndexingSource }
        XCTAssertNil(model.errorMessage)
        XCTAssertNotNil(model.sourceIndexSummary)

        // Even an untagged file makes the source eligible for a dry run.
        let track = folders.source.appendingPathComponent("untagged.flac")
        try Data().write(to: track)
        model.checkSync()
        await eventually { !model.isChecking }
        XCTAssertTrue(model.canSync)

        try FileManager.default.removeItem(at: track)
        model.performSync()
        await eventually { !model.isSyncing }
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
        await eventually { !model.isChecking }
        XCTAssertTrue(model.canSync)
        model.performSync()
        defer { model.stopCurrentOperation() }
        var workerPID: pid_t?
        await eventually {
            workerPID = (try? String(contentsOf: marker, encoding: .utf8))
                .flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            return workerPID != nil
        }
        let pid = try XCTUnwrap(workerPID)
        XCTAssertEqual(kill(pid, 0), 0)
        XCTAssertEqual(model.syncPhase, .generatingIndex)

        XCTAssertTrue(model.hasWorkToFinish)
        if whileQuitting {
            await model.stopAndWaitForQuit()
            XCTAssertFalse(model.isSyncing)
        } else {
            model.stopCurrentOperation()
        }
        await eventually { !model.isSyncing && kill(pid, 0) != 0 }

        XCTAssertEqual(model.syncPhase, .synchronizationStopped)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.progress.indexSummary.previousIndexRemoved)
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
    private func makeModel(
        metadataWorker: MetadataWorkerClient = MetadataWorkerClient(),
        rsyncExecutableURL: URL? = BundledRsync.executableURL()
    ) -> SyncViewModel {
        let model = SyncViewModel(
            configurationStore: SyncConfigurationStore(userDefaults: userDefaults),
            remoteDestinationStore: RemoteDestinationStore(
                userDefaults: userDefaults
            ),
            metadataWorker: metadataWorker,
            rsyncExecutableURL: rsyncExecutableURL
        )

        model.rsyncStatus.localRsyncStatus = .available(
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
