import Darwin
import XCTest
@testable import MusiCards_Sync

final class MusicLibraryIndexGeneratorTests: XCTestCase {
    func testPopulatedManifestUsesSortedKeysAndKeepsExistingFileOnRepeat() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        try taggedFLAC(releaseID: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
            .write(to: root.appendingPathComponent("track.flac"))

        let first = try await LocalLibraryManifestGenerator.generate(in: root) { _ in }
        XCTAssertTrue(first.indexWasUpdated)
        XCTAssertEqual(first.indexedTrackCount, 1)

        let manifest = root.appendingPathComponent(LocalLibraryManifestLoader.fileName)
        let bytes = try Data(contentsOf: manifest)
        let albums = try JSONDecoder().decode([LocalLibraryManifestAlbum].self, from: bytes)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]
        XCTAssertEqual(bytes, try encoder.encode(albums))

        let sentinelDate = Date(timeIntervalSince1970: 1_700_000_000)
        try manager.setAttributes([.modificationDate: sentinelDate], ofItemAtPath: manifest.path)
        let second = try await LocalLibraryManifestGenerator.generate(in: root) { _ in }
        XCTAssertFalse(second.indexWasUpdated)
        XCTAssertEqual(try Data(contentsOf: manifest), bytes)
        let attributes = try manager.attributesOfItem(atPath: manifest.path)
        XCTAssertEqual(attributes[.modificationDate] as? Date, sentinelDate)
    }

    func testReportsUnreadableSubfolderAndIndexesReadableSibling() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let blocked = root.appendingPathComponent("Collection/Private", isDirectory: true)
        let readable = root.appendingPathComponent("Collection/Readable", isDirectory: true)
        try manager.createDirectory(at: blocked, withIntermediateDirectories: true)
        defer {
            try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blocked.path)
            try? manager.removeItem(at: root)
        }
        try manager.createDirectory(at: readable, withIntermediateDirectories: true)
        let releaseID = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
        let audio = try taggedFLAC(releaseID: releaseID)
        try audio.write(to: blocked.appendingPathComponent("hidden.flac"))
        try audio.write(to: readable.appendingPathComponent("track.flac"))
        try manager.setAttributes([.posixPermissions: 0], ofItemAtPath: blocked.path)
        guard (try? manager.contentsOfDirectory(atPath: blocked.path)) == nil else {
            throw XCTSkip("The test process can read directories without permissions.")
        }

        let summary = try await LocalLibraryManifestGenerator.generate(in: root) { _ in }
        XCTAssertEqual(summary.unreadableDirectoryPaths, ["Collection/Private"])
        XCTAssertEqual(summary.warningMessage, "1 unreadable folder skipped")
        XCTAssertEqual(summary.indexedTrackCount, 1)
        let index = try await LocalLibraryManifestLoader.load(from: root)
        XCTAssertEqual(index.files.map(\.relativePath), ["Collection/Readable/track.flac"])
    }

    func testMixedFolderRebuildsLegacyCacheAndReportsUntaggedFiles() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let mixed = root.appendingPathComponent("Mixed", isDirectory: true)
        let untagged = root.appendingPathComponent("Untagged", isDirectory: true)
        try FileManager.default.createDirectory(at: mixed, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: untagged, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let releaseA = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
        let releaseB = "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
        try taggedFLAC(releaseID: "").write(to: mixed.appendingPathComponent("01 untagged.flac"))
        try taggedFLAC(releaseID: releaseA.uppercased()).write(to: mixed.appendingPathComponent("02 a.flac"))
        try taggedFLAC(releaseID: releaseB).write(to: mixed.appendingPathComponent("03 b.flac"))
        try taggedFLAC(releaseID: releaseA).write(to: mixed.appendingPathComponent("04 a.flac"))
        try taggedFLAC(releaseID: "").write(to: untagged.appendingPathComponent("other.flac"))

        let candidates = try LocalLibraryScanner.enumerateAudioFiles(in: root).files
        let legacyTracks: [[String: Any]] = candidates
            .filter { $0.relativePath.hasPrefix("Mixed/") }
            .map {
                [
                    "filename": $0.url.lastPathComponent,
                    "file_size": $0.fileSize,
                    "modified_ns": Int64(($0.modificationDate.timeIntervalSince1970 * 1_000_000_000).rounded())
                ]
            }
        let legacy: [[String: Any]] = [
            ["index_version": 2, "album_mbid": releaseA, "folder_path": "Mixed", "tracks": legacyTracks]
        ]
        let manifest = root.appendingPathComponent(LocalLibraryManifestLoader.fileName)
        try JSONSerialization.data(withJSONObject: legacy).write(to: manifest)

        for _ in 0..<2 {
            let summary = try await LocalLibraryManifestGenerator.generate(in: root) { _ in }
            XCTAssertEqual(summary.indexedAlbumCount, 2)
            XCTAssertEqual(summary.indexedTrackCount, 3)
            XCTAssertEqual(summary.totalAlbumCount, 3)
            XCTAssertEqual(summary.skippedFolderCount, 1)
            XCTAssertEqual(summary.missingReleaseMBIDFilePaths, ["Mixed/01 untagged.flac", "Untagged/other.flac"])
            XCTAssertTrue(summary.unreadableFilePaths.isEmpty)
            let albums = try JSONDecoder().decode(
                [LocalLibraryManifestAlbum].self, from: Data(contentsOf: manifest)
            )
            XCTAssertEqual(albums.map(\.folderPath), ["Mixed", "Mixed"])
            XCTAssertEqual(albums.map(\.albumMBID), [releaseA, releaseB])
            XCTAssertEqual(albums.map { $0.tracks.map(\.filename) }, [["02 a.flac", "04 a.flac"], ["03 b.flac"]])
            let snapshot = try await LocalLibraryManifestLoader.load(from: root)
            XCTAssertEqual(snapshot.totalAlbumCount, 3)
            XCTAssertEqual(snapshot.files.map(\.releaseMBID), [releaseA, releaseA, releaseB])
        }
    }

    func testCompleteMixedFolderCanReuseEveryReleaseFromCache() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try taggedFLAC(releaseID: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa").write(to: root.appendingPathComponent("a.flac"))
        try taggedFLAC(releaseID: "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb").write(to: root.appendingPathComponent("b.flac"))
        _ = try await LocalLibraryManifestGenerator.generate(in: root) { _ in }
        let manifest = root.appendingPathComponent(LocalLibraryManifestLoader.fileName)
        var albums = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [[String: Any]]
        )
        for index in albums.indices { albums[index]["album_name"] = "Cached \(index)" }
        try JSONSerialization.data(withJSONObject: albums).write(to: manifest)

        _ = try await LocalLibraryManifestGenerator.generate(in: root) { _ in }
        let reused = try JSONDecoder().decode(
            [LocalLibraryManifestAlbum].self, from: Data(contentsOf: manifest)
        )
        XCTAssertEqual(reused.map(\.albumName), ["Cached 0", "Cached 1"])
    }

    func testIndexReportsUnreadableFilesAndKeepsReadableTracks() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let allUnreadable = root.appendingPathComponent("Unreadable", isDirectory: true)
        try FileManager.default.createDirectory(at: allUnreadable, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let releaseID = "00000000-0000-0000-0000-000000000001"
        let damaged = Data("invalid audio".utf8)
        try damaged.write(to: root.appendingPathComponent("01 damaged.flac"))
        try taggedFLAC(releaseID: releaseID).write(to: root.appendingPathComponent("02 readable.flac"))
        try damaged.write(to: allUnreadable.appendingPathComponent("only.flac"))

        let first = try await LocalLibraryManifestGenerator.generate(in: root) { _ in }
        let second = try await LocalLibraryManifestGenerator.generate(in: root) { _ in }
        for summary in [first, second] {
            XCTAssertEqual(summary.indexedAlbumCount, 1)
            XCTAssertEqual(summary.indexedTrackCount, 1)
            XCTAssertEqual(summary.skippedFolderCount, 1)
            XCTAssertEqual(summary.missingReleaseMBIDFolderCount, 0)
            XCTAssertEqual(summary.unreadableFolderCount, 1)
            XCTAssertEqual(summary.unreadableFilePaths, ["01 damaged.flac", "Unreadable/only.flac"])
            XCTAssertEqual(summary.warningMessage, "2 unreadable audio files skipped")
        }
        let snapshot = try await LocalLibraryManifestLoader.load(from: root)
        XCTAssertEqual(snapshot.totalAlbumCount, 2)
        XCTAssertEqual(snapshot.files.map(\.relativePath), ["02 readable.flac"])
        XCTAssertEqual(snapshot.files.first?.releaseMBID, releaseID)
    }

    func testCancellationBeforeWritingKeepsExistingIndex() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = root.appendingPathComponent(LocalLibraryManifestLoader.fileName)
        let original = Data("[]\n".utf8)
        try original.write(to: manifest)
        try taggedFLAC(releaseID: "00000000-0000-0000-0000-000000000001")
            .write(to: root.appendingPathComponent("readable.flac"))

        let generation = Task {
            try await LocalLibraryManifestGenerator.generate(in: root) { progress in
                if progress == "Writing library.json…" {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
        }
        do {
            _ = try await generation.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            XCTAssertEqual(try Data(contentsOf: manifest), original)
        }
    }

    @MainActor
    func testTimedOutMetadataWorkerIsTerminatedAndNextFolderIsIndexed() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let stalledFolder = root.appendingPathComponent("A Stalled", isDirectory: true)
        let readableFolder = root.appendingPathComponent("B Readable", isDirectory: true)
        try FileManager.default.createDirectory(at: stalledFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: readableFolder, withIntermediateDirectories: true)
        let stalledFile = stalledFolder.appendingPathComponent("stalled.flac")
        try Data().write(to: stalledFile)
        let releaseID = "00000000-0000-0000-0000-000000000001"
        try taggedFLAC(releaseID: releaseID)
            .write(to: readableFolder.appendingPathComponent("readable.flac"))

        let worker = try XCTUnwrap(MetadataWorkerClient().executableURL)
        let wrapper = root.appendingPathComponent("worker")
        let workerPIDs = root.appendingPathComponent("worker-pids")
        func quoted(_ url: URL) -> String {
            "'" + url.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        let script = """
        #!/bin/sh
        printf '%s\\n' "$$" >> \(quoted(workerPIDs))
        exec \(quoted(worker))

        """
        try Data(script.utf8).write(to: wrapper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: wrapper.path)

        var updates: [String] = []
        let summary = try await LocalLibraryManifestGenerator.generate(
            in: root, metadataWorker: MetadataWorkerClient(executableURL: wrapper, timeout: .seconds(2))
        ) { message in
            if message == "Indexing folder 1 / 2…" {
                // Enumeration accepted a regular file. Opening its replacement
                // blocks inside the real worker until a writer opens the FIFO.
                XCTAssertEqual(unlink(stalledFile.path), 0)
                XCTAssertEqual(mkfifo(stalledFile.path, 0o600), 0)
            }
            updates.append(message)
        }

        XCTAssertEqual(summary.unreadableFilePaths, ["A Stalled/stalled.flac"])
        XCTAssertEqual(summary.indexedTrackCount, 1)
        let timeoutMessage = "Metadata reading timed out for A Stalled/stalled.flac. Skipping file."
        XCTAssertLessThan(
            try XCTUnwrap(updates.firstIndex(of: timeoutMessage)),
            try XCTUnwrap(updates.firstIndex(of: "Indexing folder 2 / 2…"))
        )
        let snapshot = try await LocalLibraryManifestLoader.load(from: root)
        XCTAssertEqual(snapshot.files.map(\.relativePath), ["B Readable/readable.flac"])
        let pids = try String(contentsOf: workerPIDs, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(pids.count, 2)
        let stalledPID = try XCTUnwrap(pids.first.flatMap { pid_t($0) })
        let deadline = ContinuousClock.now + .seconds(2)
        while kill(stalledPID, 0) == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(kill(stalledPID, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }

    func testMissingMetadataWorkerKeepsExistingIndex() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = root.appendingPathComponent(LocalLibraryManifestLoader.fileName)
        let original = Data("[]\n".utf8)
        try original.write(to: manifest)
        do {
            _ = try await LocalLibraryManifestGenerator.generate(
                in: root, metadataWorker: MetadataWorkerClient(executableURL: root.appendingPathComponent("missing-worker"))
            ) { _ in }
            XCTFail("Expected the missing worker to abort the scan")
        } catch MetadataWorkerClient.Failure.cannotStart {
            XCTAssertEqual(try Data(contentsOf: manifest), original)
        }
    }

    func testRegenerationRescansDuplicateFoldersAndDuplicateFilenames() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = root.appendingPathComponent(LocalLibraryManifestLoader.fileName)
        let releaseID = "00000000-0000-0000-0000-000000000001"
        let metadata = taggedFLAC(releaseID: releaseID)
        try metadata.write(to: root.appendingPathComponent("first.flac"))
        try metadata.write(to: root.appendingPathComponent("second.flac"))

        _ = try await LocalLibraryManifestGenerator.generate(in: root) { _ in }
        let original = try XCTUnwrap(
            (JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [[String: Any]])?.first
        )
        let tracks = try XCTUnwrap(original["tracks"] as? [[String: Any]])
        let first = try XCTUnwrap(tracks.first)
        var stale = original
        stale["album_mbid"] = "stale-release"

        var duplicateTracks = stale
        duplicateTracks["tracks"] = [first, first]
        for damagedManifest in [[stale, original], [duplicateTracks]] {
            try JSONSerialization.data(withJSONObject: damagedManifest).write(to: manifest)
            let summary = try await LocalLibraryManifestGenerator.generate(in: root) { _ in }
            let albums = try JSONDecoder().decode(
                [LocalLibraryManifestAlbum].self, from: Data(contentsOf: manifest)
            )
            XCTAssertTrue(summary.indexWasUpdated)
            XCTAssertEqual(albums.map(\.albumMBID), [releaseID])
            XCTAssertEqual(albums.first?.tracks.map(\.filename), ["first.flac", "second.flac"])
        }
    }

    private func taggedFLAC(releaseID: String) -> Data {
        // A metadata-only FLAC fixture. Indexing reads Vorbis tags without audio frames.
        let comment = Data("MUSICBRAINZ_ALBUMID=\(releaseID)".utf8)
        var length = UInt32(comment.count).littleEndian
        var payload = Data([0, 0, 0, 0, 1, 0, 0, 0])
        payload.append(withUnsafeBytes(of: &length) { Data($0) })
        payload.append(comment)
        var file = Data("fLaC".utf8)
        file.append(contentsOf: [0x84, 0, 0, UInt8(payload.count)])
        file.append(payload)
        return file
    }

    func testEmptyLibraryCreatesStableManifest() async throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: rootURL,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: rootURL) }

        let firstSummary = try await LocalLibraryManifestGenerator.generate(
            in: rootURL,
            progress: { _ in }
        )
        XCTAssertTrue(firstSummary.indexWasUpdated)
        XCTAssertEqual(firstSummary.indexedAlbumCount, 0)
        XCTAssertEqual(firstSummary.indexedTrackCount, 0)

        let manifestURL = rootURL.appendingPathComponent(
            LocalLibraryManifestLoader.fileName
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: manifestURL.path))
        let albums = try JSONDecoder().decode(
            [LocalLibraryManifestAlbum].self,
            from: Data(contentsOf: manifestURL)
        )
        XCTAssertTrue(albums.isEmpty)

        let secondSummary = try await LocalLibraryManifestGenerator.generate(
            in: rootURL,
            progress: { _ in }
        )
        XCTAssertFalse(secondSummary.indexWasUpdated)
    }
}
