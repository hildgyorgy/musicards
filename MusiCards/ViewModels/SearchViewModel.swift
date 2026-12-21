//
//  SearchViewModel.swift
//  MusiCards
//
//  Created by Hild György on 2026. 04. 07..
//

import Foundation
import SwiftUI
import Combine

@MainActor
final class SearchViewModel: ObservableObject {

    private enum SearchRequest {
        case typed
        case barcode(String)
        case recognizedTrack(artist: String, title: String)
        case releaseGroup
    }

    // MARK: - Single search field (search mode)
    @Published var searchQuery: String = ""

    // MARK: - Display-only labels (release-group mode, never trigger search)
    @Published var displayTitle: String = ""
    @Published var displayArtist: String = ""

    // MARK: - Results
    @Published var releaseResults: [SearchReleaseRow] = []
    @Published var artistRows: [SearchArtistRow] = []

    // MARK: - Search mode pagination
    @Published var isLoadingMore = false
    @Published var hasMoreResults = true

    // MARK: - Release group mode pagination (separate — never collides with search)
    @Published var isLoadingMoreVersions = false
    @Published var hasMoreVersions = false

    // MARK: - Shared state
    @Published var mode: SearchMode = .search
    @Published var searchScope: SearchScope = .libraryAndMusicBrainz

    var showsSearchScopeControl: Bool { searchBehavior == .scoped }
    @Published var searchError: Error?
    @Published var isSearching = false

    private var searchTask: Task<Void, Never>?
    private var searchPaginationTask: Task<Void, Never>?
    private var releaseVersionPaginationTask: Task<Void, Never>?
    private var libraryAvailabilityObservation: AnyCancellable?
    private let musicBrainzService: any MusicBrainzSearchServing
    private let libraryManager: LibraryManager
    private let searchDebounceNanoseconds: UInt64
    private let searchBehavior: SearchBehavior
    private let coverArtLoader: @Sendable (String, CoverArtSize) async -> PlatformImage?
    private var searchGeneration: UInt64 = 0
    private var activeSearchRequest: SearchRequest?
    private var lastScheduledNormalizedQuery: String?
    private var activeReleaseSearchQuery: String?
    private var libraryReleaseRows: [SearchReleaseRow] = []
    private var musicBrainzReleaseRows: [SearchReleaseRow] = []
    private var libraryArtistRows: [SearchArtistRow] = []
    private var libraryReleaseIDsByArtistCredit: [String: [String]] = [:]
    private var musicBrainzArtistRows: [SearchArtistRow] = []
    private var promotedReleaseIDs: Set<String> = []
    private var visibleReleaseLimit = 20
    private var hasMoreMusicBrainzReleaseResults = true
    private var hasMoreMusicBrainzArtistResults = true

    init(
        service: any MusicBrainzSearchServing,
        libraryManager: LibraryManager,
        searchDebounceNanoseconds: UInt64 = 350_000_000,
        searchBehavior: SearchBehavior = .scoped,
        coverArtLoader: @escaping @Sendable (String, CoverArtSize) async -> PlatformImage? = {
            await CoverArtCache.shared.image(for: $0, size: $1)
        }
    ) {
        self.musicBrainzService = service
        self.libraryManager = libraryManager
        self.searchDebounceNanoseconds = searchDebounceNanoseconds
        self.searchBehavior = searchBehavior
        self.coverArtLoader = coverArtLoader
        libraryAvailabilityObservation = libraryManager.objectWillChange.sink {
            @MainActor [weak self] in
            // ObservableObject publishes immediately before its state changes.
            // Re-rank on the next main-actor turn so source switches and a
            // newly ready Navidrome catalog are already visible to queries.
            Task { @MainActor [weak self] in
                await Task.yield()
                self?.activeLibraryDidChange()
            }
        }
    }

    // Search mode pagination
    private var currentOffset = 0
    private let pageSize = 20
    private let librarySearchLimit = 50

    // Release group mode pagination
    private var versionsOffset = 0
    private let versionsPageSize = 25
    private var currentReleaseGroupID: String?

    // MARK: - Derived state

    var contentState: SearchContentState {
        guard case .search = mode else { return .releaseResults }

        if !releaseResults.isEmpty {
            return .releaseResults
        }

        if !artistRows.isEmpty {
            return .artistResults
        }

        let q = normalizedSearchQuery

        if q.isEmpty { return .idle }

        if q.contains(",") || MBIdentifiers.isBareBarcode(q) || MBIdentifiers.isMBID(q) {
            return .releaseResults
        } else {
            return .artistResults
        }
    }

    // MARK: - Search entry point

    func queryDidChange() {
        let q = normalizedSearchQuery

        guard q != lastScheduledNormalizedQuery else { return }
        lastScheduledNormalizedQuery = q
        
        let generation = beginNewSearchGeneration()
        currentOffset = 0
        hasMoreResults = true
        isLoadingMore = false
        searchError = nil
        isSearching = false
        resetReleaseSearchMergeState()
        resetArtistSearchMergeState()
        promotedReleaseIDs = []
        activeSearchRequest = q.count >= 3 ? .typed : nil

        guard q.count >= 3 else {
            releaseResults = []
            artistRows = []
            return
        }

        isSearching = true

        searchTask = Task {
            try? await Task.sleep(nanoseconds: searchDebounceNanoseconds)
            guard !Task.isCancelled, generation == searchGeneration else {
                return
            }
            await performSearch(generation: generation)
        }
    }

