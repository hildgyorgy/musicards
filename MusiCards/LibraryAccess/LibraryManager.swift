import Combine
import Foundation

private extension MBReleaseGroupSummary {
    var hasNoFirstReleaseDate: Bool { firstReleaseDate?.isEmpty != false }

    func fillingMissingMetadata(from details: Self) -> Self {
        Self(
            id: id, title: title,
            primaryType: primaryType ?? details.primaryType,
            secondaryTypes: secondaryTypes ?? details.secondaryTypes,
            firstReleaseDate: hasNoFirstReleaseDate ? details.firstReleaseDate : firstReleaseDate,
            disambiguation: disambiguation ?? details.disambiguation
        )
    }
}

/// Source-independent availability facade used by Search and library-aware UI.
///
@MainActor
final class LibraryManager: ObservableObject {
    private let localProvider: any LibraryProvider
    private let navidromeProvider: (any LibraryProvider)?
    private var provider: any LibraryProvider
    private var availabilityObservation: AnyCancellable?
    private let metadataService: any MusicBrainzSearchServing
    private var releaseMetadata: [String: MBReleaseSearchResult] = [:]
    private var releasesByGroup: [String: Set<String>] = [:]
    private var releaseGroupMetadata: [String: MBReleaseGroupSummary] = [:]

    init(
        provider: any LibraryProvider,
        metadataService: any MusicBrainzSearchServing = MusicBrainzService()
    ) {
        self.metadataService = metadataService
        self.localProvider = provider
        self.navidromeProvider = nil
        self.provider = provider
        observeActiveProvider()
    }

    init(
        localProvider: any LibraryProvider,
        navidromeProvider: any LibraryProvider,
        metadataService: any MusicBrainzSearchServing = MusicBrainzService()
    ) {
        self.metadataService = metadataService
        self.localProvider = localProvider
        self.navidromeProvider = navidromeProvider
        self.provider = localProvider
        observeActiveProvider()
    }

    private func observeActiveProvider() {
        availabilityObservation = provider.availabilityChanges.sink {
            @MainActor [weak self] in
            self?.objectWillChange.send()
        }
    }

    convenience init(localLibrary: LocalLibraryStore) {
        self.init(provider: LocalLibraryProvider(store: localLibrary))
    }

    var source: LibrarySource {
        provider.source
    }

    var catalogState: LibraryCatalogState {
        provider.catalogState
    }

    var catalogSummary: LibraryCatalogSummary {
        provider.catalogSummary
    }

    func setActiveSource(_ source: LibrarySource?) {
        let selectedProvider: any LibraryProvider
        switch source ?? .local {
        case .local:
            selectedProvider = localProvider
        case .navidrome:
            guard let navidromeProvider else { return }
            selectedProvider = navidromeProvider
        }

        guard provider !== selectedProvider else {
            if provider.source == .navidrome {
                switch provider.catalogState {
                case .unknown, .failed:
                    let providerToRefresh = provider
                    Task { await providerToRefresh.refreshCatalog() }
                case .loading, .ready:
                    break
                }
            }
            return
        }

        objectWillChange.send()
        provider = selectedProvider
        observeActiveProvider()

        if provider.source == .navidrome {
            let providerToRefresh = provider
            Task { await providerToRefresh.refreshCatalog() }
        }
    }

    func refreshActiveCatalogIfNeeded() async {
        await provider.refreshCatalogIfNeeded()
    }

    func searchCatalog(
        query: LibraryCatalogQuery,
        limit: Int = 50
    ) -> [LibraryCatalogRelease] {
        provider.searchCatalog(query: query, limit: limit)
    }

    func prepareTrackAvailability(forRelease releaseID: String) async {
        await provider.prepareTrackAvailability(forRelease: releaseID)
    }

    func playbackIssue(forRelease releaseID: String) -> PlaybackAssetResolutionError? {
        provider.playbackIssue(forRelease: releaseID)
    }

    func prepareTrackAvailability(
        forRelease releaseID: String,
        from source: LibrarySource
    ) async {
        switch source {
        case .local:
            await localProvider.prepareTrackAvailability(
                forRelease: releaseID
            )
        case .navidrome:
            await navidromeProvider?.prepareTrackAvailability(
                forRelease: releaseID
            )
        }
    }

    func containsRelease(_ releaseID: String) -> Bool {
        provider.containsRelease(releaseID)
    }

    func containsArtist(named artistName: String) -> Bool {
        provider.containsArtist(named: artistName)
    }

