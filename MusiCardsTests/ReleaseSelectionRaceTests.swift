import XCTest
@testable import MusiCards

final class ReleaseSelectionRaceTests: XCTestCase {
    @MainActor
    func testStreamingLookupWaitsForReleaseCardAndRequestsOnlyNewestFiveEditions() async throws {
        let group = MBReleaseGroupRef(id: "group", title: "Album")
        let medium = MBMedium(position: 1, trackCount: nil, format: "Digital Media", tracks: nil)
        func edition(_ index: Int) -> MBReleaseSearchResult {
            MBReleaseSearchResult(
                id: "edition-\(index)", title: "Edition", date: String(1990 + index),
                media: [medium]
            )
        }
        let detailIDs = StreamingDetailProbe()
        var offsets: [Int] = []
        let model = makeTestAppModel(
            playbackEngine: PendingPlaybackEngine(),
            releaseDetailLoader: { id in
                if id != "physical" { await detailIDs.record(id) }
                return MBRelease(
                    id: id, title: id, artistCredit: nil, date: nil, country: nil, barcode: nil,
                    disambiguation: nil, labelInfo: nil,
                    media: id == "physical" ? nil : [medium],
                    releaseGroup: group,
                    relations: [MBRelation(url: MBRelationURL(resource: "https://open.spotify.com/album/\(id)"))],
                    annotation: nil
                )
            },
            releaseCoverLoader: { _ in nil },
            streamingEditionsLoader: { _, _, offset in
                offsets.append(offset)
                return offset == 0 ? ((0..<15).map(edition), true) : ((15..<30).map(edition), false)
            }
        )
        model.selectRelease(row(id: "physical"))
        model.deckSelection = DeckSelection(activeID: .tracks, activeSlotIndex: MusiCardID.tracks.slotIndex)
        await model.releaseLoadTask?.value
        XCTAssertTrue(offsets.isEmpty)
        XCTAssertNil(model.streamingLinksTask)

        model.deckSelection = DeckSelection(activeID: .release, activeSlotIndex: MusiCardID.release.slotIndex)
        let lookup = try XCTUnwrap(model.streamingLinksTask)
        await lookup.value
        let requested = await detailIDs.ids
        XCTAssertEqual(offsets, [0, 15])
        XCTAssertEqual(requested, (25..<30).reversed().map { "edition-\($0)" })
        XCTAssertNotNil(model.borrowedStreamingLinks.spotify)
    }

    @MainActor
    func testBorrowedStreamingLinksChooseNewestReleasePerService() throws {
        func release(_ id: String, _ date: String, _ links: [String]) throws -> MBRelease {
            let relations = links.map { ["url": ["resource": $0]] }
            let data = try JSONSerialization.data(withJSONObject: [
                "id": id, "title": "Edition \(id)", "date": date,
                "media": [["format": "Digital Media"]],
                "relations": relations
            ])
            return try JSONDecoder().decode(MBRelease.self, from: data)
        }

        var chosen = BorrowedStreamingLinks()
        chosen.consider(try release("old", "2020-01-01", [
            "https://open.spotify.com/album/old", "https://music.apple.com/album/old",
            "https://tidal.com/album/old"
        ]))
        chosen.consider(try release("new", "2022-01-01", [
            "https://open.spotify.com/album/new", "https://tidal.com/album/new"
        ]))

        XCTAssertEqual(chosen.spotify?.releaseTitle, "Edition new")
        XCTAssertEqual(chosen.tidal?.releaseDate, "2022-01-01")
        XCTAssertEqual(chosen.appleMusic?.releaseTitle, "Edition old")
        XCTAssertNil(chosen.qobuz)
    }

