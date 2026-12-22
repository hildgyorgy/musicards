import Foundation
import XCTest
@testable import MusiCards

final class NavidromeLibraryProviderTests: XCTestCase {
    private let listReleaseID = "189002e7-3285-4e2e-92a3-7f6c30d407a2"
    private let uniqueRecordingID = "bf99cae5-3b83-437a-a266-7126bd5653bf"
    private let duplicateRecordingID = "f2897e08-8d2f-4d32-9a9f-3ed062f67793"

    @MainActor
    func testRefreshUsesOnlyPaginatedAlbumListMBIDs() async {
        let connection = CatalogConnectionStub()
        let client = CatalogClientStub(
            pages: [
                0: [
                    album(id: "one", musicBrainzID: listReleaseID),
                    album(id: "two", musicBrainzID: nil)
                ],
                2: [album(id: "three", musicBrainzID: "not-an-mbid")]
            ]
        )
        let provider = NavidromeLibraryProvider(
            connection: connection,
            client: client,
            pageSize: 2
        )

        XCTAssertEqual(provider.catalogState, .unknown)

        await provider.refreshCatalog()

        XCTAssertEqual(provider.catalogState, .ready)
        XCTAssertTrue(provider.containsRelease(listReleaseID))
        XCTAssertFalse(provider.containsRelease("not-an-mbid"))
        XCTAssertFalse(provider.containsRelease("Album title"))
        XCTAssertEqual(
            provider.catalogSummary,
            LibraryCatalogSummary(
                identifiedAlbumCount: 1,
                totalAlbumCount: 3
            )
        )
        let requestedOffsets = await client.requestedOffsets()
        let requestedDetailIDs = await client.requestedDetailIDs()
        XCTAssertEqual(requestedOffsets, [0, 2])
        XCTAssertTrue(requestedDetailIDs.isEmpty)
    }

    @MainActor
    func testFailedRefreshKeepsUnknownStateDistinctFromUnavailableRelease() async {
        let provider = NavidromeLibraryProvider(
            connection: CatalogConnectionStub(),
            client: CatalogClientStub(error: CatalogTestError.failed)
        )

        XCTAssertFalse(provider.containsRelease(listReleaseID))
        XCTAssertEqual(provider.catalogState, .unknown)

        await provider.refreshCatalog()

        guard case .failed = provider.catalogState else {
            return XCTFail("Expected a failed catalog state")
        }
        XCTAssertFalse(provider.containsRelease(listReleaseID))
    }

    @MainActor
    func testForegroundRefreshSkipsFreshCatalogAndReloadsStaleCatalog() async {
        var currentDate = Date(timeIntervalSince1970: 1_000)
        let client = CatalogClientStub(
            pages: [
                0: [album(id: "one", musicBrainzID: listReleaseID)]
            ]
        )
        let provider = NavidromeLibraryProvider(
            connection: CatalogConnectionStub(),
            client: client,
            foregroundRefreshInterval: 60,
            now: { currentDate }
        )

        await provider.refreshCatalog()
        await provider.refreshCatalogIfNeeded()
        var requestedOffsets = await client.requestedOffsets()
        XCTAssertEqual(requestedOffsets, [0])

        currentDate.addTimeInterval(61)
        await provider.refreshCatalogIfNeeded()
        requestedOffsets = await client.requestedOffsets()
        XCTAssertEqual(requestedOffsets, [0, 0])
    }

    @MainActor
    func testConcurrentForegroundRefreshesShareOneCatalogLoad() async {
        let client = CatalogClientStub(
            pages: [
                0: [album(id: "one", musicBrainzID: listReleaseID)]
            ],
            delayNanoseconds: 50_000_000
        )
        let provider = NavidromeLibraryProvider(
            connection: CatalogConnectionStub(),
            client: client,
            foregroundRefreshInterval: 0
        )

        async let first: Void = provider.refreshCatalogIfNeeded()
        async let second: Void = provider.refreshCatalogIfNeeded()
        _ = await (first, second)

        let requestedOffsets = await client.requestedOffsets()
        XCTAssertEqual(requestedOffsets, [0])
    }