    func searchScopeDidChange() {
        guard searchBehavior == .scoped else { return }
        lastScheduledNormalizedQuery = nil
        queryDidChange()
    }

    func switchToSearch() {
        beginNewSearchGeneration()
        lastScheduledNormalizedQuery = ""
        mode = .search
        searchQuery = ""
        clearSearchResultState()
        searchError = nil
        isSearching = false
        isLoadingMore = false
        // Reset version pagination
        resetReleaseGroupPagination()
        currentReleaseGroupID = nil
        activeSearchRequest = nil
    }

    func searchByBarcode(_ barcode: String) {
        let normalized = barcode.filter(\.isNumber)

        let generation = beginNewSearchGeneration()
        currentOffset = 0
        hasMoreResults = false
        isLoadingMore = false
        searchError = nil
        isSearching = true
        mode = .search
        lastScheduledNormalizedQuery = ""
        searchQuery = ""
        clearSearchResultState()
        activeSearchRequest = .barcode(normalized)

        searchTask = Task {
            defer {
                if generation == searchGeneration { isSearching = false }
            }
            do {
                let results = try await musicBrainzService.searchReleases(
                    query: "barcode:\(normalized)",
                    limit: pageSize,
                    offset: 0
                )

                guard generation == searchGeneration else { return }
                releaseResults = []
                artistRows = []
                currentOffset = results.count
                hasMoreResults = false
                searchError = nil

                await prepareReleaseRowsSequentially(
                    from: playableReleasesFirst(results),
                    append: false,
                    generation: generation
                )

            } catch is CancellationError {
                return
            } catch {
                if Self.isCancellation(error) { return }
                guard generation == searchGeneration else { return }
                releaseResults = []
                artistRows = []
                hasMoreResults = false
                searchError = error
            }
        }
    }
#if os(iOS)
    func searchByRecognizedTrack(_ match: ShazamMatch) {
        searchByRecognizedTrack(
            artist: match.artist,
            title: match.title
        )
    }
#endif

    func searchByRecognizedTrack(artist rawArtist: String, title rawTitle: String) {
        let generation = beginNewSearchGeneration()

        currentOffset = 0
        hasMoreResults = false
        isLoadingMore = false
        searchError = nil
        isSearching = true

        mode = .search
        clearSearchResultState()

        let artist = rawArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !artist.isEmpty, !title.isEmpty else {
            activeSearchRequest = nil
            isSearching = false
            return
        }

        activeSearchRequest = .recognizedTrack(artist: artist, title: title)

        let recognizedQuery = "\(artist), \(title)"
        lastScheduledNormalizedQuery = recognizedQuery
        searchQuery = recognizedQuery

        searchTask = Task {
            defer {
                if generation == searchGeneration { isSearching = false }
            }

            do {
                let recordings = try await musicBrainzService.searchRecordings(
                    trackTitle: title,
                    artistName: artist,
                    limit: 20,
                    offset: 0
                )
                guard generation == searchGeneration else { return }

                let trackReleases = flattenRecordingResults(recordings)

                for candidate in trackReleases.prefix(20) {
                    guard artistMatchRank(
                        candidate.artistCredit,
                        artistQuery: artist
                    ) <= 1 else {
                        continue
                    }

                    guard let detailedRelease = try? await musicBrainzService.loadRelease(
                        id: candidate.id
                    ) else {
                        continue
                    }
                    guard generation == searchGeneration else { return }

                    guard releaseContainsTrackTitle(
                        detailedRelease,
                        trackTitle: title
                    ) else {
                        continue
                    }

                    if let releaseGroupID = detailedRelease.releaseGroup?.id {
                        loadReleaseGroupResults(
                            releaseGroupID: releaseGroupID,
                            releaseTitle: detailedRelease.releaseGroup?.title
                                ?? candidate.title,
                            artistName: artist,
                            preserveActiveRequest: true
                        )
                        return
                    }

                    releaseResults = []
                    artistRows = []
                    currentOffset = 1
                    hasMoreResults = false

                    await prepareReleaseRowsSequentially(
                        from: [candidate],
                        append: false,
                        generation: generation
                    )
                    return
                }

                releaseResults = []
                artistRows = []
                hasMoreResults = false
                searchError = nil

            } catch is CancellationError {
                return
            } catch {
                if Self.isCancellation(error) { return }
                guard generation == searchGeneration else { return }
                releaseResults = []
                artistRows = []
                hasMoreResults = false
                searchError = error
            }
        }
    }

