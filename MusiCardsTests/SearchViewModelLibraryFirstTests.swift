import Foundation
import XCTest
@testable import MusiCards

final class SearchViewModelLibraryFirstTests: XCTestCase {
    @MainActor
    func testLibraryDiscographyContinuesAcrossHiddenPagesAndRetriesTheFailedOffset() async {
        let provider = TestLibraryProvider(source: .local)
        provider.catalogReleases = [LibraryCatalogRelease(
            releaseID: "owned-edition", title: "Owned album", artistName: "Example Artist"
        )]
        let manager = LibraryManager(provider: provider, metadataService: SearchServiceStub())
        manager.rememberReleaseGroup(id: "owned-group", releaseIDs: ["owned-edition"])
        let loader = LibraryDiscographyPageProbe()
        let model = makeTestAppModel(
            playbackEngine: PendingPlaybackEngine(), libraryManager: manager,
            artistDetailLoader: { _ in throw URLError(.resourceUnavailable) },
            artistReleaseGroupsLoader: { _, _, offset in try await loader.load(offset: offset) },
            recentContentCache: RecentContentCache(
                fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            )
        )
        model.searchViewModel.searchScope = .libraryOnly
        model.selectArtist(SearchArtistRow(id: "artist", name: "Example Artist", lifeSpan: ""))
        await eventually { model.hasMoreReleaseGroups && !model.isLoadingArtistDiscography }

        model.loadMoreReleaseGroupsIfNeeded()
        await eventually { model.releaseGroupPaginationError != nil && !model.isLoadingMoreReleaseGroups }
        model.loadMoreReleaseGroupsIfNeeded()
        let offsetsBeforeRetry = await loader.offsets
        XCTAssertEqual(offsetsBeforeRetry, [0, 1])

        model.retryReleaseGroupPagination()
        await eventually {
            model.artistReleaseGroups.last?.id == "owned-group" && !model.isLoadingMoreReleaseGroups
        }
        let offsetsAfterRetry = await loader.offsets
        XCTAssertEqual(offsetsAfterRetry, [0, 1, 1, 2, 3])
        XCTAssertTrue(model.hasMoreReleaseGroups)
        XCTAssertNil(model.releaseGroupPaginationError)
        XCTAssertEqual(manager.libraryDiscography(
            artistID: "artist", musicBrainzGroups: model.artistReleaseGroups
        ).map(\.id), ["owned-group"])

        model.loadMoreReleaseGroupsIfNeeded()
        await eventually { !model.hasMoreReleaseGroups && !model.isLoadingMoreReleaseGroups }
        let finalOffsets = await loader.offsets
        XCTAssertEqual(finalOffsets, [0, 1, 1, 2, 3, 4])
    }

    @MainActor
    func testOwnedEditionCreditingComposerAppearsOutsideArtistBrowseAndOpensItsVersions() async throws {
        let releaseID = "00000000-0000-0000-0000-000000000001"
        let groupID = "00000000-0000-0000-0000-000000000002"
        let artistID = "00000000-0000-0000-0000-000000000003"
        let otherArtistID = "00000000-0000-0000-0000-000000000004"
        let credit = "Edvard Grieg, Robert Schumann; Orchestra"
        let provider = TestLibraryProvider(source: .local)
        provider.catalogReleases = [
            LibraryCatalogRelease(releaseID: releaseID, title: "Piano Concertos: Local Edition", artistName: credit)
        ]
        let service = SearchServiceStub()
        service.behaviors["reid:\(releaseID)"] = .results([
            MBReleaseSearchResult(id: releaseID, title: "Piano Concertos: Local Edition", artistCredit: [
                MBArtistCredit(name: "Edvard Grieg", artist: MBArtist(id: artistID, name: "Edvard Grieg"), joinPhrase: ", "),
                MBArtistCredit(name: "Robert Schumann", artist: MBArtist(id: otherArtistID, name: "Robert Schumann"), joinPhrase: "; ")
            ], releaseGroup: MBReleaseGroupRef(
                id: groupID, title: "Grieg & Schumann: Piano Concertos",
                primaryType: "Album", secondaryTypes: ["Compilation"]
            ))
        ])
        service.releaseGroupSearchResults = [MBReleaseGroupSummary(
            id: groupID, title: "Grieg & Schumann: Piano Concertos",
            primaryType: "Album", secondaryTypes: ["Compilation"], firstReleaseDate: "1994", disambiguation: nil
        )]
        let manager = LibraryManager(provider: provider, metadataService: service)
        let model = SearchViewModel(
            service: service, libraryManager: manager, searchDebounceNanoseconds: 0
        )
        model.searchScope = .libraryOnly
        model.searchQuery = "Grieg"
        model.queryDidChange()
        await eventually { model.artistRows.count == 1 && !model.isSearching }

        let row = try XCTUnwrap(model.artistRows.first)
        let selected = await manager.artistForLibraryCredit(row)
        let artist = try XCTUnwrap(selected)
        XCTAssertEqual(artist.id, artistID)
        let groups = manager.libraryDiscography(artistID: artist.id, musicBrainzGroups: [])
        let group = try XCTUnwrap(groups.first)
        XCTAssertEqual(groups.map(\.id), [groupID])
        XCTAssertEqual(groupedDiscographySections(from: groups).map(\.title), ["Compilation"])
        XCTAssertNil(group.firstReleaseDate)
        XCTAssertTrue(manager.containsReleaseGroup(id: group.id))
        XCTAssertTrue(manager.libraryDiscography(artistID: "different-grieg", musicBrainzGroups: []).isEmpty)

        await manager.prepareDiscographyMetadata(for: groups)
        await manager.prepareDiscographyMetadata(for: groups)
        let enriched = manager.libraryDiscography(artistID: artist.id, musicBrainzGroups: [])
        XCTAssertEqual(enriched.map(\.firstReleaseDate), ["1994"])
        XCTAssertEqual(service.requestedGroupMetadataIDs, [[groupID]])

        let browseGroup = MBReleaseGroupSummary(
            id: groupID, title: group.title, primaryType: "Album", secondaryTypes: ["Live"],
            firstReleaseDate: "1993", disambiguation: nil
        )
        XCTAssertEqual(manager.libraryDiscography(artistID: artist.id, musicBrainzGroups: [browseGroup]), [browseGroup])

        model.loadReleaseGroupResults(releaseGroupID: group.id, releaseTitle: group.title, artistName: artist.name)
        await eventually { model.releaseResults.map(\.id) == [releaseID] && !model.isSearching }
        XCTAssertEqual(service.requestedQueries, ["reid:\(releaseID)"])

        provider.catalogReleases = []
        XCTAssertTrue(manager.libraryDiscography(artistID: artist.id, musicBrainzGroups: []).isEmpty)
    }