    @MainActor
    func testFailedForegroundRefreshKeepsPreviouslyValidCatalog() async {
        var currentDate = Date(timeIntervalSince1970: 1_000)
        let client = CatalogClientStub(
            pages: [
                0: [album(id: "one", musicBrainzID: listReleaseID)]
            ]
        )
        let provider = NavidromeLibraryProvider(
            connection: CatalogConnectionStub(),
            client: client,
            foregroundRefreshInterval: 60,
            now: { currentDate }
        )

        await provider.refreshCatalog()
        let validSummary = provider.catalogSummary
        await client.setError(CatalogTestError.failed)
        currentDate.addTimeInterval(61)

        await provider.refreshCatalogIfNeeded()

        XCTAssertEqual(provider.catalogState, .ready)
        XCTAssertEqual(provider.catalogSummary, validSummary)
        XCTAssertTrue(provider.containsRelease(listReleaseID))
    }

    @MainActor
    func testTrackAvailabilityUsesUniqueRecordingsWithinMatchedRelease() async throws {
        let client = CatalogClientStub(
            pages: [
                0: [album(id: "one", musicBrainzID: listReleaseID)]
            ],
            details: [
                "one": album(
                    id: "one",
                    musicBrainzID: listReleaseID,
                    songs: [
                        song(
                            id: "unique",
                            musicBrainzID: uniqueRecordingID,
                            title: "Playable Track",
                            suffix: "flac",
                            contentType: "audio/flac",
                            size: 20_000_000,
                            duration: 180
                        ),
                        song(id: "duplicate-1", musicBrainzID: duplicateRecordingID),
                        song(id: "duplicate-2", musicBrainzID: duplicateRecordingID),
                        song(id: "missing", musicBrainzID: nil)
                    ]
                )
            ]
        )
        let provider = NavidromeLibraryProvider(
            connection: CatalogConnectionStub(),
            client: client
        )

        await provider.refreshCatalog()
        XCTAssertFalse(
            provider.containsTrack(
                trackIdentity(recordingID: uniqueRecordingID)
            )
        )

        let releaseID = listReleaseID
        async let firstLoad: Void = provider.prepareTrackAvailability(
            forRelease: releaseID
        )
        async let duplicateLoad: Void = provider.prepareTrackAvailability(
            forRelease: releaseID
        )
        _ = await (firstLoad, duplicateLoad)

        XCTAssertTrue(
            provider.containsTrack(
                trackIdentity(recordingID: uniqueRecordingID)
            )
        )
        let playableTrack = provider.playableTrack(
            for: trackIdentity(recordingID: uniqueRecordingID)
        )
        XCTAssertEqual(playableTrack?.id, "unique")
        XCTAssertEqual(playableTrack?.duration, 180)
        let reference = try XCTUnwrap(playableTrack?.assetReference)
        let source = try await provider.resolvePlaybackAsset(reference)
        guard case .remoteAudio(let asset) = source else {
            return XCTFail("Expected a provider-owned remote playback asset")
        }
        XCTAssertEqual(asset.source, .navidrome)
        XCTAssertEqual(asset.providerItemID, "unique")
        XCTAssertEqual(asset.mediaSize, 20_000_000)
        XCTAssertEqual(asset.suffix, "flac")
        XCTAssertFalse(
            provider.containsTrack(
                trackIdentity(recordingID: duplicateRecordingID)
            )
        )
        XCTAssertFalse(
            provider.containsTrack(
                trackIdentity(recordingID: nil)
            )
        )
        XCTAssertFalse(
            provider.containsTrack(
                trackIdentity(
                    recordingID: uniqueRecordingID,
                    allowsRecordingFallback: false
                )
            )
        )

        await provider.prepareTrackAvailability(forRelease: listReleaseID)
        let requestedDetailIDs = await client.requestedDetailIDs()
        XCTAssertEqual(requestedDetailIDs, ["one"])
    }