    func retrySearch() {
        switch activeSearchRequest {
        case .barcode(let barcode):
            searchByBarcode(barcode)
            return
        case .recognizedTrack(let artist, let title):
            searchByRecognizedTrack(artist: artist, title: title)
            return
        case .typed, .releaseGroup, .none:
            break
        }

        let generation = beginNewSearchGeneration()
        searchError = nil
        isLoadingMore = false
        hasMoreResults = true

        switch mode {
        case .search:
            currentOffset = 0
            clearSearchResultState()

            let q = normalizedSearchQuery
            guard q.count >= 3 else { return }

            isSearching = true
            searchTask = Task {
                await performSearch(generation: generation)
            }

        case .releaseGroupResults(let releaseGroupID):
            releaseResults = []
            artistRows = []
            promotedReleaseIDs = []
            resetReleaseGroupPagination()
            isSearching = true

            searchTask = Task {
                await fetchReleaseGroupResults(
                    releaseGroupID: releaseGroupID,
                    generation: generation
                )
            }
        }
    }

    // MARK: - Private search

    private var normalizedSearchQuery: String {
        Self.normalizeSearchQuery(searchQuery)
    }

    nonisolated static func normalizeSearchQuery(_ rawValue: String) -> String {
        rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        return (error as? URLError)?.code == .cancelled
    }

    private func yearRangeText(from lifeSpan: MBLifeSpan?) -> String {
        MBTextFormatter.lifeSpanTextOrEmpty(from: lifeSpan)
    }

    private func performSearch(generation: UInt64) async {
        let q = normalizedSearchQuery

        guard q.count >= 3, generation == searchGeneration else {
            isSearching = false
            return
        }

        searchError = nil

        do {
            if q.contains(",") || MBIdentifiers.isBareBarcode(q) || MBIdentifiers.isMBID(q) {
                activeReleaseSearchQuery = q
                musicBrainzReleaseRows = []
                updateLibraryReleaseResults(query: q)
                artistRows = []
                if searchBehavior == .scoped,
                   searchScope == .libraryOnly {
                    isSearching = false
                    hasMoreResults = false
                    return
                }
                if !libraryReleaseRows.isEmpty {
                    // The owned results are useful immediately; the global
                    // MusicBrainz request continues without hiding them.
                    isSearching = false
                    isLoadingMore = true
                }

                let results = try await musicBrainzService.searchReleases(
                    query: q,
                    limit: pageSize,
                    offset: currentOffset
                )
                try Task.checkCancellation()
                guard generation == searchGeneration,
                      q == activeReleaseSearchQuery else {
                    return
                }
                let sorted = sortRawReleases(results, query: q)
                currentOffset = results.count
                hasMoreMusicBrainzReleaseResults = results.count == pageSize
                let rows = makeReleaseRows(from: sorted)
                guard generation == searchGeneration,
                      q == activeReleaseSearchQuery else {
                    return
                }
                musicBrainzReleaseRows = rows
                publishMergedReleaseResults()
                isSearching = false
                isLoadingMore = false

            } else {
                resetReleaseSearchMergeState()
                updateLibraryArtistResults(query: q)
                if searchBehavior == .scoped,
                   searchScope == .libraryOnly {
                    artistRows = libraryArtistRows
                    releaseResults = []
                    currentOffset = 0
                    hasMoreResults = false
                    isSearching = false
                    return
                }
                if searchBehavior == .scoped, !libraryArtistRows.isEmpty {
                    artistRows = libraryArtistRows
                    isSearching = false
                    isLoadingMore = true
                }
                let results = try await musicBrainzService.searchArtists(
                    query: q,
                    limit: pageSize,
                    offset: currentOffset
                )
                try Task.checkCancellation()
                guard generation == searchGeneration else { return }

                let rows = results.map {
                    SearchArtistRow(
                        id: $0.id,
                        name: $0.name,
                        lifeSpan: yearRangeText(from: $0.lifeSpan),
                        disambiguation: $0.disambiguation
                    )
                }

                musicBrainzArtistRows = rows
                hasMoreMusicBrainzArtistResults = results.count == pageSize
                publishMergedArtistResults()
                releaseResults = []
                currentOffset = rows.count
                hasMoreResults = rows.count == pageSize
                isSearching = false
                isLoadingMore = false
            }

            searchError = nil

        } catch is CancellationError {
            if generation == searchGeneration {
                isSearching = false
                isLoadingMore = false
            }
            return
        } catch {
            if Self.isCancellation(error) {
                if generation == searchGeneration {
                    isSearching = false
                    isLoadingMore = false
                }
                return
            }
            guard generation == searchGeneration else { return }
            isSearching = false
            isLoadingMore = false
            if libraryReleaseRows.isEmpty && libraryArtistRows.isEmpty {
                releaseResults = []
                artistRows = []
                searchError = error
            } else {
                // Match the web behavior: an online failure must not discard
                // already available active-library results.
                searchError = nil
            }
            hasMoreMusicBrainzReleaseResults = false
            if activeReleaseSearchQuery != nil {
                publishMergedReleaseResults()
            } else if !libraryArtistRows.isEmpty {
                publishMergedArtistResults()
            } else {
                hasMoreResults = false
            }
        }
    }

    // MARK: - Release group mode

    func loadReleaseGroupResults(
        releaseGroupID: String,
        releaseTitle: String,
        artistName: String,
        preserveActiveRequest: Bool = false
    ) {
        let generation = beginNewSearchGeneration()

        displayTitle = releaseTitle
        displayArtist = artistName
        mode = .releaseGroupResults(releaseGroupID: releaseGroupID)
        if !preserveActiveRequest {
            activeSearchRequest = .releaseGroup
        }

        // Reset version pagination
        resetReleaseGroupPagination()
        currentReleaseGroupID = releaseGroupID

        clearSearchResultState()
        searchError = nil
        isSearching = true
        isLoadingMore = false

        searchTask = Task {
            await fetchReleaseGroupResults(
                releaseGroupID: releaseGroupID,
                generation: generation
            )
        }
    }