    @MainActor
    func testSharedLibraryCreditOpensTheSearchedCreditedArtistAndVerifiesGroup() async throws {
        let releaseID = "00000000-0000-0000-0000-000000000001"
        let groupID = "00000000-0000-0000-0000-000000000002"
        let steveID = "00000000-0000-0000-0000-000000000003"
        let johnID = "00000000-0000-0000-0000-000000000004"
        let credit = "Steve Khan, John Patitucci, Jack DeJohnette"
        let provider = TestLibraryProvider(source: .navidrome)
        provider.catalogReleases = [LibraryCatalogRelease(
            releaseID: releaseID,
            title: "The Green Field = El Prado Verde",
            artistName: credit
        )]
        let service = SearchServiceStub()
        service.behaviors["reid:\(releaseID)"] = .results([
            MBReleaseSearchResult(
                id: releaseID,
                title: "The Green Field = El Prado Verde",
                artistCredit: [
                    // Deliberately not in display order: selection uses identity,
                    // never the first name in the library's combined credit.
                    MBArtistCredit(name: "John Patitucci", artist: MBArtist(id: johnID, name: "John Patitucci"), joinPhrase: ", "),
                    MBArtistCredit(name: "Steve Khan", artist: MBArtist(id: steveID, name: "Steve Khan"), joinPhrase: nil)
                ],
                releaseGroup: MBReleaseGroupRef(id: groupID, title: "The Green Field")
            )
        ])
        let manager = LibraryManager(provider: provider, metadataService: service)
        let viewModel = SearchViewModel(
            service: service, libraryManager: manager,
            searchDebounceNanoseconds: 0
        )
        viewModel.searchScope = .libraryOnly
        viewModel.searchQuery = "Steve Khan"
        viewModel.queryDidChange()
        await eventually { viewModel.artistRows.count == 1 && !viewModel.isSearching }
        let steveRow = try XCTUnwrap(viewModel.artistRows.first)
        XCTAssertEqual(steveRow.librarySearchTerm, "Steve Khan")
        let steve = await manager.artistForLibraryCredit(steveRow)
        XCTAssertEqual(steve?.id, steveID)
        XCTAssertTrue(manager.containsReleaseGroup(id: groupID))
        XCTAssertFalse(manager.containsReleaseGroup(id: "different-group"))

        let john = await manager.artistForLibraryCredit(SearchArtistRow(
            id: steveRow.id, name: credit, lifeSpan: "", librarySearchTerm: "John Patitucci"
        ))
        XCTAssertEqual(john?.id, johnID)
        XCTAssertEqual(service.requestedQueries, ["reid:\(releaseID)"])

        let ambiguous = await manager.artistForLibraryCredit(SearchArtistRow(
            id: steveRow.id, name: credit, lifeSpan: "", librarySearchTerm: "a"
        ))
        XCTAssertNil(ambiguous, "An ambiguous query must never pick the first credited artist")
        let absent = await manager.artistForLibraryCredit(SearchArtistRow(
            id: steveRow.id, name: credit, lifeSpan: "", librarySearchTerm: "Chaka Khan"
        ))
        XCTAssertNil(absent, "A name is insufficient unless it occurs in the release's MB credits")

        provider.catalogReleases = []
        XCTAssertFalse(manager.containsReleaseGroup(id: groupID))
    }

    @MainActor
    func testReleaseMetadataFailureCanBeRetriedAndRejectsUnrequestedReleases() async {
        let releaseID = "00000000-0000-0000-0000-000000000001"
        let service = SearchServiceStub()
        let query = "reid:\(releaseID)"
        service.behaviors[query] = .failure
        let provider = TestLibraryProvider(source: .local)
        provider.catalogReleases = [
            LibraryCatalogRelease(releaseID: releaseID, title: "Album", artistName: "Artist"),
            LibraryCatalogRelease(releaseID: "unrequested-release", title: "Other", artistName: "Other")
        ]
        let manager = LibraryManager(
            provider: provider, metadataService: service
        )
        await manager.prepareReleaseMetadata(for: [releaseID])
        service.behaviors[query] = .results([
            MBReleaseSearchResult(
                id: "unrequested-release", title: "Wrong result",
                releaseGroup: MBReleaseGroupRef(id: "wrong-group", title: nil)
            )
        ])
        await manager.prepareReleaseMetadata(for: [releaseID])
        XCTAssertEqual(service.requestedQueries.count, 2)
        XCTAssertFalse(manager.containsReleaseGroup(id: "wrong-group"))
        service.behaviors[query] = .results([
            MBReleaseSearchResult(
                id: releaseID, title: "Album",
                releaseGroup: MBReleaseGroupRef(id: "correct-group", title: nil)
            )
        ])
        await manager.prepareReleaseMetadata(for: [releaseID])
        XCTAssertTrue(manager.containsReleaseGroup(id: "correct-group"))
        await manager.prepareReleaseMetadata(for: [releaseID])
        XCTAssertEqual(service.requestedQueries.count, 3, "Only successful metadata is cached")
    }

    @MainActor
    func testCancelledMetadataResponseDoesNotPublishMembership() async {
        let releaseID = "00000000-0000-0000-0000-000000000001"
        let service = SearchServiceStub()
        let gate = TestResponseGate()
        defer { gate.open() }
        service.releaseGates["reid:\(releaseID)"] = gate
        service.behaviors["reid:\(releaseID)"] = .results([
            MBReleaseSearchResult(
                id: releaseID, title: "Album",
                releaseGroup: MBReleaseGroupRef(id: "group", title: nil)
            )
        ])
        let provider = TestLibraryProvider(source: .local)
        provider.catalogReleases = [LibraryCatalogRelease(
            releaseID: releaseID, title: "Album", artistName: "Artist"
        )]
        let manager = LibraryManager(provider: provider, metadataService: service)
        let task = Task { await manager.prepareReleaseMetadata(for: [releaseID]) }
        await eventually { gate.isWaiting }
        task.cancel()
        gate.open()
        await task.value
        XCTAssertFalse(manager.containsReleaseGroup(id: "group"))
    }

    @MainActor
    func testSearchResultDecodesReleaseGroupAndOldArtistRowsRemainReadable() throws {
        let release = try JSONDecoder().decode(MBReleaseSearchResult.self, from: Data(
            #"{"id":"release","title":"Edition title","release-group":{"id":"group","title":"Album title"}}"#.utf8
        ))
        XCTAssertEqual(release.releaseGroup?.id, "group")
        XCTAssertNil(release.releaseGroup?.firstReleaseDate)
        let enrichedRelease = try JSONDecoder().decode(MBReleaseSearchResult.self, from: Data("""
        {"id":"release","title":"Edition title","release-group":{
          "id":"group","title":"Album title","primary-type":"Album",
          "secondary-types":["Compilation"],"first-release-date":"2001-02-03"
        }}
        """.utf8))
        XCTAssertEqual(enrichedRelease.releaseGroup?.primaryType, "Album")
        XCTAssertEqual(enrichedRelease.releaseGroup?.secondaryTypes, ["Compilation"])
        XCTAssertEqual(enrichedRelease.releaseGroup?.firstReleaseDate, "2001-02-03")
        let oldRow = try JSONDecoder().decode(SearchArtistRow.self, from: Data(
            #"{"id":"artist","name":"Steve Khan","lifeSpan":"1947–"}"#.utf8
        ))
        XCTAssertNil(oldRow.librarySearchTerm)
        XCTAssertNil(oldRow.disambiguation)
        let liveRow = SearchArtistRow(
            id: oldRow.id, name: oldRow.name, lifeSpan: oldRow.lifeSpan,
            disambiguation: "American guitarist"
        )
        let encoded = try JSONEncoder().encode(liveRow)
        let storedRow = try JSONDecoder().decode(SearchArtistRow.self, from: encoded)
        XCTAssertEqual(storedRow.id, oldRow.id)
        XCTAssertNil(storedRow.disambiguation, "Display enrichment must not change the recents schema")
    }