    @MainActor
    func testCatalogReloadRefreshesRetaggedSongForExistingQueueReference() async throws {
        let original = song(
            id: "original", musicBrainzID: uniqueRecordingID, discNumber: 1, track: 1,
            title: "Original title", suffix: "m4a", size: 2_000, duration: 180
        )
        let retagged = song(
            id: "retagged", musicBrainzID: uniqueRecordingID, discNumber: 1, track: 1,
            title: "Retagged title", suffix: "flac", size: 2_500, duration: 195
        )
        let client = CatalogClientStub(
            pages: [0: [album(id: "one", musicBrainzID: listReleaseID)]],
            details: ["one": album(id: "one", musicBrainzID: listReleaseID, songs: [original])]
        )
        let provider = NavidromeLibraryProvider(connection: CatalogConnectionStub(), client: client)
        let identity = trackIdentity(
            recordingID: uniqueRecordingID, allowsRecordingFallback: false, mediumPosition: 1, trackPosition: 1
        )
        await provider.refreshCatalog()
        await provider.prepareTrackAvailability(forRelease: listReleaseID)
        let reference = try XCTUnwrap(provider.playableTrack(for: identity)?.assetReference)

        await client.setAlbum(album(id: "one", musicBrainzID: listReleaseID, songs: [retagged]))
        await provider.refreshCatalog()
        let beforeOpen = await client.requestedDetailIDs()
        XCTAssertEqual(beforeOpen, ["one"])
        XCTAssertEqual(provider.searchCatalog(query: .releaseID(listReleaseID), limit: 1).first?.trackTitles,
                       ["Original title"])

        guard case .remoteAudio(let asset) = try await provider.resolvePlaybackAsset(reference) else {
            return XCTFail("Expected a refreshed Navidrome asset")
        }
        XCTAssertEqual(asset.providerItemID, retagged.id)
        XCTAssertEqual(asset.mediaSize, retagged.size)
        XCTAssertEqual(asset.suffix, "flac")
        XCTAssertEqual(try asset.byteSourceProvider.makeByteSource().length, 2_500)
        XCTAssertEqual(provider.playableTrack(for: identity)?.duration, 195)
        XCTAssertEqual(provider.searchCatalog(query: .releaseID(listReleaseID), limit: 1).first?.trackTitles,
                       ["Retagged title"])

        await provider.prepareTrackAvailability(forRelease: listReleaseID)
        let afterOpen = await client.requestedDetailIDs()
        XCTAssertEqual(afterOpen, ["one", "one"])
    }

    @MainActor
    func testFailedDetailRefreshKeepsCachedSongAndCanRetry() async throws {
        let original = song(id: "same-song", musicBrainzID: uniqueRecordingID, size: 2_000)
        let updated = song(id: original.id, musicBrainzID: uniqueRecordingID, size: 2_500)
        let client = CatalogClientStub(
            pages: [0: [album(id: "one", musicBrainzID: listReleaseID)]],
            details: ["one": album(id: "one", musicBrainzID: listReleaseID, songs: [original])]
        )
        let provider = NavidromeLibraryProvider(connection: CatalogConnectionStub(), client: client)
        await provider.refreshCatalog()
        await provider.prepareTrackAvailability(forRelease: listReleaseID)
        let reference = try XCTUnwrap(provider.playableTrack(for: trackIdentity(recordingID: uniqueRecordingID))?.assetReference)

        await client.removeAlbum(id: "one")
        await provider.refreshCatalog()
        guard case .remoteAudio(let cached) = try await provider.resolvePlaybackAsset(reference) else {
            return XCTFail("Expected the last usable Navidrome asset")
        }
        XCTAssertEqual(cached.mediaSize, original.size)

        await client.setAlbum(album(id: "one", musicBrainzID: listReleaseID, songs: [updated]))
        guard case .remoteAudio(let refreshed) = try await provider.resolvePlaybackAsset(reference) else {
            return XCTFail("Expected the updated Navidrome asset")
        }
        XCTAssertEqual(refreshed.mediaSize, updated.size)
        let detailIDs = await client.requestedDetailIDs()
        XCTAssertEqual(detailIDs, ["one", "one", "one"])
    }

    @MainActor
    func testCatalogReloadDiscardsAnOlderAlbumDetailResponse() async throws {
        let old = song(id: "old", musicBrainzID: uniqueRecordingID, size: 2_000)
        let fresh = song(id: "fresh", musicBrainzID: uniqueRecordingID, size: 2_500)
        let client = CatalogClientStub(
            pages: [0: [album(id: "one", musicBrainzID: listReleaseID)]],
            details: ["one": album(id: "one", musicBrainzID: listReleaseID, songs: [old])]
        )
        let provider = NavidromeLibraryProvider(connection: CatalogConnectionStub(), client: client)
        await provider.refreshCatalog()
        let gate = CatalogDetailGate()
        let started = expectation(description: "Old album details requested")
        await client.holdNextAlbumResponse { await gate.wait(started: started) }
        let first = Task { await provider.prepareTrackAvailability(forRelease: listReleaseID) }
        await fulfillment(of: [started], timeout: 2)

        await client.setAlbum(album(id: "one", musicBrainzID: listReleaseID, songs: [fresh]))
        await provider.refreshCatalog()
        let latestPrepared = expectation(description: "New album details loaded independently")
        let latest = Task {
            await provider.prepareTrackAvailability(forRelease: listReleaseID)
            latestPrepared.fulfill()
        }
        await fulfillment(of: [latestPrepared], timeout: 2)
        await gate.release()
        await first.value
        await latest.value

        let track = provider.playableTrack(for: trackIdentity(recordingID: uniqueRecordingID))
        XCTAssertEqual(track?.id, fresh.id)
        let detailIDs = await client.requestedDetailIDs()
        XCTAssertEqual(detailIDs, ["one", "one"])
    }

