import AppKit
import Observation
import XCTest
@testable import MusiCards

final class RecentContentCacheTests: XCTestCase {
    @MainActor
    func testRecentArtistChangesAreObservableThroughAppModel() async {
        let model = makeTestAppModel(playbackEngine: PendingPlaybackEngine())
        let observed = expectation(description: "Recent artists changed")
        withObservationTracking {
            _ = model.recentArtists
        } onChange: {
            observed.fulfill()
        }
        for id in ["one", "two", "three", "four", "two"] {
            model.addRecentArtist(SearchArtistRow(id: id, name: id, lifeSpan: ""))
        }
        await fulfillment(of: [observed], timeout: 1)
        XCTAssertEqual(model.recentArtists.map(\.id), ["two", "four", "three"])
    }

    @MainActor
    func testFreshReleasePublishesWhileCoverIsPendingAndPreservesLegacyTIFFOnFailure() async throws {
        let id = "release-a"
        let gate = TestResponseGate()
        defer { gate.open() }
        let fileURL = temporaryCacheURL()
        let cache = RecentContentCache(fileURL: fileURL)
        let legacyTIFF = try XCTUnwrap(Self.coverBitmap().tiffRepresentation)
        await cache.save(
            RecentReleaseSnapshot(
                savedAt: Date(), release: Self.release(id: id, title: "Cached"),
                coverData: legacyTIFF
            ),
            for: id
        )
        let model = makeTestAppModel(
            playbackEngine: PendingPlaybackEngine(),
            releaseDetailLoader: { Self.release(id: $0, title: "Fresh") },
            releaseCoverLoader: { _ in
                await gate.wait()
                return nil
            },
            recentContentCache: RecentContentCache(fileURL: fileURL)
        )
        model.selectRecentRelease(Self.releaseRow(id: id))

        await eventually { gate.isWaiting && model.selectedRelease?.title == "Fresh" }
        XCTAssertFalse(model.isLoadingRelease)
        let decodedCover = try XCTUnwrap(model.selectedReleaseCover)
        gate.open()
        await model.releaseCoverTask?.value
        XCTAssertTrue(model.selectedReleaseCover === decodedCover)
        let reloaded = await RecentContentCache(fileURL: fileURL).release(for: id)
        XCTAssertEqual(reloaded?.release.title, "Fresh")
        let data = try XCTUnwrap(reloaded?.coverData)
        XCTAssertTrue(data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
        XCTAssertNotNil(NSImage(data: data))
    }

    @MainActor
    func testLateCoverFillsMissingQueueArtworkWithoutReplacingExistingArtwork() async throws {
        let id = "release-a"
        let gate = TestResponseGate()
        defer { gate.open() }
        let model = makeTestAppModel(
            playbackEngine: PendingPlaybackEngine(),
            releaseDetailLoader: { Self.release(id: $0, title: "Fresh") },
            releaseCoverLoader: { _ in
                await gate.wait()
                return await MainActor.run { Self.coverBitmap().tiffRepresentation.flatMap(NSImage.init(data:)) }
            }
        )
        let originalArtwork = try XCTUnwrap(Self.coverBitmap().tiffRepresentation)
        let artworkByTrack: [Data?] = [originalArtwork, nil]
        let items: [PlaybackQueueItem] = artworkByTrack.enumerated().map { index, artwork in
            PlaybackQueueItem(
                track: PlaybackTrack(
                    id: "track-\(index)", releaseTrackID: nil, recordingID: nil,
                    releaseID: id, title: "Track", artist: "Artist",
                    albumTitle: "Release", duration: nil, artworkData: artwork
                ),
                source: .localFile(URL(fileURLWithPath: "/tmp/track-\(index).flac"))
            )
        }
        await model.playbackController.replaceQueue(with: items)
        let preload = Task {
            await model.preloadPlaybackContext(from: ReleasePlaybackQueue(items: items, selectedIndex: 0))
        }
        await eventually { gate.isWaiting && model.selectedRelease?.id == id }
        XCTAssertEqual(model.selectedRelease?.id, id)
        XCTAssertNotNil(model.selectedReleaseCover)
        XCTAssertEqual(model.playbackController.currentItem?.track.artworkData, originalArtwork)

        gate.open()
        await preload.value
        await model.releaseCoverTask?.value
        XCTAssertEqual(model.playbackController.queue.first?.track.artworkData, originalArtwork)
        let data = try XCTUnwrap(model.playbackController.queue.last?.track.artworkData)
        XCTAssertTrue(data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
    }

    @MainActor
    func testLateCoverDoesNotReplaceNewReleaseArtwork() async {
        let gate = TestResponseGate()
        defer { gate.open() }
        let model = makeTestAppModel(
            playbackEngine: PendingPlaybackEngine(),
            releaseDetailLoader: { Self.release(id: $0, title: $0) },
            releaseCoverLoader: { id in
                guard id == "old" else { return nil }
                await gate.wait()
                return await MainActor.run { Self.coverBitmap().tiffRepresentation.flatMap(NSImage.init(data:)) }
            }
        )
        model.selectRelease(Self.releaseRow(id: "old"))
        await eventually { gate.isWaiting && model.selectedRelease?.id == "old" }
        let oldCoverTask = model.releaseCoverTask
        model.selectRelease(Self.releaseRow(id: "new"))
        await eventually { model.selectedRelease?.id == "new" }
        gate.open()
        await oldCoverTask?.value
        XCTAssertNil(model.selectedReleaseCover)
    }

    @MainActor
    private static func coverBitmap() -> NSBitmapImageRep {
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        for y in 0..<2 {
            for x in 0..<2 { bitmap.setColor(.systemBlue, atX: x, y: y) }
        }
        return bitmap
    }

    @MainActor
    func testHostedModelsKeepSeparateRecentLists() {
        XCTAssertTrue(HostedTestProcess.isRunning)
        let first = makeTestAppModel(playbackEngine: PendingPlaybackEngine())
        let row = SearchReleaseRow(
            id: "fixture-release", title: "Fixture", artistLine: "Artist",
            metaLine: "", disambiguation: "", hasCoverArt: false
        )
        first.addRecentRelease(row)
        let second = makeTestAppModel(playbackEngine: PendingPlaybackEngine())
        XCTAssertEqual(first.recentReleases.map(\.id), [row.id])
        XCTAssertTrue(second.recentReleases.isEmpty)
    }

    @MainActor
    func testSnapshotsRoundTripAndPruningRemovesNonRecentEntries() async {
        let fileURL = temporaryCacheURL()
        let cache = RecentContentCache(fileURL: fileURL)

        await cache.save(
            RecentReleaseSnapshot(
                savedAt: Date(),
                release: Self.release(id: "release-a", title: "Cached release"),
                coverData: Data([1, 2, 3])
            ),
            for: "release-a"
        )
        await cache.save(
            RecentArtistSnapshot(
                savedAt: Date(),
                artist: Self.artist(id: "artist-a", name: "Cached artist"),
                name: "Cached artist",
                lifeSpan: "1980–",
                releaseGroups: [Self.group(id: "group-a")],
                hasMoreReleaseGroups: true,
                wikipediaTitle: "Cached artist",
                wikipediaExtract: "Cached summary",
                wikipediaLanguageCode: "de",
                wikipediaPageURL: URL(
                    string: "https://de.wikipedia.org/wiki/Cached_artist"
                )
            ),
            for: "artist-a"
        )

        let reloaded = RecentContentCache(fileURL: fileURL)
        let release = await reloaded.release(for: "release-a")
        let artist = await reloaded.artist(for: "artist-a")

        XCTAssertEqual(release?.release.title, "Cached release")
        XCTAssertEqual(release?.coverData, Data([1, 2, 3]))
        XCTAssertEqual(artist?.artist?.name, "Cached artist")
        XCTAssertEqual(artist?.releaseGroups.map(\.id), ["group-a"])
        XCTAssertEqual(artist?.wikipediaExtract, "Cached summary")
        XCTAssertEqual(artist?.wikipediaLanguageCode, "de")
        XCTAssertEqual(
            artist?.wikipediaPageURL?.absoluteString,
            "https://de.wikipedia.org/wiki/Cached_artist"
        )

        await reloaded.retain(artistIDs: [], releaseIDs: [])
        let removedRelease = await reloaded.release(for: "release-a")
        let removedArtist = await reloaded.artist(for: "artist-a")
        XCTAssertNil(removedRelease)
        XCTAssertNil(removedArtist)
    }

    @MainActor
    func testCachedReleaseAppearsBeforeNetworkRefreshCompletes() async {
        let cache = RecentContentCache(fileURL: temporaryCacheURL())
        await cache.save(
            RecentReleaseSnapshot(
                savedAt: Date(),
                release: Self.release(id: "cached-release", title: "Cached title"),
                coverData: nil
            ),
            for: "cached-release"
        )
        let model = makeTestAppModel(
            playbackEngine: PendingPlaybackEngine(),
            releaseDetailLoader: { id in
                if id == "cached-release" {
                    try await Task.sleep(nanoseconds: 10_000_000_000)
                }
                return Self.release(id: id, title: "Network title")
            },
            releaseCoverLoader: { _ in nil },
            recentContentCache: cache
        )

        model.selectRelease(Self.releaseRow(id: "cached-release"))

        await eventually {
            model.selectedRelease?.title == "Cached title"
                && !model.isLoadingRelease
        }
        XCTAssertNil(model.releaseError)

        model.selectRelease(Self.releaseRow(id: "cancel-refresh"))
    }

    @MainActor
    func testLoadedReleaseReplacesPlaybackFormatInRecentMetadata() async {
        let model = makeTestAppModel(
            playbackEngine: PendingPlaybackEngine(),
            releaseDetailLoader: { id in
                Self.releaseWithMetadata(id: id, title: "Point of View")
            },
            releaseCoverLoader: { _ in nil },
            recentContentCache: RecentContentCache(
                fileURL: temporaryCacheURL()
            )
        )
        let row = SearchReleaseRow(
            id: "release-with-metadata",
            title: "Point of View",
            artistLine: "[re:jazz]",
            metaLine: "M4A",
            disambiguation: "",
            hasCoverArt: true
        )

        model.selectRelease(row)
        model.addRecentRelease(row)

        await eventually {
            model.recentReleases.first?.metaLine
                == "2004 • DE • INFRACom! • CD"
        }
        XCTAssertEqual(model.recentReleases.first?.artistLine, "[re:jazz]")

        model.selectRelease(Self.releaseRow(id: "cancel-refresh"))
    }

    @MainActor
    func testCachedArtistAppearsBeforeNetworkRefreshCompletes() async {
        let cache = RecentContentCache(fileURL: temporaryCacheURL())
        await cache.save(
            RecentArtistSnapshot(
                savedAt: Date(),
                artist: Self.artist(id: "cached-artist", name: "Cached artist"),
                name: "Cached artist",
                lifeSpan: "1980–",
                releaseGroups: [Self.group(id: "cached-group")],
                hasMoreReleaseGroups: true,
                wikipediaTitle: "Cached artist",
                wikipediaExtract: "Cached summary"
            ),
            for: "cached-artist"
        )
        let model = makeTestAppModel(
            playbackEngine: PendingPlaybackEngine(),
            releaseDetailLoader: { id in Self.release(id: id, title: id) },
            releaseCoverLoader: { _ in nil },
            artistDetailLoader: { id in
                Self.artist(id: id, name: "Network artist")
            },
            artistReleaseGroupsLoader: { id, _, _ in
                if id == "cached-artist" {
                    try await Task.sleep(nanoseconds: 10_000_000_000)
                }
                return ([], false)
            },
            artistWikipediaLoader: { _ in nil },
            recentContentCache: cache
        )

        model.selectArtist(id: "cached-artist")

        await eventually {
            model.selectedArtistName == "Cached artist"
                && model.artistReleaseGroups.map(\.id) == ["cached-group"]
                && model.artistWikipedia?.extract == "Cached summary"
        }

        model.selectArtist(id: "cancel-refresh")
    }

    private func temporaryCacheURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("RecentContent.json")
    }

    private nonisolated static func release(
        id: String,
        title: String
    ) -> MBRelease {
        MBRelease(
            id: id,
            title: title,
            artistCredit: nil,
            date: nil,
            country: nil,
            barcode: nil,
            disambiguation: nil,
            labelInfo: nil,
            media: nil,
            releaseGroup: nil,
            relations: nil,
            annotation: nil
        )
    }

    private nonisolated static func releaseWithMetadata(
        id: String,
        title: String
    ) -> MBRelease {
        MBRelease(
            id: id,
            title: title,
            artistCredit: [
                MBArtistCredit(
                    name: "[re:jazz]",
                    artist: nil,
                    joinPhrase: nil
                )
            ],
            date: "2004-01-01",
            country: "DE",
            barcode: nil,
            disambiguation: nil,
            labelInfo: [
                MBLabelInfo(
                    catalogNumber: nil,
                    label: MBLabel(name: "INFRACom!")
                )
            ],
            media: [
                MBMedium(
                    position: 1,
                    trackCount: nil,
                    format: "CD",
                    tracks: nil
                )
            ],
            releaseGroup: nil,
            relations: nil,
            annotation: nil
        )
    }

    private nonisolated static func artist(
        id: String,
        name: String
    ) -> MBArtistDetail {
        MBArtistDetail(
            id: id,
            name: name,
            disambiguation: nil,
            country: nil,
            type: nil,
            lifeSpan: nil,
            beginArea: nil,
            endArea: nil,
            relations: nil
        )
    }

    private nonisolated static func group(id: String) -> MBReleaseGroupSummary {
        MBReleaseGroupSummary(
            id: id,
            title: "Group",
            primaryType: "Album",
            secondaryTypes: nil,
            firstReleaseDate: "2020",
            disambiguation: nil
        )
    }

    private nonisolated static func releaseRow(id: String) -> SearchReleaseRow {
        SearchReleaseRow(
            id: id,
            title: id,
            artistLine: "Artist",
            metaLine: "",
            disambiguation: "",
            hasCoverArt: false
        )
    }

}