    func testLibraryCatalogQueryMakesCommaSyntaxExplicit() {
        XCTAssertEqual(
            SearchViewModel.libraryCatalogQuery(from: "Miles Davis"),
            .artists(matching: "Miles Davis")
        )
        XCTAssertEqual(
            SearchViewModel.libraryCatalogQuery(from: "Miles Davis,"),
            .releases(artist: "Miles Davis", text: nil)
        )
        XCTAssertEqual(
            SearchViewModel.libraryCatalogQuery(
                from: "Miles Davis, Kind of Blue"
            ),
            .releases(artist: "Miles Davis", text: "Kind of Blue")
        )
        XCTAssertEqual(
            SearchViewModel.libraryCatalogQuery(from: ", Kind of Blue"),
            .releases(artist: nil, text: "Kind of Blue")
        )
    }

    @MainActor
    func testLibraryOnlyReleaseSearchDoesNotCallMusicBrainz() async {
        let service = SearchServiceStub()
        let viewModel = makeViewModel(service: service)
        viewModel.searchScope = .libraryOnly

        viewModel.searchQuery = "Nirvana, Nevermind"
        viewModel.queryDidChange()
        await eventually { !viewModel.isSearching }

        XCTAssertTrue(service.requestedQueries.isEmpty)
        XCTAssertTrue(viewModel.releaseResults.isEmpty)
    }

    @MainActor
    func testLibraryOnlyArtistSearchDoesNotCallMusicBrainz() async {
        let service = SearchServiceStub()
        let viewModel = makeViewModel(service: service)
        viewModel.searchScope = .libraryOnly

        viewModel.searchQuery = "Nirvana"
        viewModel.queryDidChange()
        await eventually { !viewModel.isSearching }

        XCTAssertTrue(service.requestedArtistQueries.isEmpty)
        XCTAssertTrue(viewModel.artistRows.isEmpty)
    }

    @MainActor
    func testBarcodeRetryRepeatsTheSameBarcodeRequest() async {
        let service = SearchServiceStub()
        service.behaviors["barcode:0123456789012"] = .failure
        let viewModel = makeViewModel(service: service)

        viewModel.searchByBarcode("0 123456 789012")
        await eventually { viewModel.searchError != nil }

        viewModel.retrySearch()
        await eventually { service.requestedQueries.count == 2 }

        XCTAssertEqual(
            service.requestedQueries,
            ["barcode:0123456789012", "barcode:0123456789012"]
        )
    }

    @MainActor
    func testBarcodeSearchDoesNotAdvertisePagination() async {
        let service = SearchServiceStub()
        service.behaviors["barcode:0123456789012"] = .results(
            (0..<20).map {
                MBReleaseSearchResult(
                    id: "barcode-release-\($0)",
                    title: "Barcode Release \($0)"
                )
            })
        let viewModel = makeViewModel(service: service)

        viewModel.searchByBarcode("0123456789012")
        await eventually { !viewModel.isSearching }

        XCTAssertEqual(viewModel.releaseResults.count, 20)
        XCTAssertTrue(viewModel.releaseResults.allSatisfy(\.hasCoverArt))
        XCTAssertFalse(viewModel.hasMoreResults)
    }

    @MainActor
    func testRecognizedTrackRetryRepeatsRecordingResolution() async {
        let service = SearchServiceStub()
        service.recordingBehavior = .error(SearchTestError.failed)
        let viewModel = makeViewModel(service: service)

        viewModel.searchByRecognizedTrack(
            artist: "Miles Davis",
            title: "So What"
        )
        await eventually { viewModel.searchError != nil }

        viewModel.retrySearch()
        await eventually { service.requestedRecordingQueries.count == 2 }

        XCTAssertEqual(
            service.requestedRecordingQueries,
            ["Miles Davis|So What", "Miles Davis|So What"]
        )
        XCTAssertTrue(service.requestedQueries.isEmpty)
    }

    @MainActor
    func testRecognizedTrackWithoutGroupPublishesAThumbnailRow() async {
        let service = SearchServiceStub()
        let credit = [MBArtistCredit(name: "Miles Davis", artist: nil, joinPhrase: nil)]
        let candidate = MBReleaseSearchResult(id: "release-a", title: "Kind of Blue", artistCredit: credit)
        service.recordingBehavior = .results([
            MBRecordingSearchResult(id: "recording-a", title: "So What", artistCredit: credit, releases: [candidate])
        ])
        service.loadedReleases[candidate.id] = MBRelease(
            id: candidate.id, title: candidate.title, artistCredit: credit,
            date: nil, country: nil, barcode: nil, disambiguation: nil, labelInfo: nil,
            media: [MBMedium(position: 1, trackCount: 1, format: "CD", tracks: [MBTrack(title: "So What")])],
            releaseGroup: nil, relations: nil, annotation: nil
        )
        let viewModel = makeViewModel(service: service)

        viewModel.searchByRecognizedTrack(artist: "Miles Davis", title: "So What")
        await eventually { viewModel.releaseResults.map(\.id) == [candidate.id] && !viewModel.isSearching }
        XCTAssertEqual(viewModel.releaseResults.first?.hasCoverArt, true)
    }

    @MainActor
    func testRecognizedTrackRetryKeepsItsOriginAfterReleaseGroupFailure() async {
        let service = SearchServiceStub()
        let candidate = MBReleaseSearchResult(
            id: "release-a",
            title: "Kind of Blue",
            artistCredit: [
                MBArtistCredit(
                    name: "Miles Davis",
                    artist: nil,
                    joinPhrase: nil
                )
            ]
        )
        service.recordingBehavior = .results([
            MBRecordingSearchResult(
                id: "recording-a",
                title: "So What",
                artistCredit: candidate.artistCredit,
                releases: [candidate]
            )
        ])
        service.loadedReleases["release-a"] = MBRelease(
            id: "release-a",
            title: "Kind of Blue",
            artistCredit: candidate.artistCredit,
            date: nil,
            country: nil,
            barcode: nil,
            disambiguation: nil,
            labelInfo: nil,
            media: [
                MBMedium(
                    position: 1,
                    trackCount: 1,
                    format: "CD",
                    tracks: [MBTrack(title: "So What")]
                )
            ],
            releaseGroup: MBReleaseGroupRef(
                id: "group-a",
                title: "Kind of Blue"
            ),
            relations: nil,
            annotation: nil
        )
        service.releaseGroupPages["group-a"] = [
            0: .error(SearchTestError.failed)
        ]
        let viewModel = makeViewModel(service: service)

        viewModel.searchByRecognizedTrack(
            artist: "Miles Davis",
            title: "So What"
        )
        await eventually { viewModel.searchError != nil }

        viewModel.retrySearch()
        await eventually { service.requestedReleaseGroupIDs.count == 2 }

        XCTAssertEqual(
            service.requestedRecordingQueries,
            ["Miles Davis|So What", "Miles Davis|So What"]
        )
    }

    @MainActor
    func testRecognizedTrackClearsPreviousReleaseMergeState() async {
        let provider = TestLibraryProvider(source: .local)
        provider.catalogReleases = [
            LibraryCatalogRelease(
                releaseID: "owned-release",
                title: "So What",
                artistName: "Miles Davis"
            )
        ]
        let service = SearchServiceStub()
        let viewModel = SearchViewModel(
            service: service,
            libraryManager: LibraryManager(provider: provider),
            searchDebounceNanoseconds: 0
        )

        viewModel.searchQuery = "Miles Davis, So What"
        viewModel.queryDidChange()
        await eventually {
            viewModel.releaseResults.map(\.id) == ["owned-release"]
        }

        viewModel.searchByRecognizedTrack(
            artist: "Miles Davis",
            title: "So What"
        )
        await eventually { !viewModel.isSearching }
        XCTAssertTrue(viewModel.releaseResults.isEmpty)

        provider.availabilitySubject.send()
        await viewModel.libraryRefreshTask?.value

        XCTAssertTrue(viewModel.releaseResults.isEmpty)
    }