    @MainActor
    func testHybridSACDUsesDiscAndTrackPositionForDuplicateRecording() async {
        let client = CatalogClientStub(
            pages: [
                0: [album(id: "one", musicBrainzID: listReleaseID)]
            ],
            details: [
                "one": album(
                    id: "one",
                    musicBrainzID: listReleaseID,
                    songs: [
                        song(
                            id: "sacd-track",
                            musicBrainzID: duplicateRecordingID,
                            discNumber: 2,
                            track: 1
                        )
                    ]
                )
            ]
        )
        let provider = NavidromeLibraryProvider(
            connection: CatalogConnectionStub(),
            client: client
        )

        await provider.refreshCatalog()
        await provider.prepareTrackAvailability(forRelease: listReleaseID)

        let cdIdentity = trackIdentity(
            recordingID: duplicateRecordingID,
            allowsRecordingFallback: false,
            mediumPosition: 1,
            trackPosition: 1
        )
        let sacdIdentity = trackIdentity(
            recordingID: duplicateRecordingID,
            allowsRecordingFallback: false,
            mediumPosition: 2,
            trackPosition: 1
        )

        XCTAssertFalse(provider.containsTrack(cdIdentity))
        XCTAssertNil(provider.playableTrack(for: cdIdentity))
        XCTAssertTrue(provider.containsTrack(sacdIdentity))
        XCTAssertEqual(
            provider.playableTrack(for: sacdIdentity)?.id,
            "sacd-track"
        )
    }

    @MainActor
    func testDuplicateReleaseDoesNotChooseUntilAllAlbumsCanBeChecked() async {
        let client = CatalogClientStub(
            pages: [
                0: [
                    album(id: "one", musicBrainzID: listReleaseID),
                    album(id: "two", musicBrainzID: listReleaseID)
                ]
            ],
            details: [
                "one": album(
                    id: "one",
                    musicBrainzID: listReleaseID,
                    songs: [song(id: "song", musicBrainzID: uniqueRecordingID, size: 2_000)]
                )
            ]
        )
        let provider = NavidromeLibraryProvider(
            connection: CatalogConnectionStub(),
            client: client
        )

        await provider.refreshCatalog()
        await provider.prepareTrackAvailability(forRelease: listReleaseID)

        XCTAssertTrue(provider.containsRelease(listReleaseID))
        XCTAssertFalse(
            provider.containsTrack(
                trackIdentity(recordingID: uniqueRecordingID)
            )
        )
        XCTAssertEqual(provider.playbackIssue(forRelease: listReleaseID), .unverifiedNavidromeAlbums)
        let requestedDetailIDs = await client.requestedDetailIDs()
        XCTAssertEqual(requestedDetailIDs, ["one", "two"])

        await client.setAlbum(album(id: "two", musicBrainzID: listReleaseID, songs: []))
        await provider.prepareTrackAvailability(forRelease: listReleaseID)
        XCTAssertNil(provider.playbackIssue(forRelease: listReleaseID))
        XCTAssertEqual(provider.playableTrack(for: trackIdentity(recordingID: uniqueRecordingID))?.id, "song")
    }

    @MainActor
    func testDuplicateReleasePrefersAlbumCoveringAllVerifiedTracks() async {
        let incomplete = album(
            id: "a-partial", musicBrainzID: listReleaseID, songs: [
                song(id: "partial-1", musicBrainzID: uniqueRecordingID, size: 2_000)
            ]
        )
        let complete = album(
            id: "z-complete", musicBrainzID: listReleaseID, songs: [
                song(id: "complete-1", musicBrainzID: uniqueRecordingID, discNumber: 1, track: 1, size: 2_500),
                song(id: "complete-2", musicBrainzID: duplicateRecordingID, discNumber: 1, track: 2, size: 3_000)
            ]
        )
        let client = CatalogClientStub(
            pages: [0: [incomplete, complete]], details: [incomplete.id: incomplete, complete.id: complete]
        )
        let provider = NavidromeLibraryProvider(connection: CatalogConnectionStub(), client: client)

        await provider.refreshCatalog()
        await provider.prepareTrackAvailability(forRelease: listReleaseID)

        XCTAssertEqual(provider.playableTrack(for: trackIdentity(recordingID: uniqueRecordingID))?.id, "complete-1")
        XCTAssertEqual(provider.playableTrack(for: trackIdentity(recordingID: duplicateRecordingID))?.id, "complete-2")
        XCTAssertNil(provider.playbackIssue(forRelease: listReleaseID))
    }