    @MainActor
    func testAdoptedArtworkLoadsEvenWhileBrowsingAnotherRelease() async throws {
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC")!
        let cover = try XCTUnwrap(PlatformImage(data: png))
        let model = makeTestAppModel(
            playbackEngine: PendingPlaybackEngine(),
            releaseDetailLoader: { Self.release(id: $0) },
            releaseCoverLoader: { _ in cover }
        )
        let track = PlaybackTrack(
            id: "song", releaseTrackID: nil, recordingID: nil, releaseID: "playing",
            title: "Song", artist: "Artist", albumTitle: "Album", duration: 180, artworkData: nil
        )
        let queue = ReleasePlaybackQueue(items: [PlaybackQueueItem(
            track: track, source: .localFile(URL(fileURLWithPath: "/tmp/song.flac"))
        )], selectedIndex: 0)
        await model.playbackController.replaceQueue(with: queue.items)
        model.selectRelease(row(id: "browsing"))
        await model.preloadPlaybackArtwork(from: queue)
        XCTAssertNotNil(model.playbackController.currentItem?.track.artworkData)
        XCTAssertEqual(model.selectedReleaseID, "browsing")
        XCTAssertEqual(model.playbackController.currentItem?.id, "song")
    }

    @MainActor
    func testLatestReleaseSelectionWinsWhenOlderSuccessFinishesLast() async {
        let gate = TestResponseGate()
        defer { gate.open() }
        let model = makeModel { id in
            if id == "A" {
                await gate.wait()
            }
            return Self.release(id: id)
        }

        model.selectRelease(row(id: "A"))
        let first = model.releaseLoadTask
        await eventually { gate.isWaiting }
        model.selectRelease(row(id: "B"))

        await eventually {
            model.selectedRelease?.id == "B" && !model.isLoadingRelease
        }
        gate.open()
        await first?.value

        XCTAssertEqual(model.selectedReleaseID, "B")
        XCTAssertEqual(model.selectedRelease?.id, "B")
        XCTAssertNil(model.releaseError)
    }

    @MainActor
    func testLateReleaseLoadPreservesManualCardChange() async {
        let gate = TestResponseGate()
        defer { gate.open() }
        let model = makeModel { id in
            await gate.wait()
            return Self.release(id: id)
        }
        model.selectRelease(row(id: "late-navigation"), activateImmediately: true)
        await eventually { gate.isWaiting }
        model.deckSelection = DeckSelection(activeID: .tracks, activeSlotIndex: MusiCardID.tracks.slotIndex)

        gate.open()
        await model.releaseLoadTask?.value
        XCTAssertEqual(model.selectedRelease?.id, "late-navigation")
        XCTAssertFalse(model.isLoadingRelease)
        XCTAssertEqual(model.deckSelection.activeID, .tracks)
    }

    @MainActor
    func testDeferredReleaseActivationRequiresUnchangedNavigation() async {
        let model = makeModel { id in Self.release(id: id) }
        model.selectRelease(row(id: "deferred-navigation"))
        model.deckSelection = DeckSelection(activeID: .search, activeSlotIndex: MusiCardID.search.slotIndex)
        model.deckSelection = DeckSelection(activeID: .home, activeSlotIndex: MusiCardID.home.slotIndex)

        await eventually { model.selectedRelease?.id == "deferred-navigation" && !model.isLoadingRelease }
        XCTAssertEqual(model.deckSelection.activeID, .home)
    }

    @MainActor
    func testOlderReleaseFailureCannotClearNewerSuccess() async {
        let gate = TestResponseGate()
        defer { gate.open() }
        let model = makeModel { id in
            if id == "A" {
                await gate.wait()
                throw ReleaseLoadTestError.failed
            }
            return Self.release(id: id)
        }

        model.selectRelease(row(id: "A"))
        let first = model.releaseLoadTask
        await eventually { gate.isWaiting }
        model.selectRelease(row(id: "B"))

        await eventually {
            model.selectedRelease?.id == "B" && !model.isLoadingRelease
        }
        gate.open()
        await first?.value

        XCTAssertEqual(model.selectedReleaseID, "B")
        XCTAssertEqual(model.selectedRelease?.id, "B")
        XCTAssertNil(model.releaseError)
    }