    private func fetchReleaseGroupResults(
        releaseGroupID: String,
        generation: UInt64
    ) async {
        defer {
            if generation == searchGeneration { isSearching = false }
        }

        // Discover owned candidates locally first, then prove their exact
        // Release Group membership through MusicBrainz identifiers.
        let promotedRows = await validatedLibraryReleaseRows(
            releaseGroupID: releaseGroupID,
            releaseTitle: displayTitle,
            artistName: displayArtist
        ).filter { libraryManager.containsRelease($0.id) }
        guard !Task.isCancelled,
              generation == searchGeneration,
              mode == .releaseGroupResults(releaseGroupID: releaseGroupID)
        else { return }
        if !promotedRows.isEmpty {
            promotedReleaseIDs = Set(promotedRows.map(\.id))
            publishPromotedLibraryRows(promotedRows)
            // Let the promoted rows become visible while the bounded MB page
            // request is still in flight.
            isSearching = false
        }

        do {
            let (results, hasMore) = try await musicBrainzService.fetchReleasesForReleaseGroup(
                id: releaseGroupID,
                limit: versionsPageSize,
                offset: 0
            )
            guard generation == searchGeneration,
                  mode == .releaseGroupResults(releaseGroupID: releaseGroupID)
            else { return }

            let sorted = playableReleasesFirst(sortedVersions(results))
            libraryManager.rememberReleaseGroup(
                id: releaseGroupID, releaseIDs: results.map(\.id)
            )

            if promotedRows.isEmpty {
                releaseResults = []
            }
            artistRows = []
            searchError = nil
            versionsOffset = results.count
            hasMoreVersions = hasMore

            await prepareReleaseRowsSequentially(
                from: sorted,
                append: !promotedRows.isEmpty,
                generation: generation
            )

        } catch is CancellationError {
            return
        } catch {
            if Self.isCancellation(error) { return }
            guard generation == searchGeneration,
                  mode == .releaseGroupResults(releaseGroupID: releaseGroupID)
            else { return }
            if promotedRows.isEmpty {
                releaseResults = []
                artistRows = []
                searchError = error
            }
        }
    }

    // MARK: - Release group version pagination

    func loadMoreIfNeededForReleaseVersion(currentItem: SearchReleaseRow) {
        guard case .releaseGroupResults(let groupID) = mode else { return }
        guard !isLoadingMoreVersions, hasMoreVersions else { return }

        let threshold = max(releaseResults.count - 5, 0)
        guard let index = releaseResults.firstIndex(where: { $0.id == currentItem.id }),
              index >= threshold else { return }

        isLoadingMoreVersions = true
        let generation = searchGeneration

        releaseVersionPaginationTask = Task {
            await loadMoreVersions(groupID: groupID, generation: generation)
        }
    }

    private func loadMoreVersions(groupID: String, generation: UInt64) async {
        guard generation == searchGeneration,
              currentReleaseGroupID == groupID,
              mode == .releaseGroupResults(releaseGroupID: groupID)
        else { return }

        do {
            let (results, hasMore) = try await musicBrainzService.fetchReleasesForReleaseGroup(
                id: groupID,
                limit: versionsPageSize,
                offset: versionsOffset
            )
            try Task.checkCancellation()
            guard generation == searchGeneration,
                  currentReleaseGroupID == groupID,
                  mode == .releaseGroupResults(releaseGroupID: groupID)
            else { return }

            let sorted = playableReleasesFirst(sortedVersions(results))
            libraryManager.rememberReleaseGroup(
                id: groupID, releaseIDs: results.map(\.id)
            )
            versionsOffset += results.count
            hasMoreVersions = hasMore

            await prepareReleaseRowsSequentially(
                from: sorted,
                append: true,
                generation: generation
            )

        } catch is CancellationError {
            // ignore
        } catch {
            // silently fail — user can scroll again
        }

        if generation == searchGeneration,
           currentReleaseGroupID == groupID {
            isLoadingMoreVersions = false
        }
    }

    private func validatedLibraryReleaseRows(
        releaseGroupID: String,
        releaseTitle: String,
        artistName: String
    ) async -> [SearchReleaseRow] {
        let knownReleases = libraryManager.ownedReleases(inReleaseGroup: releaseGroupID)
        let knownIDs = Set(knownReleases.map { $0.releaseID.lowercased() })
        let knownRows = knownReleases.map(makeLibraryReleaseRow)
        let candidates = libraryManager.searchCatalog(
            query: .releases(
                artist: artistName,
                text: releaseTitle
            ),
            limit: librarySearchLimit
        ).filter { !knownIDs.contains($0.releaseID.lowercased()) }
        guard !candidates.isEmpty else { return knownRows }

        let candidateIDs = candidates.map(\.releaseID)
        let exactQuery = "rgid:\(releaseGroupID) AND ("
            + candidateIDs.map { "reid:\($0)" }.joined(separator: " OR ")
            + ")"

        do {
            let matches = try await musicBrainzService.searchReleases(
                query: exactQuery,
                limit: candidateIDs.count,
                offset: 0
            )
            let validatedIDs = Set(
                matches
                    .map(\.id)
                    .filter { candidateIDs.contains($0) }
            )
            guard !Task.isCancelled else { return [] }
            libraryManager.rememberReleaseGroup(
                id: releaseGroupID, releaseIDs: Array(validatedIDs)
            )
            return knownRows + candidates
                .filter { validatedIDs.contains($0.releaseID) }
                .map(makeLibraryReleaseRow)
        } catch is CancellationError {
            return []
        } catch {
            return knownRows
        }
    }