    @MainActor
    func testEquivalentDuplicateReleasesUseAlbumIDRatherThanListingOrder() async {
        let first = album(id: "a", musicBrainzID: listReleaseID, songs: [
            song(id: "first", musicBrainzID: uniqueRecordingID, discNumber: 1, track: 1, size: 2_000)
        ])
        let second = album(id: "b", musicBrainzID: listReleaseID, songs: [
            song(id: "second", musicBrainzID: uniqueRecordingID, discNumber: 1, track: 1, size: 2_500)
        ])
        let client = CatalogClientStub(details: ["a": first, "b": second])
        let provider = NavidromeLibraryProvider(connection: CatalogConnectionStub(), client: client)

        for page in [[second, first], [first, second]] {
            await client.setFirstPage(page)
            await provider.refreshCatalog()
            await provider.prepareTrackAvailability(forRelease: listReleaseID)
            XCTAssertEqual(provider.playableTrack(for: trackIdentity(recordingID: uniqueRecordingID))?.id, "first")
            XCTAssertNil(provider.playbackIssue(forRelease: listReleaseID))
        }
    }

    @MainActor
    func testDuplicateReleaseWithConflictingTrackCoverageReportsAmbiguity() async {
        let first = album(id: "a", musicBrainzID: listReleaseID, songs: [
            song(id: "first", musicBrainzID: uniqueRecordingID, discNumber: 1, track: 1, size: 2_000)
        ])
        let second = album(id: "b", musicBrainzID: listReleaseID, songs: [
            song(id: "second", musicBrainzID: duplicateRecordingID, discNumber: 1, track: 1, size: 2_500)
        ])
        let invalid = album(id: "c", musicBrainzID: listReleaseID, songs: first.songs + second.songs)
        let client = CatalogClientStub(pages: [0: [first, second, invalid]], details: ["a": first, "b": second, "c": invalid])
        let provider = NavidromeLibraryProvider(connection: CatalogConnectionStub(), client: client)
        let manager = LibraryManager(provider: provider)

        await manager.prepareTrackAvailability(forRelease: listReleaseID)

        XCTAssertTrue(manager.containsRelease(listReleaseID))
        XCTAssertNil(manager.playableTrack(for: trackIdentity(recordingID: uniqueRecordingID)))
        XCTAssertNil(manager.playableTrack(for: trackIdentity(recordingID: duplicateRecordingID)))
        XCTAssertEqual(manager.playbackIssue(forRelease: listReleaseID), .ambiguousNavidromeAlbums)
    }

    @MainActor
    func testArtistAndReleaseGroupAvailabilityUsesCatalogCredits() async {
        let client = CatalogClientStub(
            pages: [
                0: [
                    album(
                        id: "matched",
                        name: "Café Blue",
                        musicBrainzID: listReleaseID,
                        artist: "Patrícia Barber feat. Guest",
                        artists: [
                            artist(id: "patricia", name: "Patrícia Barber"),
                            artist(id: "guest", name: "Guest")
                        ]
                    ),
                    album(
                        id: "untagged",
                        name: "Catalog Only Album",
                        musicBrainzID: nil,
                        artist: "Catalog Only Artist"
                    )
                ]
            ],
            details: [
                "untagged": album(
                    id: "untagged",
                    name: "Catalog Only Album",
                    musicBrainzID: nil,
                    artist: "Catalog Only Artist"
                )
            ]
        )
        let provider = NavidromeLibraryProvider(
            connection: CatalogConnectionStub(),
            client: client
        )

        await provider.refreshCatalog()

        XCTAssertTrue(provider.containsArtist(named: "Patricia Barber"))
        XCTAssertTrue(provider.containsArtist(named: "Guest"))
        XCTAssertFalse(provider.containsArtist(named: "Catalog Only Artist"))
        XCTAssertFalse(provider.containsArtist(named: "Patricia"))
        XCTAssertFalse(provider.containsArtist(named: "Barber"))
        XCTAssertTrue(
            provider.containsReleaseGroup(
                title: "Cafe Blue",
                artistName: "Patricia Barber"
            )
        )
        XCTAssertTrue(
            provider.containsReleaseGroup(
                title: "Café Blue",
                artistName: "Guest"
            )
        )
        XCTAssertFalse(
            provider.containsReleaseGroup(
                title: "Cafe",
                artistName: "Patricia Barber"
            )
        )
        XCTAssertFalse(
            provider.containsReleaseGroup(
                title: "Catalog Only Album",
                artistName: "Catalog Only Artist"
            )
        )
    }