    @MainActor
    func testRecognizedTrackWithSameQueryDoesNotSuppressNextUserSearch() async {
        let service = SearchServiceStub()
        let viewModel = makeViewModel(service: service)

        viewModel.searchQuery = "Miles Davis, So What"
        viewModel.queryDidChange()
        await eventually { !viewModel.isSearching }

        viewModel.searchByRecognizedTrack(
            artist: "Miles Davis",
            title: "So What"
        )
        await eventually { !viewModel.isSearching }

        viewModel.searchQuery = "John Coltrane"
        viewModel.queryDidChange()
        await eventually {
            service.requestedArtistQueries.contains("John Coltrane")
        }
    }

    @MainActor
    func testRecognizedTrackDoesNotSuppressUserEditBeforeViewChangeCallback() async {
        let service = SearchServiceStub()
        let viewModel = makeViewModel(service: service)

        viewModel.searchQuery = "Previous artist"
        viewModel.queryDidChange()
        await eventually { !viewModel.isSearching }

        viewModel.searchByRecognizedTrack(
            artist: "Miles Davis",
            title: "So What"
        )
        // The search card may not yet be mounted to deliver its onChange.
        viewModel.searchQuery = "John Coltrane"
        viewModel.queryDidChange()

        await eventually {
            service.requestedArtistQueries.contains("John Coltrane")
        }
    }

    @MainActor
    func testRecognizedTrackViewChangeDoesNotStartTextSearch() async {
        let service = SearchServiceStub()
        let viewModel = makeViewModel(service: service)

        viewModel.searchByRecognizedTrack(
            artist: "Miles Davis",
            title: "So What"
        )
        viewModel.queryDidChange()
        await eventually { !viewModel.isSearching }

        XCTAssertTrue(service.requestedQueries.isEmpty)
        XCTAssertTrue(service.requestedArtistQueries.isEmpty)
    }

    func testSearchCardLabelFollowsExistingSearchMode() {
        XCTAssertEqual(SearchMode.search.cardLabel, "Search")
        XCTAssertEqual(
            SearchMode.releaseGroupResults(releaseGroupID: "rgid").cardLabel,
            "Release Versions"
        )
    }

    @MainActor
    func testTrailingSpaceDoesNotRestartEquivalentArtistSearch() async {
        let service = SearchServiceStub()
        let viewModel = makeViewModel(service: service)

        viewModel.searchQuery = "miles"
        viewModel.queryDidChange()
        await eventually { service.requestedArtistQueries == ["miles"] }

        viewModel.searchQuery = "miles "
        viewModel.queryDidChange()
        await viewModel.searchTask?.value

        XCTAssertEqual(service.requestedArtistQueries, ["miles"])
    }

    @MainActor
    func testTrailingSpaceDoesNotRestartEquivalentReleaseSearch() async {
        let service = SearchServiceStub()
        let viewModel = makeViewModel(service: service)

        viewModel.searchQuery = "miles davis,"
        viewModel.queryDidChange()
        await eventually { service.requestedQueries == ["miles davis,"] }

        viewModel.searchQuery = "miles davis, "
        viewModel.queryDidChange()
        await viewModel.searchTask?.value

        XCTAssertEqual(service.requestedQueries, ["miles davis,"])
    }

    @MainActor
    func testBackspacingEquivalentTrailingSpaceDoesNotRestartReleaseSearch() async {
        let service = SearchServiceStub()
        let viewModel = makeViewModel(service: service)

        viewModel.searchQuery = "miles davis, "
        viewModel.queryDidChange()
        await eventually { service.requestedQueries == ["miles davis,"] }

        viewModel.searchQuery = "miles davis,"
        viewModel.queryDidChange()
        await viewModel.searchTask?.value

        XCTAssertEqual(service.requestedQueries, ["miles davis,"])
    }

    @MainActor
    func testMeaningfulReleaseFragmentStartsNewSearch() async {
        let service = SearchServiceStub()
        let viewModel = makeViewModel(service: service)

        viewModel.searchQuery = "miles davis,"
        viewModel.queryDidChange()
        await eventually { service.requestedQueries.count == 1 }

        viewModel.searchQuery = "miles davis, k"
        viewModel.queryDidChange()
        await eventually { service.requestedQueries.count == 2 }

        XCTAssertEqual(service.requestedQueries, ["miles davis,", "miles davis, k"])
    }

    @MainActor
    func testCommaModeChangeStartsReleaseSearch() async {
        let service = SearchServiceStub()
        let viewModel = makeViewModel(service: service)

        viewModel.searchQuery = "miles davis"
        viewModel.queryDidChange()
        await eventually { service.requestedArtistQueries == ["miles davis"] }

        viewModel.searchQuery = "miles davis,"
        viewModel.queryDidChange()
        await eventually { service.requestedQueries == ["miles davis,"] }
    }

    @MainActor
    func testRetryRepeatsSameNormalizedQueryAfterFailure() async {
        let service = SearchServiceStub()
        service.behaviors["miles davis,"] = .failure
        let viewModel = makeViewModel(service: service)

        viewModel.searchQuery = "miles davis, "
        viewModel.queryDidChange()
        await eventually { viewModel.searchError != nil }

        viewModel.retrySearch()
        await eventually {
            service.requestedQueries.count == 2 && viewModel.searchError != nil
        }

        XCTAssertEqual(service.requestedQueries, ["miles davis,", "miles davis,"])
    }

    @MainActor
    func testCancellationErrorDoesNotPublishSearchError() async {
        let service = SearchServiceStub()
        service.behaviors["miles davis,"] = .error(CancellationError())
        let viewModel = makeViewModel(service: service)

        viewModel.searchQuery = "miles davis,"
        viewModel.queryDidChange()
        await eventually { !viewModel.isSearching }

        XCTAssertNil(viewModel.searchError)
    }

    @MainActor
    func testURLCancellationDoesNotPublishConnectivityError() async {
        let service = SearchServiceStub()
        service.behaviors["miles davis,"] = .error(URLError(.cancelled))
        let viewModel = makeViewModel(service: service)

        viewModel.searchQuery = "miles davis,"
        viewModel.queryDidChange()
        await eventually { !viewModel.isSearching }

        XCTAssertNil(viewModel.searchError)
    }

    @MainActor
    func testMergeKeepsLibraryOrderDeduplicatesAndEnrichesExactMBID() {
        let ownedA = row(id: "A", title: "Owned A")
        let ownedB = row(id: "B", title: "Owned B")
        let enrichedB = row(
            id: "b",
            title: "MusicBrainz B",
            artist: "Enriched Artist",
            metadata: "1991 · US"
        )
        let globalC = row(id: "C", title: "Global C")

        let merged = SearchViewModel.mergeLibraryFirst(
            libraryRows: [ownedA, ownedB],
            musicBrainzRows: [globalC, enrichedB, globalC]
        )

        XCTAssertEqual(merged.map(\.id), ["A", "B", "C"])
        XCTAssertEqual(merged[1].title, "MusicBrainz B")
        XCTAssertEqual(merged[1].artistLine, "Enriched Artist")
        XCTAssertEqual(merged[1].metaLine, "1991 · US")
    }

