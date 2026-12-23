import Foundation
import Observation

@MainActor
@Observable
final class RecentsStore {
    private(set) var recentArtists: [SearchArtistRow] = []
    private(set) var recentReleases: [SearchReleaseRow] = []

    private let defaults: UserDefaults
    private let recentContentCache: RecentContentCache
    private let recentArtistsKey = "recentArtists"
    private let recentReleasesKey = "recentReleases"

    init(defaults: UserDefaults, cache: RecentContentCache) {
        self.defaults = defaults
        self.recentContentCache = cache
        loadRecents()
    }

    func addRecentArtist(_ artist: SearchArtistRow) {
        recentArtists.removeAll { $0.id == artist.id }
        recentArtists.insert(artist, at: 0)
        recentArtists = Array(recentArtists.prefix(3))
        saveRecents()
        pruneRecentContentCache()
    }

    func addRecentRelease(_ release: SearchReleaseRow) {
        recentReleases.removeAll { $0.id == release.id }
        recentReleases.insert(release, at: 0)
        recentReleases = Array(recentReleases.prefix(3))
        saveRecents()
        pruneRecentContentCache()
    }

    private func loadRecents() {
        if let artistData = defaults.data(forKey: recentArtistsKey),
           let decodedArtists = try? JSONDecoder().decode([SearchArtistRow].self, from: artistData) {
            recentArtists = decodedArtists
        }

        if let releaseData = defaults.data(forKey: recentReleasesKey),
           let decodedReleases = try? JSONDecoder().decode([SearchReleaseRow].self, from: releaseData) {
            recentReleases = decodedReleases
        }
    }

    private func saveRecents() {
        if let artistData = try? JSONEncoder().encode(recentArtists) {
            defaults.set(artistData, forKey: recentArtistsKey)
        }

        if let releaseData = try? JSONEncoder().encode(recentReleases) {
            defaults.set(releaseData, forKey: recentReleasesKey)
        }
    }

    func refreshReleaseMetadataFromCache() async {
        for id in recentReleases.map(\.id) {
            guard let cached = await recentContentCache.release(for: id) else {
                continue
            }
            updateReleaseMetadata(from: cached.release)
        }
    }

    func updateReleaseMetadata(from release: MBRelease) {
        guard let index = recentReleases.firstIndex(where: {
            $0.id == release.id
        }) else {
            return
        }

        recentReleases[index] = recentReleases[index].enriched(with: release)
        saveRecents()
    }

    private func pruneRecentContentCache() {
        let artistIDs = Set(recentArtists.map(\.id))
        let releaseIDs = Set(recentReleases.map(\.id))
        Task {
            await recentContentCache.retain(
                artistIDs: artistIDs,
                releaseIDs: releaseIDs
            )
        }
    }
}
