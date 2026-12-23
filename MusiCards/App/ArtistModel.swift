import Foundation
import Observation

@MainActor
@Observable
final class ArtistModel {
    private(set) var selectedArtistID: String?
    private(set) var selectedArtist: MBArtistDetail?
    private(set) var selectedArtistName: String = ""
    private(set) var selectedArtistLifeSpan: String?
    private(set) var isLoadingArtistHeader: Bool = false
    private(set) var isLoadingArtistWikipedia: Bool = false
    private(set) var isLoadingArtistDiscography: Bool = false
    private(set) var artistReleaseGroups: [MBReleaseGroupSummary] = []
    private(set) var discographyError: Error?
    private(set) var artistWikipedia: WikipediaSummary?
    private(set) var artistWikipediaError: Error?
    private(set) var isArtistWikipediaUnavailable: Bool = false
    private(set) var artistError: Error?
    private(set) var isLoadingMoreReleaseGroups: Bool = false
    private(set) var hasMoreReleaseGroups: Bool = false
    private(set) var releaseGroupPaginationError: Error?
    private let releaseGroupsPageSize: Int = 25
    private var releaseGroupsOffset: Int = 0
    private var currentArtistIDForGroups: String?
    private(set) var artistSelectionGeneration: UInt64 = 0
    private var artistLoadTask: Task<Void, Never>?
    private var artistWikipediaTask: Task<Void, Never>?
    private var artistDiscographyTask: Task<Void, Never>?
    private var artistPaginationTask: Task<Void, Never>?

    private let libraryManager: LibraryManager
    private let recentContentCache: RecentContentCache
    private let artistDetailLoader: @Sendable (String) async throws -> MBArtistDetail
    private let artistReleaseGroupsLoader:
        @Sendable (String, Int, Int) async throws -> (groups: [MBReleaseGroupSummary], hasMore: Bool)
    private let artistWikipediaLoader: @Sendable (URL) async throws -> WikipediaSummary?
    private let isRecentArtist: (String) -> Bool
    private let shouldPrefetchHiddenGroups: () -> Bool

    init(
        libraryManager: LibraryManager, recentContentCache: RecentContentCache,
        artistDetailLoader: @escaping @Sendable (String) async throws -> MBArtistDetail,
        artistReleaseGroupsLoader: @escaping @Sendable (String, Int, Int) async throws -> (groups: [MBReleaseGroupSummary], hasMore: Bool),
        artistWikipediaLoader: @escaping @Sendable (URL) async throws -> WikipediaSummary?,
        isRecentArtist: @escaping (String) -> Bool,
        shouldPrefetchHiddenGroups: @escaping () -> Bool
    ) {
        self.libraryManager = libraryManager
        self.recentContentCache = recentContentCache
        self.artistDetailLoader = artistDetailLoader
        self.artistReleaseGroupsLoader = artistReleaseGroupsLoader
        self.artistWikipediaLoader = artistWikipediaLoader
        self.isRecentArtist = isRecentArtist
        self.shouldPrefetchHiddenGroups = shouldPrefetchHiddenGroups
    }

    func selectArtist(
        id: String,
        name: String?,
        lifeSpan: String?,
        priority: TaskPriority?,
        activate: () -> Void
    ) {
        artistLoadTask?.cancel()
        artistWikipediaTask?.cancel()
        artistDiscographyTask?.cancel()
        artistPaginationTask?.cancel()
        artistSelectionGeneration &+= 1
        let generation = artistSelectionGeneration

        // Reset pagination
        releaseGroupsOffset = 0
        hasMoreReleaseGroups = false
        isLoadingMoreReleaseGroups = false
        releaseGroupPaginationError = nil
        currentArtistIDForGroups = id

        selectedArtistID = id
        selectedArtist = nil
        selectedArtistName = name ?? ""
        selectedArtistLifeSpan = lifeSpan
        artistReleaseGroups = []
        discographyError = nil
        artistWikipedia = nil
        artistWikipediaError = nil
        isArtistWikipediaUnavailable = false
        artistError = nil

        isLoadingArtistHeader = false
        isLoadingArtistWikipedia = true
        isLoadingArtistDiscography = true

        activate()
        artistLoadTask = Task(priority: priority) {
            await loadArtist(id: id, generation: generation)
        }
    }

    func retryArtist() {
        guard let artistID = selectedArtistID else { return }
        artistWikipediaTask?.cancel()
        artistError = nil
        artistWikipediaError = nil
        isArtistWikipediaUnavailable = false
        isLoadingArtistWikipedia = artistWikipedia == nil
        let generation = artistSelectionGeneration
        artistWikipediaTask = Task {
            await loadArtistDetail(id: artistID, generation: generation)
        }
    }

    func retryDiscography() {
        guard let artistID = selectedArtistID else { return }
        retryDiscography(for: artistID)
    }