    @MainActor
    func testLibraryResultSurvivesMusicBrainzFailure() async {
        let provider = TestLibraryProvider(source: .local)
        provider.catalogReleases = [nevermindRelease]
        let service = SearchServiceStub()
        let gate = TestResponseGate()
        defer { gate.open() }
        service.releaseGates["Nirvana, Nevermind"] = gate
        service.behaviors["Nirvana, Nevermind"] = .failure
        let viewModel = SearchViewModel(
            service: service,
            libraryManager: LibraryManager(provider: provider),
            searchDebounceNanoseconds: 0
        )

        viewModel.searchQuery = "Nirvana, Nevermind"
        viewModel.queryDidChange()

        await eventually {
            viewModel.releaseResults.map(\.id) == [self.nevermindRelease.releaseID]
                && !viewModel.isSearching
        }
        await eventually { gate.isWaiting }
        XCTAssertFalse(
            service.completedReleaseQueries.contains("Nirvana, Nevermind")
        )
        gate.open()
        await viewModel.searchTask?.value

        XCTAssertEqual(
            viewModel.releaseResults.map(\.id),
            [nevermindRelease.releaseID]
        )
        XCTAssertNil(viewModel.searchError)
    }

    @MainActor
    func testReleaseVersionPromotesOwnedExactReleaseOutsideFirstPage() async {
        let provider = TestLibraryProvider(source: .local)
        provider.catalogReleases = [nevermindRelease]
        let service = SearchServiceStub()
        let releaseGroupID = "11111111-1111-1111-1111-111111111111"
        let validationQuery = "rgid:\(releaseGroupID) AND (reid:\(nevermindRelease.releaseID))"
        service.behaviors[validationQuery] = .results([
            MBReleaseSearchResult(id: nevermindRelease.releaseID, title: "Nevermind")
        ])

        let viewModel = SearchViewModel(
            service: service,
            libraryManager: LibraryManager(provider: provider),
            searchDebounceNanoseconds: 0
        )
        viewModel.loadReleaseGroupResults(
            releaseGroupID: releaseGroupID,
            releaseTitle: "Nevermind",
            artistName: "Nirvana"
        )

        await eventually {
            viewModel.releaseResults.map(\.id) == [self.nevermindRelease.releaseID]
                && !viewModel.isSearching
        }
        XCTAssertEqual(service.requestedQueries, [validationQuery])
        XCTAssertEqual(viewModel.releaseResults.first?.id, nevermindRelease.releaseID)
    }

    @MainActor
    func testReleaseVersionsPublishThumbnailRowsForOwnedAndUnownedEditions() async {
        let provider = TestLibraryProvider(source: .local)
        provider.catalogReleases = [nevermindRelease]
        let service = SearchServiceStub()
        let groupID = "11111111-1111-1111-1111-111111111111"
        let owned = MBReleaseSearchResult(id: nevermindRelease.releaseID, title: "Nevermind")
        let unowned = MBReleaseSearchResult(id: "other-edition", title: "Nevermind")
        let later = MBReleaseSearchResult(id: "later-edition", title: "Nevermind")
        let validationQuery = "rgid:\(groupID) AND (reid:\(owned.id))"
        service.behaviors[validationQuery] = .results([owned])
        service.releaseGroupPages[groupID] = [
            0: .page([unowned, owned], hasMore: true),
            2: .error(SearchTestError.failed)
        ]
        let viewModel = SearchViewModel(
            service: service,
            libraryManager: LibraryManager(provider: provider),
            searchDebounceNanoseconds: 0
        )

        viewModel.loadReleaseGroupResults(
            releaseGroupID: groupID, releaseTitle: "Nevermind", artistName: "Nirvana"
        )
        await eventually { viewModel.releaseResults.map(\.id) == [owned.id, unowned.id] }

        XCTAssertTrue(viewModel.releaseResults.allSatisfy(\.hasCoverArt))
        guard let lastRow = viewModel.releaseResults.last else { return XCTFail("Missing version rows") }
        viewModel.loadMoreIfNeededForReleaseVersion(currentItem: lastRow)
        await eventually { viewModel.versionPaginationError != nil }
        XCTAssertEqual(viewModel.releaseResults.map(\.id), [owned.id, unowned.id])
        service.releaseGroupPages[groupID]?[2] = .page([owned, later], hasMore: false)
        viewModel.retryReleaseVersionPagination()
        await eventually { viewModel.releaseResults.map(\.id) == [owned.id, unowned.id, later.id] }
        XCTAssertNil(viewModel.versionPaginationError)
        XCTAssertTrue(viewModel.releaseResults.allSatisfy(\.hasCoverArt))
    }

    @MainActor
    func testReleaseVersionRejectsFalseLibraryCandidate() async {
        let provider = TestLibraryProvider(source: .local)
        provider.catalogReleases = [nevermindRelease]
        let service = SearchServiceStub()
        let releaseGroupID = "22222222-2222-2222-2222-222222222222"
        let validationQuery = "rgid:\(releaseGroupID) AND (reid:\(nevermindRelease.releaseID))"
        service.behaviors[validationQuery] = .empty

        let viewModel = SearchViewModel(
            service: service,
            libraryManager: LibraryManager(provider: provider),
            searchDebounceNanoseconds: 0
        )
        viewModel.loadReleaseGroupResults(
            releaseGroupID: releaseGroupID,
            releaseTitle: "Nevermind",
            artistName: "Nirvana"
        )

        await eventually { !viewModel.isSearching }
        XCTAssertTrue(viewModel.releaseResults.isEmpty)
        XCTAssertEqual(service.requestedQueries, [validationQuery])
    }

    @MainActor
    func testStaleReleaseGroupFailureCannotReplaceNewerGroup() async {
        let service = SearchServiceStub()
        let gate = TestResponseGate()
        defer { gate.open() }
        service.groupGates["group-a"] = gate
        service.releaseGroupPages["group-a"] = [
            0: .error(SearchTestError.failed)
        ]
        service.releaseGroupPages["group-b"] = [
            0: .page([], hasMore: false)
        ]
        let viewModel = makeViewModel(service: service)

        viewModel.loadReleaseGroupResults(
            releaseGroupID: "group-a",
            releaseTitle: "Group A",
            artistName: "Artist"
        )
        let first = viewModel.searchTask
        await eventually { gate.isWaiting }

        viewModel.loadReleaseGroupResults(
            releaseGroupID: "group-b",
            releaseTitle: "Group B",
            artistName: "Artist"
        )
        await eventually { !viewModel.isSearching }
        gate.open()
        await first?.value

        XCTAssertEqual(
            viewModel.mode,
            .releaseGroupResults(releaseGroupID: "group-b")
        )
        XCTAssertTrue(viewModel.releaseResults.isEmpty)
        XCTAssertNil(viewModel.searchError)
    }