    @MainActor
    func testCatalogSearchUsesRefreshedAlbumsWithoutPerRowRequests() async {
        let client = CatalogClientStub(
            pages: [
                0: [
                    album(
                        id: "nevermind",
                        name: "Nevermind",
                        musicBrainzID: listReleaseID,
                        artist: "Nirvána",
                        songs: [
                            song(
                                id: "song",
                                musicBrainzID: uniqueRecordingID,
                                title: "Smells Like Teen Spirit",
                                suffix: "flac"
                            )
                        ]
                    ),
                    album(
                        id: "untagged",
                        name: "Nevermind",
                        musicBrainzID: nil,
                        artist: "Nirvana"
                    )
                ]
            ],
            details: [
                "untagged": album(
                    id: "untagged",
                    name: "Nevermind",
                    musicBrainzID: nil,
                    artist: "Nirvana"
                )
            ]
        )
        let provider = NavidromeLibraryProvider(
            connection: CatalogConnectionStub(),
            client: client
        )

        XCTAssertTrue(
            provider.searchCatalog(
                query: .releases(artist: "Nirvana", text: "Nevermind"),
                limit: 50
            )
                .isEmpty
        )
        await provider.refreshCatalog()
        let detailRequestsAfterRefresh = await client.requestedDetailIDs()

        let releaseMatches = provider.searchCatalog(
            query: .releases(artist: "Nirvana", text: "Never-mind"),
            limit: 50
        )
        let trackMatches = provider.searchCatalog(
            query: .releases(artist: "Nirvana", text: "Teen Spirit"),
            limit: 50
        )
        let detailRequestsAfterSearch = await client.requestedDetailIDs()

        XCTAssertEqual(releaseMatches.map(\.releaseID), [listReleaseID])
        XCTAssertEqual(trackMatches.map(\.releaseID), [listReleaseID])
        XCTAssertEqual(detailRequestsAfterSearch, detailRequestsAfterRefresh)
    }

    @MainActor
    func testTrackTitleSearchSurvivesSummaryRefreshAndUsesNewAlbumDetails() async throws {
        let summary = album(id: "one", name: "Nevermind", musicBrainzID: listReleaseID, artist: "Nirvána")
        let original = song(id: "song", musicBrainzID: uniqueRecordingID, title: "Smells Like Teen Spirit")
        let client = CatalogClientStub(
            pages: [0: [summary]],
            details: ["one": album(id: "one", musicBrainzID: listReleaseID, songs: [original])]
        )
        let provider = NavidromeLibraryProvider(connection: CatalogConnectionStub(), client: client)
        let originalQuery = LibraryCatalogQuery.fromUserInput("Nirvana, Teen Spirit")
        let updatedQuery = LibraryCatalogQuery.fromUserInput(", In Bloom")

        await provider.refreshCatalog()
        await provider.prepareTrackAvailability(forRelease: listReleaseID)
        XCTAssertEqual(provider.searchCatalog(query: originalQuery, limit: 50).map(\.releaseID), [listReleaseID])

        await provider.refreshCatalog()
        XCTAssertEqual(provider.searchCatalog(query: originalQuery, limit: 50).map(\.releaseID), [listReleaseID])
        let requestsAfterSearch = await client.requestedDetailIDs()
        XCTAssertEqual(requestsAfterSearch, ["one"])

        let updated = song(id: "song", musicBrainzID: uniqueRecordingID, title: "In Bloom")
        await client.setAlbum(album(id: "one", musicBrainzID: listReleaseID, songs: [updated]))
        await provider.prepareTrackAvailability(forRelease: listReleaseID)
        XCTAssertTrue(provider.searchCatalog(query: originalQuery, limit: 50).isEmpty)
        XCTAssertEqual(provider.searchCatalog(query: updatedQuery, limit: 50).map(\.releaseID), [listReleaseID])
    }