    @MainActor
    func testAdoptedPlaybackPreloadsCardsWithoutLeavingPlayer() async {
        let model = makeTestAppModel(
            playbackEngine: PendingPlaybackEngine(),
            releaseDetailLoader: { id in
                Self.release(id: id)
            },
            releaseCoverLoader: { _ in nil },
            artistDetailLoader: { _ in throw ReleaseLoadTestError.failed },
            artistReleaseGroupsLoader: { _, _, _ in ([], false) },
            artistWikipediaLoader: { _ in nil }
        )
        model.deckSelection = DeckSelection<MusiCardID>(
            activeID: .player,
            activeSlotIndex: MusiCardID.player.slotIndex
        )
        let track = PlaybackTrack(
            id: "song-1",
            releaseTrackID: nil,
            recordingID: "recording-1",
            releaseID: "release-1",
            title: "Song",
            artist: "Artist",
            albumTitle: "Release",
            duration: 180,
            artworkData: nil
        )
        let queue = ReleasePlaybackQueue(
            items: [
                PlaybackQueueItem(
                    track: track,
                    source: .localFile(URL(fileURLWithPath: "/tmp/song.flac"))
                )
            ],
            selectedIndex: 0
        )

        await model.preloadPlaybackContext(from: queue)

        XCTAssertEqual(model.deckSelection.activeID, .player)
        XCTAssertEqual(model.selectedRelease?.id, "release-1")
        XCTAssertNil(model.selectedArtistID)
        XCTAssertFalse(model.showsNavigationLoadingIndicator)
    }

    @MainActor
    func testUnambiguousArtistRejectsCollaborationsAndVariousArtists() {
        let solo = MBArtist(id: "solo", name: "Solo")
        let soloRelease = release(
            id: "solo-release",
            artistCredit: [
                MBArtistCredit(name: "Solo", artist: solo, joinPhrase: "")
            ]
        )
        XCTAssertEqual(
            MusiCardsAppModel.unambiguousArtist(in: soloRelease)?.id,
            "solo"
        )

        let collaboration = release(
            id: "collaboration",
            artistCredit: [
                MBArtistCredit(name: "One", artist: solo, joinPhrase: " & "),
                MBArtistCredit(
                    name: "Two",
                    artist: MBArtist(id: "two", name: "Two"),
                    joinPhrase: ""
                )
            ]
        )
        XCTAssertNil(MusiCardsAppModel.unambiguousArtist(in: collaboration))

        let various = MBArtist(
            id: "89ad4ac3-39f7-470e-963a-56509c546377",
            name: "Various Artists"
        )
        XCTAssertNil(
            MusiCardsAppModel.unambiguousArtist(
                in: release(
                    id: "various",
                    artistCredit: [
                        MBArtistCredit(
                            name: "Various Artists",
                            artist: various,
                            joinPhrase: ""
                        )
                    ]
                )
            )
        )
    }

    @MainActor
    private func makeModel(
        loader: @escaping @Sendable (String) async throws -> MBRelease
    ) -> MusiCardsAppModel {
        makeTestAppModel(
            playbackEngine: PendingPlaybackEngine(),
            releaseDetailLoader: loader,
            releaseCoverLoader: { _ in nil }
        )
    }

    private func row(id: String) -> SearchReleaseRow {
        SearchReleaseRow(
            id: id,
            title: "Release \(id)",
            artistLine: "Artist",
            metaLine: "",
            disambiguation: "",
            hasCoverArt: false
        )
    }

    nonisolated private static func release(id: String) -> MBRelease {
        MBRelease(
            id: id,
            title: "Release \(id)",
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

    @MainActor
    private func release(
        id: String,
        artistCredit: [MBArtistCredit]
    ) -> MBRelease {
        MBRelease(
            id: id,
            title: "Release \(id)",
            artistCredit: artistCredit,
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

}

private actor StreamingDetailProbe {
    private(set) var ids: [String] = []
    func record(_ id: String) { ids.append(id) }
}

private enum ReleaseLoadTestError: Error {
    case failed
}