    @MainActor
    func testMusicBrainzResultsAppendWithoutWaitingForCoverArt() async {
        let provider = TestLibraryProvider(source: .navidrome)
        provider.catalogReleases = [nevermindRelease]
        let service = SearchServiceStub()
        let gate = TestResponseGate()
        defer { gate.open() }
        service.releaseGates["Nirvana, Nevermind"] = gate
        service.behaviors["Nirvana, Nevermind"] = .results(
            [
                MBReleaseSearchResult(
                    id: nevermindRelease.releaseID,
                    title: "Nevermind (MusicBrainz enriched)"
                ),
                MBReleaseSearchResult(
                    id: "6e1d48f7-717c-416e-af35-5d2454a13af2",
                    title: "Another Nevermind Release"
                )
            ])
        let viewModel = SearchViewModel(
            service: service,
            libraryManager: LibraryManager(provider: provider),
            searchDebounceNanoseconds: 0
        )

        viewModel.searchQuery = "Nirvana, Nevermind"
        viewModel.queryDidChange()
        await eventually {
            viewModel.releaseResults.map(\.id) == [self.nevermindRelease.releaseID]
        }
        XCTAssertFalse(
            service.completedReleaseQueries.contains("Nirvana, Nevermind")
        )
        XCTAssertTrue(viewModel.isLoadingMore)

        gate.open()
        await viewModel.searchTask?.value

        XCTAssertEqual(
            viewModel.releaseResults.map(\.id),
            [
                nevermindRelease.releaseID,
                "6e1d48f7-717c-416e-af35-5d2454a13af2"
            ]
        )
        XCTAssertEqual(
            viewModel.releaseResults.first?.title,
            "Nevermind (MusicBrainz enriched)"
        )
        XCTAssertTrue(viewModel.releaseResults.allSatisfy(\.hasCoverArt))
        XCTAssertFalse(viewModel.isLoadingMore)
    }

    @MainActor
    func testReleaseResultsShowTwentyAndRequestNextPageOnlyAtBottom() async {
        let provider = TestLibraryProvider(source: .navidrome)
        provider.catalogReleases = [nevermindRelease]
        let service = SearchServiceStub()
        service.releasePages["Nirvana, Nevermind"] = [
            0: (0..<20).map {
                MBReleaseSearchResult(
                    id: "global-release-\($0)",
                    title: "Global Release \($0)"
                )
            },
            20: (20..<40).map {
                MBReleaseSearchResult(
                    id: "global-release-\($0)",
                    title: "Global Release \($0)"
                )
            }
        ]
        let viewModel = SearchViewModel(
            service: service,
            libraryManager: LibraryManager(provider: provider),
            searchDebounceNanoseconds: 0
        )

        viewModel.searchQuery = "Nirvana, Nevermind"
        viewModel.queryDidChange()

        await eventually {
            viewModel.releaseResults.count == 20
                && !viewModel.isLoadingMore
        }
        XCTAssertEqual(viewModel.releaseResults.first?.id, nevermindRelease.releaseID)
        XCTAssertEqual(service.requestedReleaseOffsets, [0])

        viewModel.loadMoreIfNeededForRelease(
            currentItem: viewModel.releaseResults[18]
        )
        await Task.yield()
        XCTAssertEqual(service.requestedReleaseOffsets, [0])

        viewModel.loadMoreIfNeededForRelease(
            currentItem: viewModel.releaseResults[19]
        )
        await eventually {
            viewModel.releaseResults.count == 40
                && service.requestedReleaseOffsets == [0, 20]
                && !viewModel.isLoadingMore
        }
    }

    @MainActor
    func testCatalogBecomingReadyUpdatesExistingQuery() async {
        let provider = TestLibraryProvider(source: .navidrome)
        let service = SearchServiceStub()
        let viewModel = SearchViewModel(
            service: service,
            libraryManager: LibraryManager(provider: provider),
            searchDebounceNanoseconds: 0
        )
        viewModel.searchQuery = "Nirvana, Nevermind"
        viewModel.queryDidChange()
        await eventually { !viewModel.isSearching }
        XCTAssertTrue(viewModel.releaseResults.isEmpty)

        provider.catalogReleases = [nevermindRelease]
        provider.availabilitySubject.send()

        await eventually {
            viewModel.releaseResults.map(\.id) == [self.nevermindRelease.releaseID]
        }
    }

    @MainActor
    func testSourceSwitchReplacesOwnedResultsForCurrentQuery() async {
        let local = TestLibraryProvider(source: .local)
        local.catalogReleases = [
            LibraryCatalogRelease(
                releaseID: "local-release",
                title: "Shared Album",
                artistName: "Shared Artist"
            )
        ]
        let navidrome = TestLibraryProvider(source: .navidrome)
        navidrome.catalogReleases = [
            LibraryCatalogRelease(
                releaseID: "navidrome-release",
                title: "Shared Album",
                artistName: "Shared Artist"
            )
        ]
        let manager = LibraryManager(
            localProvider: local,
            navidromeProvider: navidrome
        )
        let viewModel = SearchViewModel(
            service: SearchServiceStub(),
            libraryManager: manager,
            searchDebounceNanoseconds: 0
        )
        viewModel.searchQuery = "Shared Artist, Shared Album"
        viewModel.queryDidChange()
        await eventually { viewModel.releaseResults.map(\.id) == ["local-release"] }

        manager.setActiveSource(.navidrome)

        await eventually {
            viewModel.releaseResults.map(\.id) == ["navidrome-release"]
        }
    }

    @MainActor
    func testStaleFailureCannotReplaceNewerLibraryResults() async {
        let provider = TestLibraryProvider(source: .local)
        provider.catalogReleases = [
            LibraryCatalogRelease(
                releaseID: "first",
                title: "First",
                artistName: "Artist"
            ),
            LibraryCatalogRelease(
                releaseID: "second",
                title: "Second",
                artistName: "Artist"
            )
        ]
        let service = SearchServiceStub()
        let gate = TestResponseGate()
        defer { gate.open() }
        service.releaseGates["Artist, First"] = gate
        service.behaviors["Artist, First"] = .failure
        let viewModel = SearchViewModel(
            service: service,
            libraryManager: LibraryManager(provider: provider),
            searchDebounceNanoseconds: 0
        )

        viewModel.searchQuery = "Artist, First"
        viewModel.queryDidChange()
        let first = viewModel.searchTask
        await eventually { gate.isWaiting }

        viewModel.searchQuery = "Artist, Second"
        viewModel.queryDidChange()
        await eventually { viewModel.releaseResults.map(\.id) == ["second"] }
        gate.open()
        await first?.value

        XCTAssertEqual(viewModel.releaseResults.map(\.id), ["second"])
        XCTAssertNil(viewModel.searchError)
    }

    @MainActor
    func testArtistSearchModeDoesNotPublishLibraryReleaseRows() async {
        let provider = TestLibraryProvider(source: .local)
        provider.catalogReleases = [nevermindRelease]
        let service = SearchServiceStub()
        let viewModel = SearchViewModel(
            service: service,
            libraryManager: LibraryManager(provider: provider),
            searchDebounceNanoseconds: 0
        )

        viewModel.searchQuery = "Nirvana"
        viewModel.queryDidChange()

        await eventually { service.requestedArtistQueries == ["Nirvana"] }
        await eventually { !viewModel.isSearching }
        XCTAssertTrue(viewModel.releaseResults.isEmpty)
    }