    func retryArtistWikipedia() {
        guard let artistID = selectedArtistID else { return }
        artistWikipediaTask?.cancel()
        artistWikipediaError = nil
        isArtistWikipediaUnavailable = false
        isLoadingArtistWikipedia = artistWikipedia == nil
        let generation = artistSelectionGeneration
        artistWikipediaTask = Task {
            if let artist = selectedArtist {
                await loadArtistWikipedia(
                    for: artist,
                    id: artistID,
                    generation: generation
                )
            } else {
                await loadArtistDetail(id: artistID, generation: generation)
            }
        }
    }

    nonisolated static func hasUsableArtistHeader(
        artist: MBArtistDetail?,
        name: String
    ) -> Bool {
        artist != nil || !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func retryDiscography(for artistID: String) {
        artistDiscographyTask?.cancel()
        artistPaginationTask?.cancel()
        let generation = artistSelectionGeneration

        discographyError = nil
        releaseGroupPaginationError = nil
        artistReleaseGroups = []
        releaseGroupsOffset = 0
        hasMoreReleaseGroups = false
        isLoadingMoreReleaseGroups = false
        isLoadingArtistDiscography = true
        currentArtistIDForGroups = artistID

        artistDiscographyTask = Task {
            _ = await loadDiscographyPage(id: artistID, generation: generation)
        }
    }

    private func loadArtist(id: String, generation: UInt64) async {
        if let cached = await recentContentCache.artist(for: id) {
            guard generation == artistSelectionGeneration,
                  selectedArtistID == id else {
                return
            }
            selectedArtist = cached.artist
            selectedArtistName = cached.name
            selectedArtistLifeSpan = cached.lifeSpan
            artistReleaseGroups = cached.releaseGroups
            hasMoreReleaseGroups = cached.hasMoreReleaseGroups
            releaseGroupsOffset = cached.releaseGroups.count
            currentArtistIDForGroups = id
            if let title = cached.wikipediaTitle,
               let extract = cached.wikipediaExtract {
                let languageCode = cached.wikipediaLanguageCode ?? "en"
                if let pageURL = cached.wikipediaPageURL
                    ?? MusicBrainzService.wikipediaPageURL(
                        for: title,
                        languageCode: languageCode
                    ) {
                    artistWikipedia = WikipediaSummary(
                        title: title,
                        extract: extract,
                        languageCode: languageCode,
                        pageURL: pageURL
                    )
                }
            }
            discographyError = nil
            artistError = nil
        }

        guard generation == artistSelectionGeneration,
              selectedArtistID == id else { return }

        // Start the metadata/Wikipedia branch first. The discography branch is
        // independent and publishes as soon as its own first page arrives.
        artistWikipediaTask = Task {
            await loadArtistDetail(id: id, generation: generation)
        }
        await Task.yield()
        guard generation == artistSelectionGeneration,
              selectedArtistID == id else { return }
        artistDiscographyTask = Task {
            _ = await loadDiscographyPage(id: id, generation: generation)
        }
    }

    private func loadDiscographyPage(id: String, generation: UInt64) async -> Bool {
        if artistReleaseGroups.isEmpty {
            isLoadingArtistDiscography = true
        }
        defer {
            if !Task.isCancelled, generation == artistSelectionGeneration, selectedArtistID == id {
                isLoadingArtistDiscography = false
            }
        }
        do {
            let (groups, hasMore) = try await artistReleaseGroupsLoader(
                id,
                releaseGroupsPageSize,
                0
            )
            try Task.checkCancellation()
            guard generation == artistSelectionGeneration, selectedArtistID == id else { return false }
            artistReleaseGroups = groups
            discographyError = nil
            hasMoreReleaseGroups = hasMore && !groups.isEmpty
            releaseGroupsOffset = groups.count
            currentArtistIDForGroups = id
            await cacheSelectedArtist(id: id, generation: generation)
            return true
        } catch is CancellationError { return false }
        catch {
            guard !Task.isCancelled, generation == artistSelectionGeneration, selectedArtistID == id else { return false }
            discographyError = error
            if !Self.hasUsableArtistHeader(artist: selectedArtist, name: selectedArtistName) {
                artistError = error
            }
            return false
        }
    }

    private func loadArtistDetail(id: String, generation: UInt64) async {
        do {
            let artist = try await artistDetailLoader(id)
            guard generation == artistSelectionGeneration, selectedArtistID == id else { return }
            selectedArtist = artist
            artistError = nil
            if selectedArtistName.isEmpty { selectedArtistName = artist.name }
            if selectedArtistLifeSpan == nil {
                selectedArtistLifeSpan = MBTextFormatter.lifeSpanText(from: artist.lifeSpan)
            }

            await loadArtistWikipedia(
                for: artist,
                id: id,
                generation: generation
            )

        } catch is CancellationError {
            return
        } catch {
            guard generation == artistSelectionGeneration, selectedArtistID == id else { return }
            isLoadingArtistWikipedia = false
            if artistWikipedia == nil {
                artistWikipediaError = error
            }
            if !Self.hasUsableArtistHeader(artist: selectedArtist, name: selectedArtistName) {
                artistError = error
            }
        }
    }

    private func loadArtistWikipedia(
        for artist: MBArtistDetail,
        id: String,
        generation: UInt64
    ) async {
        guard generation == artistSelectionGeneration,
              selectedArtistID == id else { return }

        // A cached excerpt stays visible while its network refresh runs.
        isLoadingArtistWikipedia = artistWikipedia == nil
        artistWikipediaError = nil
        isArtistWikipediaUnavailable = false

        guard let wikidataURL = artist.relations?
            .first(where: { $0.type == "wikidata" })?
            .url?
            .resource
            .flatMap(URL.init(string:)) else {
            if artistWikipedia == nil {
                isArtistWikipediaUnavailable = true
            }
            isLoadingArtistWikipedia = false
            await cacheSelectedArtist(id: id, generation: generation)
            return
        }

        do {
            let summary = try await artistWikipediaLoader(wikidataURL)
            guard generation == artistSelectionGeneration,
                  selectedArtistID == id else { return }
            artistWikipedia = summary
            isArtistWikipediaUnavailable = summary == nil
            isLoadingArtistWikipedia = false
            await cacheSelectedArtist(id: id, generation: generation)
        } catch is CancellationError {
            return
        } catch {
            guard generation == artistSelectionGeneration,
                  selectedArtistID == id else { return }
            isLoadingArtistWikipedia = false
            if artistWikipedia == nil {
                artistWikipediaError = error
            }
        }
    }

    private func cacheSelectedArtist(id: String, generation: UInt64) async {
        guard generation == artistSelectionGeneration,
              selectedArtistID == id,
              isRecentArtist(id) else {
            return
        }
        await recentContentCache.save(
            RecentArtistSnapshot(
                savedAt: Date(),
                artist: selectedArtist,
                name: selectedArtistName,
                lifeSpan: selectedArtistLifeSpan,
                releaseGroups: artistReleaseGroups,
                hasMoreReleaseGroups: hasMoreReleaseGroups,
                wikipediaTitle: artistWikipedia?.title,
                wikipediaExtract: artistWikipedia?.extract,
                wikipediaLanguageCode: artistWikipedia?.languageCode,
                wikipediaPageURL: artistWikipedia?.pageURL
            ),
            for: id
        )
    }

    // MARK: - Release group pagination

    func loadMoreReleaseGroupsIfNeeded(currentItem: MBReleaseGroupSummary? = nil) {
        guard !isLoadingArtistDiscography, !isLoadingMoreReleaseGroups,
              hasMoreReleaseGroups, releaseGroupPaginationError == nil else { return }

        if let currentItem {
            // MusicBrainz browsing prefetches within five items of the end.
            let threshold = max(artistReleaseGroups.count - 5, 0)
            guard let index = artistReleaseGroups.firstIndex(where: { $0.id == currentItem.id }),
                  index >= threshold else { return }
        }

        isLoadingMoreReleaseGroups = true

        let generation = artistSelectionGeneration
        artistPaginationTask?.cancel()
        artistPaginationTask = Task { await loadMoreReleaseGroups(generation: generation) }
    }

    func retryReleaseGroupPagination() {
        releaseGroupPaginationError = nil
        loadMoreReleaseGroupsIfNeeded()
    }

    private func loadMoreReleaseGroups(generation: UInt64) async {
        defer {
            if !Task.isCancelled, generation == artistSelectionGeneration {
                isLoadingMoreReleaseGroups = false
            }
        }
        guard let artistID = currentArtistIDForGroups else {
            return
        }

        do {
            while true {
                try Task.checkCancellation()
                let (groups, hasMore) = try await artistReleaseGroupsLoader(
                    artistID, releaseGroupsPageSize, releaseGroupsOffset
                )
                try Task.checkCancellation()
                guard generation == artistSelectionGeneration, selectedArtistID == artistID else { return }

                artistReleaseGroups.append(contentsOf: groups)
                releaseGroupsOffset += groups.count
                hasMoreReleaseGroups = hasMore && !groups.isEmpty

                // In My Library an entire page can be filtered out, leaving
                // no new row to trigger the next request.
                guard hasMoreReleaseGroups, shouldPrefetchHiddenGroups(),
                      !groups.contains(where: { libraryManager.containsReleaseGroup(id: $0.id) }) else { return }
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, generation == artistSelectionGeneration, selectedArtistID == artistID else { return }
            releaseGroupPaginationError = error
        }
    }
}
