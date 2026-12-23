import Combine
@testable import MusiCards

@MainActor
class TestLibraryProvider: LibraryProvider {
    let source: LibrarySource
    var catalogState: LibraryCatalogState = .ready
    var catalogSummary = LibraryCatalogSummary()
    let availabilitySubject = PassthroughSubject<Void, Never>()
    var catalogReleases: [LibraryCatalogRelease] = []

    init(source: LibrarySource = .local) {
        self.source = source
    }

    var availabilityChanges: AnyPublisher<Void, Never> {
        availabilitySubject.eraseToAnyPublisher()
    }

    func refreshCatalog() async {}

    func refreshCatalogIfNeeded() async {
        await refreshCatalog()
    }

    func searchCatalog(query: LibraryCatalogQuery, limit: Int) -> [LibraryCatalogRelease] {
        LibraryCatalogSearch.search(catalogReleases, query: query, limit: limit)
    }

    func prepareTrackAvailability(forRelease releaseID: String) async {}

    func containsRelease(_ releaseID: String) -> Bool {
        catalogReleases.contains { $0.releaseID == releaseID }
    }

    func containsArtist(named artistName: String) -> Bool { false }
    func containsReleaseGroup(title: String, artistName: String) -> Bool { false }
    func containsTrack(_ identity: LibraryTrackIdentity) -> Bool { false }
    func playableTrack(for identity: LibraryTrackIdentity) -> LibraryPlayableTrack? { nil }

    func resolvePlaybackAsset(_ reference: PlaybackAssetReference) async throws -> PlaybackSource {
        throw PlaybackAssetResolutionError.assetUnavailable
    }
}