    func containsReleaseGroup(title: String, artistName: String) -> Bool {
        provider.containsReleaseGroup(title: title, artistName: artistName)
    }

    /// Membership is MusicBrainz metadata; ownership is always checked against
    /// the current provider, including after disconnects and source changes.
    func containsReleaseGroup(id: String) -> Bool {
        releasesByGroup[id.lowercased()]?.contains {
            provider.containsRelease($0)
        } == true
    }

    func libraryDiscography(
        artistID: String?,
        musicBrainzGroups: [MBReleaseGroupSummary]
    ) -> [MBReleaseGroupSummary] {
        var seen = Set<String>()
        var groups = musicBrainzGroups.filter {
            containsReleaseGroup(id: $0.id) && seen.insert($0.id.lowercased()).inserted
        }
        // The release's credits can include an artist absent from the
        // release group's own credits. The release MBID proves ownership.
        if let artistID {
            var groupIndices = Dictionary(uniqueKeysWithValues: groups.enumerated().map {
                ($0.element.id.lowercased(), $0.offset)
            })
            for release in releaseMetadata.values.sorted(by: { $0.id < $1.id }) {
                guard let group = release.releaseGroup,
                      hasArtistCredit(artistID, on: release),
                      provider.containsRelease(release.id) else { continue }
                let summary = MBReleaseGroupSummary(
                    id: group.id, title: group.title ?? release.title,
                    primaryType: group.primaryType, secondaryTypes: group.secondaryTypes,
                    firstReleaseDate: group.firstReleaseDate, disambiguation: nil
                )
                let id = group.id.lowercased()
                if let index = groupIndices[id] {
                    groups[index] = groups[index].fillingMissingMetadata(from: summary)
                } else {
                    groupIndices[id] = groups.count
                    groups.append(summary)
                }
            }
        }
        return groups.map { group in
            guard let details = releaseGroupMetadata[group.id.lowercased()] else { return group }
            return group.fillingMissingMetadata(from: details)
        }
    }

    func prepareDiscographyMetadata(for groups: [MBReleaseGroupSummary]) async {
        let missing = Set(groups.filter {
            $0.primaryType == nil || $0.secondaryTypes == nil || $0.hasNoFirstReleaseDate
        }.map { $0.id.lowercased() }).filter {
            MBIdentifiers.isMBID($0) && releaseGroupMetadata[$0] == nil
        }.sorted()
        let batchSize = 25
        for start in stride(from: 0, to: missing.count, by: batchSize) {
            guard !Task.isCancelled else { return }
            let batch = Array(missing[start..<min(start + batchSize, missing.count)])
            do {
                let results = try await metadataService.searchReleaseGroups(ids: batch)
                try Task.checkCancellation()
                let requested = Set(batch)
                let accepted = results.filter { requested.contains($0.id.lowercased()) }
                if !accepted.isEmpty { objectWillChange.send() }
                for group in accepted {
                    releaseGroupMetadata[group.id.lowercased()] = group
                }
            } catch {
                // The known fields remain usable and missing metadata can retry later.
                return
            }
        }
    }

    func ownedReleases(inReleaseGroup id: String) -> [LibraryCatalogRelease] {
        (releasesByGroup[id.lowercased()] ?? []).sorted().compactMap { releaseID in
            guard provider.containsRelease(releaseID) else { return nil }
            return searchCatalog(query: .releaseID(releaseID), limit: 1)
                .first { $0.releaseID.caseInsensitiveCompare(releaseID) == .orderedSame }
        }
    }

    func rememberReleaseGroup(id: String, releaseIDs: [String]) {
        let key = id.lowercased()
        let previous = releasesByGroup[key] ?? []
        let updated = previous.union(releaseIDs.map { $0.lowercased() })
        guard updated != previous else { return }
        objectWillChange.send()
        releasesByGroup[key] = updated
    }

    func releaseIDs(forArtist name: String) -> [String] {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        return searchCatalog(query: .artists(matching: name), limit: Int.max)
            .map { $0.releaseID.lowercased() }
            .filter(MBIdentifiers.isMBID)
            .sorted()
    }

