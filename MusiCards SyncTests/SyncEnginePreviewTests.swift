import XCTest
@testable import MusiCards_Sync

final class SyncEnginePreviewTests: XCTestCase {

    func testCancellingRsyncWaitsForItsLocalTransportChild() async throws {
        let manager = FileManager.default
        let fixture = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = fixture.appendingPathComponent("source")
        let destination = fixture.appendingPathComponent("destination")
        try manager.createDirectory(at: source, withIntermediateDirectories: true)
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: fixture) }

        let executable = fixture.appendingPathComponent("rsync")
        let marker = fixture.appendingPathComponent("transport-pid")
        let script = """
        #!/bin/sh
        trap '' TERM
        /bin/sleep 15 &
        child=$!
        printf '%s\\n' "$child" > "\(marker.path).tmp"
        /bin/mv "\(marker.path).tmp" "\(marker.path)"
        wait "$child"

        """
        try Data(script.utf8).write(to: executable)
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let engine = SyncEngine(configuration: SyncConfiguration(
            sourcePath: source.path + "/",
            destination: DestinationProfile(name: "Disposable test", kind: .local, path: destination.path + "/"),
            sshKeyPath: "/unused"
        ), rsyncExecutableURL: executable)
        let task = Task { try await engine.preview() }
        defer { engine.cancel() }

        let deadline = ContinuousClock.now + .seconds(5)
        while !manager.fileExists(atPath: marker.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let pid = try XCTUnwrap(pid_t(String(contentsOf: marker, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        XCTAssertEqual(kill(pid, 0), 0)

        engine.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch SyncEngine.SyncEngineError.cancelled {
            XCTAssertEqual(kill(pid, 0), -1)
            XCTAssertLessThan(ContinuousClock.now, deadline)
        }
    }

    func testBundledRsyncPreservesUnicodeInPreviewAndCopiedFiles() async throws {
        let manager = FileManager.default
        let fixture = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = fixture.appendingPathComponent("source")
        let destination = fixture.appendingPathComponent("destination")
        try manager.createDirectory(at: source, withIntermediateDirectories: true)
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: fixture) }
        let name = "Árvíztűrő ősz.flac"
        let decomposedName = name.decomposedStringWithCanonicalMapping
        let contents = Data("fixture".utf8)
        try contents.write(to: source.appendingPathComponent(decomposedName))
        let engine = SyncEngine(configuration: SyncConfiguration(
            sourcePath: source.path + "/",
            destination: DestinationProfile(name: "Disposable test", kind: .local, path: destination.path + "/"),
            sshKeyPath: "/unused"
        ))
        let preview = try await engine.preview()
        XCTAssertEqual(preview.newFiles, [name])
        try await engine.sync()
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent(name)), contents)
        let nextPreview = try await engine.preview()
        XCTAssertFalse(nextPreview.hasChanges)
        try await engine.sync()
        let verification = try await engine.preview()
        XCTAssertFalse(verification.hasChanges)
    }

    func testPreviewMatchesLinkAndTypeChangesInBundledRsyncRun() async throws {
        let manager = FileManager.default
        let fixture = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = fixture.appendingPathComponent("source")
        let destination = fixture.appendingPathComponent("destination")
        try manager.createDirectory(at: source, withIntermediateDirectories: true)
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: fixture) }

        func writeFile(_ name: String, in folder: URL) throws {
            try Data("fixture".utf8).write(to: folder.appendingPathComponent(name))
        }
        func makeFolder(_ name: String, in folder: URL) throws {
            try manager.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: false)
        }
        func link(_ name: String, in folder: URL, to target: String = "track.flac") throws {
            try manager.createSymbolicLink(atPath: folder.appendingPathComponent(name).path, withDestinationPath: target)
        }

        try writeFile("track.flac", in: source)
        try link("új | link", in: source)
        try link("updated-link", in: source)
        try link("updated-link", in: destination, to: "old-target")
        try link("file-to-link", in: source)
        try writeFile("file-to-link", in: destination)
        try link("folder-to-link", in: source)
        try makeFolder("folder-to-link", in: destination)
        try writeFile("folder-to-link/old.flac", in: destination)
        try writeFile("link-to-file", in: source)
        try link("link-to-file", in: destination)
        try writeFile("folder-to-file", in: source)
        try makeFolder("folder-to-file", in: destination)
        try makeFolder("file-to-folder", in: source)
        try writeFile("file-to-folder", in: destination)
        try makeFolder("link-to-folder", in: source)
        try link("link-to-folder", in: destination)

        let engine = SyncEngine(configuration: SyncConfiguration(
            sourcePath: source.path + "/",
            destination: DestinationProfile(name: "Disposable test", kind: .local, path: destination.path + "/"),
            sshKeyPath: "/unused"
        ))
        let preview = try await engine.preview()
        XCTAssertTrue(preview.hasChanges)
        XCTAssertEqual(preview.newLinks, ["új | link"])
        XCTAssertEqual(preview.modifiedLinks, ["updated-link"])
        XCTAssertEqual(Set(preview.typeChanges), [
            "file-to-link", "folder-to-link", "link-to-file", "folder-to-file",
            "file-to-folder/", "link-to-folder/"
        ])
        XCTAssertEqual(preview.newFiles, ["track.flac"])
        XCTAssertTrue(preview.newFolders.isEmpty)
        XCTAssertEqual(preview.deletedFiles, ["folder-to-link/old.flac"])
        XCTAssertEqual(try manager.destinationOfSymbolicLink(atPath: destination
            .appendingPathComponent("updated-link").path), "old-target")
        XCTAssertTrue(manager.fileExists(atPath: destination.appendingPathComponent("folder-to-link/old.flac").path))

        let lines = RsyncLineBuffer()
        try await engine.sync(maximumDeletions: preview.destinationDeletionCount) { lines.append($0) }
        let completionParser = RsyncCompletedItemParser()
        var tracker = RsyncProgressTracker(preview: preview)
        for line in lines.drain() {
            if let record = completionParser.parse(line) {
                _ = tracker.recordCompletion(record)
            }
        }
        XCTAssertEqual(tracker.completedSummary, tracker.plannedSummary)
        for name in ["új | link", "updated-link", "file-to-link", "folder-to-link"] {
            XCTAssertEqual(try manager.destinationOfSymbolicLink(atPath: destination.appendingPathComponent(name).path), "track.flac")
        }
        for name in ["link-to-file", "folder-to-file"] {
            XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent(name)), Data("fixture".utf8))
        }
        for name in ["file-to-folder", "link-to-folder"] {
            XCTAssertTrue(try destination.appendingPathComponent(name)
                .resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true)
        }
        let verification = try await engine.preview()
        XCTAssertFalse(verification.hasChanges)
    }

    func testTransferCapsDeletionsWhenDestinationChangesAfterPreview() async throws {
        let manager = FileManager.default
        let fixture = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = fixture.appendingPathComponent("source")
        let destination = fixture.appendingPathComponent("destination")
        try manager.createDirectory(at: source, withIntermediateDirectories: true)
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: fixture) }

        let track = Data("track".utf8)
        try track.write(to: source.appendingPathComponent("track.flac"))
        let extra = destination.appendingPathComponent("late.flac")
        let engine = SyncEngine(configuration: SyncConfiguration(
            sourcePath: source.path + "/",
            destination: DestinationProfile(name: "Disposable test", kind: .local, path: destination.path + "/"),
            sshKeyPath: "/unused"
        ))

        let preview = try await engine.preview()
        XCTAssertEqual(preview.destinationDeletionCount, 0)
        try track.write(to: extra)
        do {
            try await engine.sync(maximumDeletions: preview.destinationDeletionCount)
            XCTFail("Expected rsync to report the deletion limit")
        } catch SyncEngine.SyncEngineError.deletionLimitReached {
            XCTAssertTrue(manager.fileExists(atPath: extra.path))
        }

        let updatedPreview = try await engine.preview()
        XCTAssertEqual(updatedPreview.deletedFiles, ["late.flac"])
        try await engine.sync(maximumDeletions: updatedPreview.destinationDeletionCount)
        XCTAssertFalse(manager.fileExists(atPath: extra.path))
    }

    func testParsePreviewClassifiesRsyncChanges() {
        let output = """
        >f+++++++++|album/new-track.m4a
        <f.s.......|album/modified-track.m4a
        cd+++++++++|album/new-folder/
        *deleting|album/old-track.m4a
        *deleting|album/old-folder/
        *deleting|album/.DS_Store
        *deleting|album/._cover.jpg
        """

        let preview = RsyncPreviewParser().parse(output)

        XCTAssertEqual(preview.newFiles, ["album/new-track.m4a"])
        XCTAssertEqual(preview.modifiedFiles, ["album/modified-track.m4a"])
        XCTAssertEqual(preview.newFolders, ["album/new-folder/"])
        XCTAssertEqual(preview.deletedFiles, ["album/old-track.m4a"])
        XCTAssertEqual(preview.deletedFolders, ["album/old-folder/"])
        XCTAssertEqual(
            preview.systemCleanup,
            ["album/.DS_Store", "album/._cover.jpg"]
        )
        XCTAssertEqual(preview.affectedFileCount, 5)
    }

    func testParsePreviewReportsNoChangesForSummaryOutput() {
        let output = """
        sent 128 bytes  received 64 bytes
        total size is 0  speedup is 0.00 (DRY RUN)
        """

        let preview = RsyncPreviewParser().parse(output)

        XCTAssertFalse(preview.hasChanges)
    }

    func testOnlineOnlyDetectorCountsOnlyDatalessModifiedFiles() {
        let detector = OnlineOnlyFileDetector { path in
            switch path {
            case "/source/online.m4a":
                return OnlineOnlyFileMetadata(
                    isRegularFile: true,
                    isDataless: true
                )
            case "/source/local.m4a":
                return OnlineOnlyFileMetadata(
                    isRegularFile: true,
                    isDataless: false
                )
            default:
                return nil
            }
        }

        XCTAssertEqual(
            detector.countOnlineOnlyFiles(
                modifiedPaths: ["online.m4a", "local.m4a", "missing.m4a"],
                sourceDirectory: "/source"
            ),
            1
        )
    }

    func testOnlineOnlyDetectorDoesNotInferDatalessFromAllocationAlone() {
        let detector = OnlineOnlyFileDetector { _ in
            OnlineOnlyFileMetadata(isRegularFile: true, isDataless: false)
        }

        XCTAssertFalse(detector.isOnlineOnly(path: "/source/sparse.m4a"))
    }

    func testOnlineOnlyDetectorHandlesNoModifiedFiles() {
        let detector = OnlineOnlyFileDetector { _ in
            XCTFail("No metadata lookup should be needed")
            return nil
        }

        XCTAssertEqual(
            detector.countOnlineOnlyFiles(
                modifiedPaths: [],
                sourceDirectory: "/source"
            ),
            0
        )
    }
}
