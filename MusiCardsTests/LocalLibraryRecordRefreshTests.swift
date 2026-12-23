import Foundation
import SwiftData
import XCTest
@testable import MusiCards

final class LocalLibraryRecordRefreshTests: XCTestCase {
    @MainActor
    func testIdenticalManifestEntryDoesNotDirtyPersistedRecord() async throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: LocalAudioFileRecord.self, configurations: config)
        let context = ModelContext(container)
        let scanned = Self.file(title: "Original")
        let record = LocalAudioFileRecord(rootID: "root", scanned: scanned)
        context.insert(record)
        try context.save()

        record.update(from: scanned)
        XCTAssertFalse(context.hasChanges)

        record.update(from: Self.file(title: "Retagged"))
        XCTAssertTrue(context.hasChanges)
        XCTAssertEqual(record.title, "Retagged")
    }

    private static func file(title: String) -> ScannedAudioFile {
        ScannedAudioFile(
            relativePath: "track.flac", fileSize: 1024, modificationDate: Date(timeIntervalSince1970: 0),
            title: title, artist: "Artist", albumTitle: "Album",
            releaseMBID: nil, recordingMBID: nil, releaseTrackMBID: nil,
            releaseYear: nil, country: nil, label: nil, mediaFormat: nil,
            codec: "flac", bitDepth: 16, sampleRate: 44_100, bitrate: nil, channelCount: 2, duration: 180
        )
    }
}
