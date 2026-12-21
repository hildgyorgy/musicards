import XCTest
@testable import MusiCards_Sync

final class MusicLibraryIndexGeneratorTests: XCTestCase {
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

        let candidates = try LocalLibraryScanner.enumerateAudioFiles(in: root)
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