    private func publishPromotedLibraryRows(_ rows: [SearchReleaseRow]) {
        for row in rows {
            appendUniqueReleaseRow(row)
        }
    }

    // Sort versions by year then format priority (vinyl → cd → digital → other)
    private func sortedVersions(_ releases: [MBReleaseSearchResult]) -> [MBReleaseSearchResult] {
        releases.sorted { a, b in
            let yearA = year(from: a.date)
            let yearB = year(from: b.date)

            if yearA != yearB {
                return yearA < yearB
            }

            return mediaPriority(a.media) < mediaPriority(b.media)
        }
    }

    // MARK: - Search pagination

    func loadMoreIfNeededForRelease(currentItem: SearchReleaseRow) {
        guard mode == .search else { return }
        guard !isLoadingMore, hasMoreResults else { return }
        guard releaseResults.last?.id == currentItem.id else { return }

        isLoadingMore = true
        let generation = searchGeneration
        let query = normalizedSearchQuery

        searchPaginationTask = Task {
            await loadMoreReleases(query: query, generation: generation)
            if generation == searchGeneration { isLoadingMore = false }
        }
    }

    func loadMoreIfNeededForArtist(currentItem: SearchArtistRow) {
        guard mode == .search else { return }
        guard !isLoadingMore, hasMoreResults else { return }

        let threshold = max(artistRows.count - 5, 0)
        guard let index = artistRows.firstIndex(where: { $0.id == currentItem.id }),
              index >= threshold else { return }

        isLoadingMore = true
        let generation = searchGeneration
        let query = normalizedSearchQuery

        searchPaginationTask = Task {
            await loadMoreArtists(query: query, generation: generation)
            if generation == searchGeneration { isLoadingMore = false }
        }
    }

    private func loadMoreReleases(
        query: String,
        generation: UInt64
    ) async {
        guard generation == searchGeneration,
              !query.isEmpty,
              query == activeReleaseSearchQuery else { return }

        let nextVisibleLimit = visibleReleaseLimit + pageSize
        guard hasMoreMusicBrainzReleaseResults else {
            visibleReleaseLimit = nextVisibleLimit
            publishMergedReleaseResults()
            return
        }

        do {
            let results = try await musicBrainzService.searchReleases(
                query: query,
                limit: pageSize,
                offset: currentOffset
            )
            try Task.checkCancellation()
            guard generation == searchGeneration,
                  query == activeReleaseSearchQuery else {
                return
            }
            let sorted = sortRawReleases(results, query: query)
            currentOffset += results.count
            hasMoreMusicBrainzReleaseResults = results.count == pageSize
            let rows = makeReleaseRows(from: sorted)
            guard generation == searchGeneration,
                  query == activeReleaseSearchQuery else {
                return
            }
            visibleReleaseLimit = nextVisibleLimit
            appendUniqueMusicBrainzReleaseRows(rows)
            publishMergedReleaseResults()
        } catch is CancellationError {
            return
        } catch {
            guard generation == searchGeneration,
                  query == activeReleaseSearchQuery else { return }
            hasMoreMusicBrainzReleaseResults = false
            hasMoreResults = false
        }
    }

    private func loadMoreArtists(
        query: String,
        generation: UInt64
    ) async {
        guard generation == searchGeneration,
              !query.isEmpty,
              query == normalizedSearchQuery else { return }
        guard searchBehavior == .legacy
            || searchScope == .libraryAndMusicBrainz else {
            return
        }

        do {
            let results = try await musicBrainzService.searchArtists(
                query: query,
                limit: pageSize,
                offset: currentOffset
            )
            try Task.checkCancellation()
            guard generation == searchGeneration,
                  query == normalizedSearchQuery else { return }

            let rows = results.map {
                SearchArtistRow(
                    id: $0.id,
                    name: $0.name,
                    lifeSpan: yearRangeText(from: $0.lifeSpan),
                    disambiguation: $0.disambiguation
                )
            }

            hasMoreMusicBrainzArtistResults = results.count == pageSize
            musicBrainzArtistRows.append(contentsOf: rows)
            publishMergedArtistResults()
            currentOffset += results.count
            hasMoreResults = results.count == pageSize

        } catch is CancellationError {
            return
        } catch {
            guard generation == searchGeneration,
                  query == normalizedSearchQuery else { return }
            hasMoreResults = false
        }
    }

    @discardableResult
    private func beginNewSearchGeneration() -> UInt64 {
        searchTask?.cancel()
        cancelPaginationTasks()
        searchGeneration &+= 1
        return searchGeneration
    }