    @MainActor
    func testTrackTitleSearchDropsTitlesForEmptyReplacedOrRemovedAlbums() async throws {
        let catalogue = """
        {"id":"one","name":"Nevermind","musicBrainzId":"\(listReleaseID)",
         "song":[{"id":"song","title":"In Bloom"}]}
        """
        let listed = try JSONDecoder().decode(OpenSubsonicAlbum.self, from: Data(catalogue.utf8))
        let explicitEmpty = """
        {"id":"one","name":"Nevermind","musicBrainzId":"\(listReleaseID)","song":[]}
        """
        let empty = try JSONDecoder().decode(OpenSubsonicAlbum.self, from: Data(explicitEmpty.utf8))
        let replacement = album(id: "two", musicBrainzID: listReleaseID)
        let client = CatalogClientStub(pages: [0: [listed]])
        let provider = NavidromeLibraryProvider(connection: CatalogConnectionStub(), client: client)
        let query = LibraryCatalogQuery.fromUserInput(", In Bloom")

        for refreshedPage in [[empty], [replacement], []] {
            await client.setFirstPage([listed])
            await provider.refreshCatalog()
            XCTAssertEqual(provider.searchCatalog(query: query, limit: 50).map(\.releaseID), [listReleaseID])

            await client.setFirstPage(refreshedPage)
            await provider.refreshCatalog()
            XCTAssertTrue(provider.searchCatalog(query: query, limit: 50).isEmpty)
        }
    }

    @MainActor
    func testPlaybackQueueReconstructsAlbumAroundRendererSong() async throws {
        let first = song(
            id: "song-1",
            musicBrainzID: uniqueRecordingID,
            albumID: "album-1",
            track: 1,
            title: "First",
            suffix: "flac",
            contentType: "audio/flac",
            size: 1_000,
            duration: 180
        )
        let second = song(
            id: "song-2",
            musicBrainzID: duplicateRecordingID,
            albumID: "album-1",
            track: 2,
            title: "Second",
            suffix: "m4a",
            contentType: "audio/mp4",
            size: 2_000,
            duration: 240
        )
        let provider = NavidromeLibraryProvider(
            connection: CatalogConnectionStub(),
            client: CatalogClientStub(
                details: [
                    "album-1": album(
                        id: "album-1",
                        name: "Renderer Album",
                        musicBrainzID: listReleaseID,
                        artist: "Album Artist",
                        songs: [first, second]
                    )
                ]
            )
        )

        let queue = try await provider.playbackQueue(
            containingNavidromeSongID: "song-2"
        )

        XCTAssertEqual(queue.selectedIndex, 1)
        XCTAssertEqual(queue.items.map(\.id), ["song-1", "song-2"])
        XCTAssertEqual(queue.items.map(\.track.title), ["First", "Second"])
        XCTAssertEqual(queue.items.map(\.track.albumTitle), [
            "Renderer Album", "Renderer Album"
        ])
        guard case .remoteAudio(let asset) = queue.items[1].source else {
            return XCTFail("Expected a resolved Navidrome asset")
        }
        XCTAssertEqual(asset.providerItemID, "song-2")
        XCTAssertEqual(asset.suffix, "m4a")
    }

    @MainActor
    func testSizeRecoveryFetchesTheExactSongAndUsesFreshStreamMetadata() async throws {
        let cached = song(id: "song-1", musicBrainzID: uniqueRecordingID, suffix: "m4a", size: 2_000)
        let updated = song(
            id: "song-1", musicBrainzID: uniqueRecordingID, suffix: "flac", contentType: "audio/flac", size: 2_500
        )
        let client = CatalogClientStub(details: [
            "album-1": album(id: "album-1", musicBrainzID: listReleaseID, songs: [updated])
        ])
        let asset = NavidromeRemoteAudioByteSourceProvider.playbackAsset(
            for: cached, size: 2_000, connection: CatalogConnectionStub(), client: client
        )

        let refreshed = try await asset.byteSourceProvider.refreshedAsset(reportedSize: 2_500)
        let replacement = try XCTUnwrap(refreshed)
        XCTAssertEqual(replacement.providerItemID, cached.id)
        XCTAssertEqual(replacement.suffix, "flac")
        XCTAssertEqual(replacement.contentType, "audio/flac")
        XCTAssertEqual(try replacement.byteSourceProvider.makeByteSource().length, 2_500)
        let songIDs = await client.requestedSongIDs()
        XCTAssertEqual(songIDs, [cached.id])

        let unconfirmed = try await asset.byteSourceProvider.refreshedAsset(reportedSize: 2_800)
        XCTAssertNil(unconfirmed)
    }

    private func album(
        id: String,
        name: String? = nil,
        musicBrainzID: String?,
        artist: String? = nil,
        artists: [OpenSubsonicArtist] = [],
        songs: [OpenSubsonicSong]? = nil
    ) -> OpenSubsonicAlbum {
        OpenSubsonicAlbum(
            id: id,
            name: name ?? "Album \(id)",
            musicBrainzID: musicBrainzID,
            artist: artist,
            artists: artists,
            songs: songs
        )
    }