    @MainActor
    func testReleasePaginationRetriesFailedOffsetWithoutReplacingRows() async throws {
        let query = "Nirvana, Nevermind"
        let service = SearchServiceStub()
        service.releasePages[query] = [
            0: (0..<20).map { MBReleaseSearchResult(id: "release-\($0)", title: "Album \($0)") }
        ]
        let viewModel = makeViewModel(service: service)
        viewModel.searchQuery = query
        viewModel.queryDidChange()
        await eventually { viewModel.releaseResults.count == 20 && !viewModel.isSearching }

        let originalIDs = viewModel.releaseResults.map(\.id)
        let lastRow = try XCTUnwrap(viewModel.releaseResults.last)
        service.behaviors[query] = .failure
        viewModel.loadMoreIfNeededForRelease(currentItem: lastRow)
        await viewModel.searchPaginationTask?.value
        XCTAssertNotNil(viewModel.searchPaginationError)
        XCTAssertEqual(viewModel.releaseResults.map(\.id), originalIDs)

        viewModel.loadMoreIfNeededForRelease(currentItem: lastRow)
        await viewModel.searchPaginationTask?.value
        XCTAssertEqual(service.requestedReleaseOffsets, [0, 20])

        service.releasePages[query]?[20] = [MBReleaseSearchResult(id: "next-release", title: "Next")]
        viewModel.retrySearchPagination()
        await viewModel.searchPaginationTask?.value
        XCTAssertEqual(service.requestedReleaseOffsets, [0, 20, 20])
        XCTAssertEqual(viewModel.releaseResults.map(\.id), originalIDs + ["next-release"])
        XCTAssertNil(viewModel.searchPaginationError)
        XCTAssertFalse(viewModel.hasMoreResults)
    }

    @MainActor
    func testArtistPaginationRetriesFailedOffsetWithoutReplacingRows() async throws {
        let query = "Common Name"
        let service = SearchServiceStub()
        service.artistPages[query] = [
            0: .results(artistResults(prefix: "artist", count: 20)),
            20: .error(SearchTestError.failed)
        ]
        let viewModel = makeViewModel(service: service)
        viewModel.searchQuery = query
        viewModel.queryDidChange()
        await eventually { viewModel.artistRows.count == 20 && !viewModel.isSearching }

        let originalIDs = viewModel.artistRows.map(\.id)
        let lastRow = try XCTUnwrap(viewModel.artistRows.last)
        viewModel.loadMoreIfNeededForArtist(currentItem: lastRow)
        await viewModel.searchPaginationTask?.value
        XCTAssertNotNil(viewModel.searchPaginationError)
        XCTAssertEqual(viewModel.artistRows.map(\.id), originalIDs)

        viewModel.loadMoreIfNeededForArtist(currentItem: lastRow)
        await viewModel.searchPaginationTask?.value
        XCTAssertEqual(service.requestedArtistOffsets, [0, 20])

        service.artistPages[query]?[20] = .results([
            MBArtistSearchResult(id: "next-artist", name: query, lifeSpan: nil)
        ])
        viewModel.retrySearchPagination()
        await viewModel.searchPaginationTask?.value
        XCTAssertEqual(service.requestedArtistOffsets, [0, 20, 20])
        XCTAssertEqual(viewModel.artistRows.map(\.id), originalIDs + ["next-artist"])
        XCTAssertNil(viewModel.searchPaginationError)
        XCTAssertFalse(viewModel.hasMoreResults)
    }

    @MainActor
    func testArtistPaginationKeepsHomonymsAndDeduplicatesByMBID() async throws {
        let service = SearchServiceStub()
        let first = try JSONDecoder().decode(MBArtistSearchResult.self, from: Data(
            #"{"id":"first","name":"Common Name","disambiguation":"British group"}"#.utf8
        ))
        let second = MBArtistSearchResult(
            id: "second", name: first.name, lifeSpan: nil, disambiguation: "Canadian group"
        )
        service.artistPages[first.name] = [
            0: .results([first] + artistResults(prefix: "other", count: 19)),
            20: .results([first, second])
        ]
        let viewModel = makeViewModel(service: service)
        viewModel.searchQuery = first.name
        viewModel.queryDidChange()
        await eventually { viewModel.artistRows.count == 20 && !viewModel.isSearching }

        viewModel.loadMoreIfNeededForArtist(currentItem: try XCTUnwrap(viewModel.artistRows.last))
        await eventually { service.requestedArtistOffsets.contains(20) && !viewModel.isLoadingMore }

        let homonyms = viewModel.artistRows.filter { $0.name == first.name }
        XCTAssertEqual(homonyms.map(\.id), [first.id, second.id])
        XCTAssertEqual(homonyms.map(\.disambiguation), ["British group", "Canadian group"])
    }

    @MainActor
    func testArtistSearchMergesOnlyVerifiedLibraryCredits() async throws {
        let releaseID = "00000000-0000-0000-0000-000000000001"
        let ownedArtistID = "00000000-0000-0000-0000-000000000002"
        let otherArtistID = "00000000-0000-0000-0000-000000000003"
        let name = "Common Name"
        let provider = TestLibraryProvider(source: .local)
        provider.catalogReleases = [LibraryCatalogRelease(releaseID: releaseID, title: "Album", artistName: name)]
        let service = SearchServiceStub()
        service.artistPages[name] = [0: .results([
            MBArtistSearchResult(id: otherArtistID, name: name, lifeSpan: nil),
            MBArtistSearchResult(id: ownedArtistID, name: name, lifeSpan: nil)
        ])]
        service.behaviors["reid:\(releaseID)"] = .results([
            MBReleaseSearchResult(id: releaseID, title: "Album", artistCredit: [
                MBArtistCredit(name: name, artist: MBArtist(id: ownedArtistID, name: name), joinPhrase: nil)
            ])
        ])
        let manager = LibraryManager(provider: provider, metadataService: service)
        let viewModel = SearchViewModel(service: service, libraryManager: manager, searchDebounceNanoseconds: 0)
        viewModel.searchQuery = name
        viewModel.queryDidChange()
        await eventually { viewModel.artistRows.count == 3 && !viewModel.isLoadingMore }

        let libraryRow = try XCTUnwrap(viewModel.artistRows.first)
        XCTAssertTrue(libraryRow.isLibraryCredit)
        XCTAssertEqual(viewModel.artistRows.dropFirst().map(\.id), [otherArtistID, ownedArtistID])
        XCTAssertTrue(service.requestedQueries.isEmpty, "Typing must not fetch extra release credits")

        let verifiedArtist = await manager.artistForLibraryCredit(libraryRow)
        XCTAssertEqual(verifiedArtist?.id, ownedArtistID)
        XCTAssertTrue(manager.hasCachedArtistCredit(id: ownedArtistID))
        XCTAssertFalse(manager.hasCachedArtistCredit(id: otherArtistID))
        viewModel.retrySearch()
        await eventually { viewModel.artistRows.count == 2 && !viewModel.isLoadingMore }

        XCTAssertEqual(viewModel.artistRows.map(\.id), [ownedArtistID, otherArtistID])

        let otherReleaseID = "00000000-0000-0000-0000-000000000004"
        provider.catalogReleases.append(LibraryCatalogRelease(
            releaseID: otherReleaseID, title: "Other album", artistName: name
        ))
        service.behaviors["reid:\(otherReleaseID)"] = .results([
            MBReleaseSearchResult(id: otherReleaseID, title: "Other album", artistCredit: [
                MBArtistCredit(name: name, artist: MBArtist(id: otherArtistID, name: name), joinPhrase: nil)
            ])
        ])
        let ambiguousArtist = await manager.artistForLibraryCredit(libraryRow)
        XCTAssertNil(ambiguousArtist)
    }