    private func clearSearchResultState() {
        releaseResults = []
        artistRows = []
        resetReleaseSearchMergeState()
        resetArtistSearchMergeState()
        promotedReleaseIDs = []
    }

    private func resetReleaseGroupPagination() {
        versionsOffset = 0
        hasMoreVersions = false
        isLoadingMoreVersions = false
    }

    private func cancelPaginationTasks() {
        searchPaginationTask?.cancel()
        releaseVersionPaginationTask?.cancel()
    }

    // MARK: - Row builders

    private func appendUniqueReleaseRow(_ row: SearchReleaseRow) {
        guard !releaseResults.contains(where: { $0.id == row.id }) else { return }
        releaseResults.append(row)
        releaseResults = stablePlayableFirst(
            releaseResults,
            isPlayable: { libraryManager.containsRelease($0.id) }
        )
    }

    private func activeLibraryDidChange() {
        if mode == .search,
           let query = activeReleaseSearchQuery,
           query == normalizedSearchQuery {
            updateLibraryReleaseResults(query: query)
            return
        }
        if mode == .search, case .typed = activeSearchRequest, contentState == .artistResults {
            updateLibraryArtistResults(query: normalizedSearchQuery)
            return
        }

        let reordered = stablePlayableFirst(
            releaseResults,
            isPlayable: { libraryManager.containsRelease($0.id) }
        )
        guard reordered.map(\.id) != releaseResults.map(\.id) else { return }
        releaseResults = reordered
    }

    private func updateLibraryReleaseResults(query: String) {
        libraryReleaseRows = libraryManager.searchCatalog(
            query: Self.libraryCatalogQuery(from: query),
            limit: librarySearchLimit
        ).map(makeLibraryReleaseRow)
        publishMergedReleaseResults()
    }

    private func updateLibraryArtistResults(query: String) {
        let releases = libraryManager.searchCatalog(query: .artists(matching: query), limit: .max)
        libraryReleaseIDsByArtistCredit = Dictionary(grouping: releases) {
            LibraryCatalogSearch.normalizedText($0.artistName)
        }.mapValues { $0.map { $0.releaseID.lowercased() } }
        var seen = Set<String>()
        libraryArtistRows = releases.prefix(librarySearchLimit).compactMap { release in
            let name = release.artistName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            let key = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            guard seen.insert(key).inserted else { return nil }
            return SearchArtistRow(
                id: "library-artist-\(key)", name: name, lifeSpan: "",
                librarySearchTerm: query
            )
        }
        if searchBehavior == .scoped {
            publishMergedArtistResults()
        }
    }

    nonisolated static func libraryCatalogQuery(
        from rawQuery: String
    ) -> LibraryCatalogQuery {
        .fromUserInput(rawQuery)
    }