    private func artist(id: String, name: String) -> OpenSubsonicArtist {
        OpenSubsonicArtist(id: id, name: name)
    }

    private func song(
        id: String,
        musicBrainzID: String?,
        albumID: String? = nil,
        discNumber: Int? = nil,
        track: Int? = nil,
        title: String? = nil,
        suffix: String? = nil,
        contentType: String? = nil,
        size: Int64? = nil,
        duration: Int? = nil
    ) -> OpenSubsonicSong {
        OpenSubsonicSong(
            id: id,
            albumID: albumID,
            musicBrainzID: musicBrainzID,
            discNumber: discNumber,
            track: track,
            title: title,
            suffix: suffix,
            contentType: contentType,
            size: size,
            duration: duration
        )
    }

    private func trackIdentity(
        recordingID: String?,
        allowsRecordingFallback: Bool = true,
        mediumPosition: Int? = nil,
        trackPosition: Int? = nil
    ) -> LibraryTrackIdentity {
        LibraryTrackIdentity(
            releaseID: listReleaseID,
            releaseTrackID: "release-track",
            recordingID: recordingID,
            allowsRecordingFallback: allowsRecordingFallback,
            mediumPosition: mediumPosition,
            trackPosition: trackPosition
        )
    }
}

@MainActor
private final class CatalogConnectionStub: NavidromeCatalogConnectionProviding {
    private let profile = NavidromeServerProfile(
        name: "Test", baseURL: URL(string: "https://music.example.com")!, username: "listener"
    )

    func catalogCredentials() throws -> NavidromeCatalogCredentials {
        NavidromeCatalogCredentials(profile: profile, password: "password")
    }
}

private actor CatalogClientStub: OpenSubsonicCatalogClientProtocol {
    private var pages: [Int: [OpenSubsonicAlbum]]
    private var details: [String: OpenSubsonicAlbum]
    private var error: Error?
    private let delayNanoseconds: UInt64
    private var offsets = [Int]()
    private var detailIDs = [String]()
    private var songIDs = [String]()
    private var beforeNextAlbumResponse: (@Sendable () async -> Void)?

    init(
        pages: [Int: [OpenSubsonicAlbum]] = [:],
        details: [String: OpenSubsonicAlbum] = [:],
        error: Error? = nil,
        delayNanoseconds: UInt64 = 0
    ) {
        self.pages = pages
        self.details = details
        self.error = error
        self.delayNanoseconds = delayNanoseconds
    }

    func albumListPage(
        profile: NavidromeServerProfile,
        password: String,
        offset: Int,
        size: Int
    ) async throws -> [OpenSubsonicAlbum] {
        if delayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: delayNanoseconds)
        }
        if let error { throw error }
        offsets.append(offset)
        return pages[offset] ?? []
    }

    func album(
        profile: NavidromeServerProfile,
        password: String,
        id: String
    ) async throws -> OpenSubsonicAlbum {
        detailIDs.append(id)
        guard let album = details[id] else { throw CatalogTestError.failed }
        let wait = beforeNextAlbumResponse
        beforeNextAlbumResponse = nil
        await wait?()
        return album
    }

    func song(
        profile: NavidromeServerProfile,
        password: String,
        id: String
    ) async throws -> OpenSubsonicSong {
        songIDs.append(id)
        guard let song = details.values
            .lazy
            .flatMap(\.songs)
            .first(where: { $0.id == id }) else {
            throw CatalogTestError.failed
        }
        return song
    }

    func requestedOffsets() -> [Int] {
        offsets
    }

    func requestedDetailIDs() -> [String] {
        detailIDs
    }

    func requestedSongIDs() -> [String] {
        songIDs
    }

    func setError(_ error: Error?) {
        self.error = error
    }

    func setAlbum(_ album: OpenSubsonicAlbum) { details[album.id] = album }

    func setFirstPage(_ albums: [OpenSubsonicAlbum]) { pages[0] = albums }

    func removeAlbum(id: String) { details[id] = nil }

    func holdNextAlbumResponse(_ wait: @escaping @Sendable () async -> Void) {
        beforeNextAlbumResponse = wait
    }
}

private actor CatalogDetailGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false

    func wait(started: XCTestExpectation) async {
        started.fulfill()
        guard !released else { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

private enum CatalogTestError: LocalizedError {
    case failed

    var errorDescription: String? { "Catalog failed" }
}
