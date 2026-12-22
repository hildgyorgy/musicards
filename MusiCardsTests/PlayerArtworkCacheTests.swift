import AppKit
import XCTest
@testable import MusiCards

@MainActor
final class PlayerArtworkCacheTests: XCTestCase {
    func testReusesDecodedImageForIdenticalArtwork() throws {
        let artwork = try artworkData(type: .png, width: 4)
        var cache = PlayerArtworkCache()
        cache.update(with: artwork)
        let first = try XCTUnwrap(cache.image(for: artwork))

        let sameArtwork = Data(Array(artwork))
        cache.update(with: sameArtwork)
        let reused = try XCTUnwrap(cache.image(for: sameArtwork))

        XCTAssertTrue(first === reused)
        XCTAssertEqual(reused.width, 4)
    }

    func testLateArtworkAppearsAfterSwitchAndTheOldCoverStaysHidden() throws {
        let firstArtwork = try artworkData(type: .png, width: 4)
        let lateArtwork = try artworkData(type: .tiff, width: 6)
        var cache = PlayerArtworkCache()
        cache.update(with: firstArtwork)
        XCTAssertNotNil(cache.image(for: firstArtwork))
        XCTAssertNil(cache.image(for: nil))
        XCTAssertNil(cache.image(for: lateArtwork))

        cache.update(with: nil)
        XCTAssertNil(cache.image(for: firstArtwork))
        cache.update(with: lateArtwork)

        XCTAssertEqual(cache.image(for: lateArtwork)?.width, 6)
        XCTAssertNil(cache.image(for: firstArtwork))
    }

    func testInvalidArtworkUsesPlaceholderAndAValidCoverCanReplaceIt() throws {
        let invalidArtwork = Data([1, 2, 3])
        let validArtwork = try artworkData(type: .png, width: 4)
        var cache = PlayerArtworkCache()

        cache.update(with: invalidArtwork)
        XCTAssertNil(cache.image(for: invalidArtwork))
        cache.update(with: validArtwork)
        XCTAssertNotNil(cache.image(for: validArtwork))
    }

    private func artworkData(type: NSBitmapImageRep.FileType, width: Int) throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 3, bitsPerSample: 8,
            samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        bitmap.bitmapData?.initialize(repeating: 180, count: bitmap.bytesPerPlane)
        return try XCTUnwrap(bitmap.representation(using: type, properties: [:]))
    }
}