    private func publishMergedArtistResults() {
        let onlineByID = Dictionary(
            musicBrainzArtistRows.map { ($0.id.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var seenMBIDs = Set<String>()
        let libraryFirst = libraryArtistRows.compactMap { row -> SearchArtistRow? in
            let credit = LibraryCatalogSearch.normalizedText(row.name)
            guard let releaseIDs = libraryReleaseIDsByArtistCredit[credit],
                  let id = libraryManager.cachedArtistForLibraryCredit(row, releaseIDs: releaseIDs)?.id.lowercased(),
                  let online = onlineByID[id] else { return row }
            return seenMBIDs.insert(id).inserted ? online : nil
        }
        artistRows = libraryFirst + musicBrainzArtistRows.filter {
            seenMBIDs.insert($0.id.lowercased()).inserted
        }
        hasMoreResults = (searchBehavior == .legacy || searchScope == .libraryAndMusicBrainz)
            && hasMoreMusicBrainzArtistResults
    }

    private func resetArtistSearchMergeState() {
        libraryArtistRows = []
        libraryReleaseIDsByArtistCredit = [:]
        musicBrainzArtistRows = []
        hasMoreMusicBrainzArtistResults = true
    }

    private func makeLibraryReleaseRow(
        _ release: LibraryCatalogRelease
    ) -> SearchReleaseRow {
        SearchReleaseRow(
            id: release.releaseID,
            title: release.title,
            artistLine: release.artistName,
            metaLine: MBTextFormatter.releaseMetaLine(
                year: MBTextFormatter.year(from: release.date),
                country: release.country,
                label: release.label,
                // A library's codec or filename suffix is playback metadata,
                // not a MusicBrainz release medium such as CD or Digital Media.
                format: nil
            ),
            disambiguation: "",
            // The exact library Release MBID is a playable result. Let the
            // row request the same full artwork cache entry as the Release
            // card, even before MusicBrainz enriches the row metadata.
            hasCoverArt: true
        )
    }

    private func publishMergedReleaseResults() {
        let merged = Self.mergeLibraryFirst(
            libraryRows: libraryReleaseRows,
            musicBrainzRows: musicBrainzReleaseRows
        )
        releaseResults = Array(merged.prefix(visibleReleaseLimit))
        hasMoreResults = hasMoreMusicBrainzReleaseResults
            || merged.count > visibleReleaseLimit
    }

    private func appendUniqueMusicBrainzReleaseRows(
        _ rows: [SearchReleaseRow]
    ) {
        var seen = Set(
            musicBrainzReleaseRows.map { Self.canonicalReleaseID($0.id) }
        )
        for row in rows {
            if seen.insert(Self.canonicalReleaseID(row.id)).inserted {
                musicBrainzReleaseRows.append(row)
            }
        }
    }

    private func resetReleaseSearchMergeState() {
        activeReleaseSearchQuery = nil
        libraryReleaseRows = []
        musicBrainzReleaseRows = []
        visibleReleaseLimit = pageSize
        hasMoreMusicBrainzReleaseResults = true
    }

    nonisolated static func mergeLibraryFirst(
        libraryRows: [SearchReleaseRow],
        musicBrainzRows: [SearchReleaseRow]
    ) -> [SearchReleaseRow] {
        var remoteByID = [String: SearchReleaseRow]()
        for row in musicBrainzRows {
            let key = canonicalReleaseID(row.id)
            if remoteByID[key] == nil { remoteByID[key] = row }
        }

        var seen = Set<String>()
        var merged: [SearchReleaseRow] = []
        for libraryRow in libraryRows {
            let key = canonicalReleaseID(libraryRow.id)
            guard seen.insert(key).inserted else { continue }
            if let enriched = remoteByID[key] {
                merged.append(
                    SearchReleaseRow(
                        id: libraryRow.id,
                        title: enriched.title,
                        artistLine: enriched.artistLine,
                        metaLine: enriched.metaLine,
                        disambiguation: enriched.disambiguation,
                        hasCoverArt: enriched.hasCoverArt
                    )
                )
            } else {
                merged.append(libraryRow)
            }
        }

        for row in musicBrainzRows {
            let key = canonicalReleaseID(row.id)
            if seen.insert(key).inserted { merged.append(row) }
        }
        return merged
    }

    nonisolated private static func canonicalReleaseID(
        _ value: String
    ) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func playableReleasesFirst(
        _ releases: [MBReleaseSearchResult]
    ) -> [MBReleaseSearchResult] {
        stablePlayableFirst(
            releases,
            isPlayable: { libraryManager.containsRelease($0.id) }
        )
    }

    private func stablePlayableFirst<Element>(
        _ elements: [Element],
        isPlayable: (Element) -> Bool
    ) -> [Element] {
        let grouped = Dictionary(grouping: elements, by: isPlayable)
        return (grouped[true] ?? []) + (grouped[false] ?? [])
    }

    private nonisolated func makeReleaseRow(
        id: String, title: String,
        artistCredit: [MBArtistCredit]?,
        date: String?, country: String?,
        labelInfo: [MBLabelInfo]?, media: [MBMedium]?,
        disambiguation: String?, hasCoverArt: Bool
    ) -> SearchReleaseRow {
        SearchReleaseRow(
            id: id, title: title,
            artistLine: MBTextFormatter.artistLine(from: artistCredit),
            metaLine: MBTextFormatter.releaseMetaLine(
                year: MBTextFormatter.year(from: date),
                country: country,
                label: labelInfo?.compactMap { $0.label?.name }.first,
                format: media?.compactMap { $0.format }.first
            ),
            disambiguation: disambiguation ?? "",
            hasCoverArt: hasCoverArt
        )
    }

    private nonisolated func sortRawReleases(
        _ releases: [MBReleaseSearchResult], query: String
    ) -> [MBReleaseSearchResult] {
        let raw = query.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)

        let titleQuery: String = {
            if let commaIndex = raw.firstIndex(of: ",") {
                let afterComma = raw[raw.index(after: commaIndex)...]
                return afterComma.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                return raw
            }
        }()

        guard !titleQuery.isEmpty else { return releases }

        return releases.sorted { a, b in
            let aT = a.title.lowercased()
            let bT = b.title.lowercased()
            let aExact = aT == titleQuery
            let bExact = bT == titleQuery

            if aExact != bExact { return aExact }

            let aPrefix = aT.hasPrefix(titleQuery)
            let bPrefix = bT.hasPrefix(titleQuery)

            if aPrefix != bPrefix { return aPrefix }

            return false
        }
    }

    private nonisolated func makeReleaseRows(
        from releases: [MBReleaseSearchResult]
    ) -> [SearchReleaseRow] {
        releases.map { release in
            makeReleaseRow(
                id: release.id,
                title: release.title,
                artistCredit: release.artistCredit,
                date: release.date,
                country: release.country,
                labelInfo: release.labelInfo,
                media: release.media,
                disambiguation: release.disambiguation,
                // Search rows must never wait for Cover Art Archive. The
                // thumbnail view resolves the image lazily and keeps its
                // placeholder when the release has no cover.
                hasCoverArt: true
            )
        }
    }

    private func prepareReleaseRowsSequentially(
        from releases: [MBReleaseSearchResult],
        append: Bool,
        generation: UInt64
    ) async {
        guard generation == searchGeneration else { return }
        if !append { releaseResults = [] }

        let maxConcurrent = 6
        var nextIndex = 0
        var prepared: [Int: SearchReleaseRow] = [:]
        var iterator = releases.enumerated().makeIterator()
        let promotedIDs = promotedReleaseIDs
        let coverArtLoader = self.coverArtLoader

        await withTaskGroup(of: (Int, SearchReleaseRow).self) { group in
            for _ in 0..<min(maxConcurrent, releases.count) {
                guard let (i, r) = iterator.next() else { break }
                group.addTask {
                    let artworkSize: CoverArtSize = promotedIDs.contains(r.id)
                        ? .full
                        : .thumbnail
                    let img = await coverArtLoader(r.id, artworkSize)
                    let row = self.makeReleaseRow(
                        id: r.id,
                        title: r.title,
                        artistCredit: r.artistCredit,
                        date: r.date,
                        country: r.country,
                        labelInfo: r.labelInfo,
                        media: r.media,
                        disambiguation: r.disambiguation,
                        hasCoverArt: img != nil
                    )
                    return (i, row)
                }
            }

            while let (finishedIndex, row) = await group.next() {
                guard generation == searchGeneration else {
                    group.cancelAll()
                    return
                }
                prepared[finishedIndex] = row

                while let readyRow = prepared[nextIndex] {
                    withAnimation(.easeOut(duration: 0.18)) {
                        self.appendUniqueReleaseRow(readyRow)
                    }
                    prepared.removeValue(forKey: nextIndex)
                    nextIndex += 1
                }

                if let (nextI, nextR) = iterator.next() {
                    group.addTask {
                        let artworkSize: CoverArtSize = promotedIDs.contains(nextR.id)
                            ? .full
                            : .thumbnail
                        let img = await coverArtLoader(nextR.id, artworkSize)
                        let row = self.makeReleaseRow(
                            id: nextR.id,
                            title: nextR.title,
                            artistCredit: nextR.artistCredit,
                            date: nextR.date,
                            country: nextR.country,
                            labelInfo: nextR.labelInfo,
                            media: nextR.media,
                            disambiguation: nextR.disambiguation,
                            hasCoverArt: img != nil
                        )
                        return (nextI, row)
                    }
                }
            }
        }
    }

    // MARK: - Shazam recording resolution helpers

    /// Flatten recording search results into a deduplicated list of releases.
    /// Preserves score-order by keeping the first occurrence of each release ID.
    private nonisolated func flattenRecordingResults(
        _ recordings: [MBRecordingSearchResult]
    ) -> [MBReleaseSearchResult] {
        var seen = Set<String>()
        var out:  [MBReleaseSearchResult] = []

        for recording in recordings {
            for release in recording.releases ?? [] {
                guard !seen.contains(release.id) else { continue }
                seen.insert(release.id)
                // Build a result that carries artist credit from the recording
                // (releases returned inside a recording response often lack artist-credit)
                let enriched = MBReleaseSearchResult(
                    id: release.id,
                    title: release.title,
                    date: release.date,
                    country: release.country,
                    disambiguation: release.disambiguation,
                    score: release.score,
                    artistCredit: release.artistCredit ?? recording.artistCredit,
                    labelInfo: release.labelInfo,
                    media: release.media
                )
                out.append(enriched)
            }
        }
        return out
    }

    private nonisolated func releaseContainsTrackTitle(
        _ release: MBRelease,
        trackTitle: String
    ) -> Bool {
        let needle = normalizedTrackTitle(trackTitle)

        let tracks = release.media?
            .flatMap { $0.tracks ?? [] } ?? []

        return tracks.contains { track in
            normalizedTrackTitle(track.title) == needle
        }
    }

    private nonisolated func normalizedTrackTitle(_ title: String) -> String {
        title
            .lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "“", with: "\"")
            .replacingOccurrences(of: "”", with: "\"")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated func artistMatchRank(
        _ credit: [MBArtistCredit]?,
        artistQuery: String
    ) -> Int {
        guard let credit else { return 3 }

        let haystack = credit
            .map(\.name)
            .joined(separator: " ")
            .lowercased()

        let query = artistQuery.lowercased()

        if haystack.contains(query) {
            return 0
        }

        let strongTokens = artistQueryTokens(from: query)

        if strongTokens.contains(where: { haystack.contains($0) }) {
            return 1
        }

        let weakTokens = query
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { !$0.isEmpty }

        if weakTokens.contains(where: { haystack.contains($0) }) {
            return 2
        }

        return 3
    }

    private nonisolated func artistQueryTokens(from query: String) -> [String] {
        let genericTokens: Set<String> = [
            "the", "a", "an",
            "and", "or", "of",
            "band", "trio", "quartet", "quintet",
            "ensemble", "orchestra", "choir",
            "group", "project"
        ]

        return query
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { token in
                token.count >= 3 && !genericTokens.contains(token)
            }
    }

    // MARK: - Private helpers

    private nonisolated func mediaPriority(_ media: [MBMedium]?) -> Int {
        let formats = media?.compactMap { $0.format?.lowercased() } ?? []
        if formats.contains(where: { $0.contains("vinyl") }) { return 0 }
        if formats.contains(where: { $0.contains("cd") }) { return 1 }
        if formats.contains(where: { $0.contains("digital") }) { return 2 }
        return 3
    }

    private nonisolated func year(from date: String?) -> Int {
        guard let date, date.count >= 4 else { return Int.max }
        return Int(date.prefix(4)) ?? Int.max
    }
}