    @MainActor
    func testStaleArtistPageCannotAppendIntoNewerSearch() async {
        let service = SearchServiceStub()
        let gate = TestResponseGate()
        defer { gate.open() }
        service.artistPageGates[20] = gate
        service.artistPages["alpha"] = [
            0: .results(artistResults(prefix: "alpha", count: 20)),
            20: .results(artistResults(prefix: "stale", count: 20))
        ]
        service.artistPages["beta"] = [
            0: .results([MBArtistSearchResult(id: "beta", name: "Beta", lifeSpan: nil)])
        ]
        let viewModel = makeViewModel(service: service)

        viewModel.searchQuery = "alpha"
        viewModel.queryDidChange()
        await eventually { viewModel.artistRows.count == 20 }

        viewModel.loadMoreIfNeededForArtist(
            currentItem: viewModel.artistRows[19]
        )
        let first = viewModel.searchPaginationTask
        await eventually { gate.isWaiting }

        viewModel.searchQuery = "beta"
        viewModel.queryDidChange()
        await eventually { viewModel.artistRows.map(\.id) == ["beta"] }
        gate.open()
        await first?.value

        XCTAssertEqual(viewModel.artistRows.map(\.id), ["beta"])
        XCTAssertFalse(viewModel.isLoadingMore)
    }

    private var nevermindRelease: LibraryCatalogRelease {
        LibraryCatalogRelease(
            releaseID: "189002e7-3285-4e2e-92a3-7f6c30d407a2",
            title: "Nevermind",
            artistName: "Nirvana",
            format: "FLAC",
            trackTitles: ["Smells Like Teen Spirit"]
        )
    }

    @MainActor
    private func makeViewModel(service: SearchServiceStub) -> SearchViewModel {
        SearchViewModel(
            service: service,
            libraryManager: LibraryManager(
                provider: TestLibraryProvider(source: .local)
            ),
            searchDebounceNanoseconds: 0
        )
    }

    private func row(
        id: String,
        title: String,
        artist: String = "Artist",
        metadata: String = ""
    ) -> SearchReleaseRow {
        SearchReleaseRow(
            id: id,
            title: title,
            artistLine: artist,
            metaLine: metadata,
            disambiguation: "",
            hasCoverArt: false
        )
    }

    private func artistResults(
        prefix: String,
        count: Int
    ) -> [MBArtistSearchResult] {
        (0..<count).map {
            MBArtistSearchResult(
                id: "\(prefix)-\($0)",
                name: "\(prefix) \($0)",
                lifeSpan: nil
            )
        }
    }

}

private actor LibraryDiscographyPageProbe {
    private(set) var offsets: [Int] = []

    func load(offset: Int) throws -> (groups: [MBReleaseGroupSummary], hasMore: Bool) {
        offsets.append(offset)
        if offsets == [0, 1] { throw URLError(.timedOut) }
        // A contradictory empty response must still stop pagination.
        guard offset < 4 else { return ([], true) }
        let id = offset == 3 ? "owned-group" : "hidden-\(offset)"
        return ([MBReleaseGroupSummary(
            id: id, title: id, primaryType: "Album", secondaryTypes: [],
            firstReleaseDate: "1994", disambiguation: nil
        )], true)
    }
}

@MainActor
private final class SearchServiceStub: MusicBrainzSearchServing {
    enum Behavior {
        case empty
        case failure
        case results([MBReleaseSearchResult])
        case error(Error)
    }

    enum ArtistBehavior {
        case results([MBArtistSearchResult])
        case error(Error)
    }

    enum ReleaseGroupBehavior {
        case page([MBReleaseSearchResult], hasMore: Bool)
        case error(Error)
    }

    enum RecordingBehavior {
        case results([MBRecordingSearchResult])
        case error(Error)
    }

    var behaviors: [String: Behavior] = [:]
    var releasePages: [String: [Int: [MBReleaseSearchResult]]] = [:]
    var artistPages: [String: [Int: ArtistBehavior]] = [:]
    var releaseGroupPages: [String: [Int: ReleaseGroupBehavior]] = [:]
    var recordingBehavior: RecordingBehavior = .results([])
    var loadedReleases: [String: MBRelease] = [:]
    var releaseGates: [String: TestResponseGate] = [:]
    var groupGates: [String: TestResponseGate] = [:]
    var artistPageGates: [Int: TestResponseGate] = [:]
    var releaseGroupSearchResults: [MBReleaseGroupSummary] = []
    private(set) var requestedQueries: [String] = []
    private(set) var requestedReleaseOffsets: [Int] = []
    private(set) var completedReleaseQueries: [String] = []
    private(set) var requestedArtistQueries: [String] = []
    private(set) var requestedArtistOffsets: [Int] = []
    private(set) var requestedReleaseGroupIDs: [String] = []
    private(set) var requestedRecordingQueries: [String] = []
    private(set) var requestedGroupMetadataIDs: [[String]] = []

    func searchReleaseGroups(ids: [String]) async throws -> [MBReleaseGroupSummary] {
        requestedGroupMetadataIDs.append(ids)
        return releaseGroupSearchResults
    }

    func searchReleases(
        query: String,
        limit: Int,
        offset: Int
    ) async throws -> [MBReleaseSearchResult] {
        requestedQueries.append(query)
        requestedReleaseOffsets.append(offset)
        await releaseGates[query]?.wait()
        if let page = releasePages[query]?[offset] {
            completedReleaseQueries.append(query)
            return page
        }
        let behavior = behaviors[query] ?? .empty
        switch behavior {
        case .empty:
            completedReleaseQueries.append(query)
            return []
        case .failure:
            completedReleaseQueries.append(query)
            throw SearchTestError.failed
        case .results(let results):
            completedReleaseQueries.append(query)
            return results
        case .error(let error):
            completedReleaseQueries.append(query)
            throw error
        }
    }

    func searchArtists(
        query: String,
        limit: Int,
        offset: Int
    ) async throws -> [MBArtistSearchResult] {
        requestedArtistQueries.append(query)
        requestedArtistOffsets.append(offset)
        await artistPageGates[offset]?.wait()
        guard let behavior = artistPages[query]?[offset] else { return [] }
        switch behavior {
        case .results(let results):
            return results
        case .error(let error):
            throw error
        }
    }

    func fetchReleasesForReleaseGroup(
        id: String,
        limit: Int,
        offset: Int
    ) async throws -> (releases: [MBReleaseSearchResult], hasMore: Bool) {
        requestedReleaseGroupIDs.append(id)
        await groupGates[id]?.wait()
        guard let behavior = releaseGroupPages[id]?[offset] else {
            return ([], false)
        }
        switch behavior {
        case .page(let releases, let hasMore):
            return (releases, hasMore)
        case .error(let error):
            throw error
        }
    }

    func searchRecordings(
        trackTitle: String,
        artistName: String?,
        limit: Int,
        offset: Int
    ) async throws -> [MBRecordingSearchResult] {
        requestedRecordingQueries.append("\(artistName ?? "")|\(trackTitle)")
        switch recordingBehavior {
        case .results(let results):
            return results
        case .error(let error):
            throw error
        }
    }

    func loadRelease(id: String) async throws -> MBRelease {
        if let release = loadedReleases[id] {
            return release
        }
        throw SearchTestError.failed
    }
}

private enum SearchTestError: Error {
    case failed
}