    /// Fetch only owned candidates for this artist, in bounded identifier-only
    /// batches. Titles and credit punctuation never establish group membership.
    func prepareReleaseMetadata(for releaseIDs: [String]) async {
        let missing = Array(Set(releaseIDs.map { $0.lowercased() }))
            .filter { MBIdentifiers.isMBID($0) && releaseMetadata[$0] == nil }
            .sorted()
        let batchSize = 25
        for start in stride(from: 0, to: missing.count, by: batchSize) {
            guard !Task.isCancelled else { return }
            let batch = Array(missing[start..<min(start + batchSize, missing.count)])
            let query = batch.map { "reid:\($0)" }.joined(separator: " OR ")
            do {
                let results = try await metadataService.searchReleases(
                    query: query, limit: batch.count, offset: 0
                )
                try Task.checkCancellation()
                let requested = Set(batch)
                let accepted = results.filter { requested.contains($0.id.lowercased()) }
                if !accepted.isEmpty { objectWillChange.send() }
                for release in accepted {
                    releaseMetadata[release.id.lowercased()] = release
                    if let group = release.releaseGroup {
                        rememberReleaseGroup(id: group.id, releaseIDs: [release.id])
                    }
                }
            } catch {
                // Optional enrichment must not block browsing or cache failures.
                return
            }
        }
    }

    func artistForLibraryCredit(_ row: SearchArtistRow) async -> MBArtist? {
        let ids = releaseIDs(forLibraryCredit: row)
        await prepareReleaseMetadata(for: ids)
        guard !Task.isCancelled else { return nil }
        return cachedArtistForLibraryCredit(row, releaseIDs: ids)
    }

    func hasCachedArtistCredit(id: String) -> Bool {
        releaseMetadata.values.contains { release in
            hasArtistCredit(id, on: release) && provider.containsRelease(release.id)
        }
    }

    private func hasArtistCredit(_ id: String, on release: MBReleaseSearchResult) -> Bool {
        release.artistCredit?.contains {
            $0.artist?.id.caseInsensitiveCompare(id) == .orderedSame
        } == true
    }

    private func releaseIDs(forLibraryCredit row: SearchArtistRow) -> [String] {
        searchCatalog(query: .artists(matching: row.name), limit: Int.max)
            .filter { LibraryCatalogSearch.normalizedText($0.artistName)
                == LibraryCatalogSearch.normalizedText(row.name) }
            .map { $0.releaseID.lowercased() }
    }

    func cachedArtistForLibraryCredit(_ row: SearchArtistRow, releaseIDs ids: [String]) -> MBArtist? {
        guard ids.allSatisfy({ releaseMetadata[$0]?.artistCredit?.isEmpty == false }) else { return nil }
        let artists = ids.flatMap { releaseMetadata[$0]?.artistCredit ?? [] }
            .compactMap(\.artist)
            .filter { MBIdentifiers.isMBID($0.id) }
        let unique = Dictionary(artists.map { ($0.id.lowercased(), $0) },
                                uniquingKeysWith: { first, _ in first }).values
        let query = LibraryCatalogSearch.normalizedText(row.librarySearchTerm ?? row.name)
        guard !query.isEmpty else { return nil }
        let exact = unique.filter { LibraryCatalogSearch.normalizedText($0.name) == query }
        if exact.count == 1 { return exact.first }
        // A partial query can select a credited artist only when unambiguous.
        let tokens = query.split(separator: " ").map(String.init)
        let matching = unique.filter { artist in
            let name = LibraryCatalogSearch.normalizedText(artist.name)
            return tokens.allSatisfy { name.contains($0) }
        }
        return matching.count == 1 ? matching.first : nil
    }

    func containsTrack(_ identity: LibraryTrackIdentity) -> Bool {
        provider.containsTrack(identity)
    }

    func playableTrack(
        for identity: LibraryTrackIdentity
    ) -> LibraryPlayableTrack? {
        provider.playableTrack(for: identity)
    }

    func playableTrack(
        for identity: LibraryTrackIdentity,
        from source: LibrarySource
    ) -> LibraryPlayableTrack? {
        switch source {
        case .local:
            localProvider.playableTrack(for: identity)
        case .navidrome:
            navidromeProvider?.playableTrack(for: identity)
        }
    }
}

extension LibraryManager: PlaybackAssetResolving {
    func resolvePlaybackAsset(
        _ reference: PlaybackAssetReference
    ) async throws -> PlaybackSource {
        let resolvingProvider: any LibraryProvider
        switch reference.source {
        case .local:
            resolvingProvider = localProvider
        case .navidrome:
            guard let navidromeProvider else {
                throw PlaybackAssetResolutionError.providerUnavailable(
                    .navidrome
                )
            }
            resolvingProvider = navidromeProvider
        }
        return try await resolvingProvider.resolvePlaybackAsset(reference)
    }
}
