import Combine
import Foundation

@MainActor
protocol NavidromeCatalogConnectionProviding: AnyObject {
    func catalogCredentials() throws -> NavidromeCatalogCredentials
    func rendererCredentials() throws -> NavidromeCatalogCredentials
}

extension NavidromeCatalogConnectionProviding {
    func rendererCredentials() throws -> NavidromeCatalogCredentials {
        try catalogCredentials()
    }
}

nonisolated protocol OpenSubsonicCatalogClientProtocol: Sendable {
    func albumListPage(
        profile: NavidromeServerProfile,
        password: String,
        offset: Int,
        size: Int
    ) async throws -> [OpenSubsonicAlbum]

    func album(
        profile: NavidromeServerProfile,
        password: String,
        id: String
    ) async throws -> OpenSubsonicAlbum

    func song(
        profile: NavidromeServerProfile,
        password: String,
        id: String
    ) async throws -> OpenSubsonicSong
}

extension OpenSubsonicClient: OpenSubsonicCatalogClientProtocol {}

nonisolated private struct NavidromeMatchedSong: Sendable {
    let song: OpenSubsonicSong
    let fallbackArtist: String
}

nonisolated private struct NavidromeTrackPositionKey: Hashable, Sendable {
    let recordingID: String
    let discNumber: Int
    let trackNumber: Int
}

nonisolated private enum NavidromeAlbumTrack: Hashable, Sendable {
    case positioned(NavidromeTrackPositionKey)
    case recording(String)
}

/// Cached Navidrome availability keyed by MusicBrainz release and recording IDs.
@MainActor
final class NavidromeLibraryProvider: ObservableObject, LibraryProvider {
    let source: LibrarySource = .navidrome
    @Published private(set) var catalogState: LibraryCatalogState = .unknown
    @Published private(set) var catalogSummary = LibraryCatalogSummary()

    private let connection: any NavidromeCatalogConnectionProviding
    private let client: any OpenSubsonicCatalogClientProtocol
    private let pageSize: Int
    private let foregroundRefreshInterval: TimeInterval
    private let now: () -> Date
    private var releaseIDs = Set<String>()
    private var albumIDsByReleaseID = [String: Set<String>]()
    private var catalogReleasesByID = [String: LibraryCatalogRelease]()
    private var catalogProfileID: UUID?
    private var releasesWithCurrentTrackDetails = Set<String>()
    private var playbackIssuesByReleaseID = [String: PlaybackAssetResolutionError]()
    private var matchedSongsByReleaseID =
        [String: [String: NavidromeMatchedSong]]()
    private var positionedSongsByReleaseID =
        [String: [NavidromeTrackPositionKey: NavidromeMatchedSong]]()
    private var normalizedArtistCredits = Set<String>()
    private var normalizedArtistCreditsByAlbumTitle = [String: Set<String>]()
    private var catalogRefreshTask: Task<Void, Never>?
    private var detailLoadTasks = [String: Task<Void, Never>]()
    private var catalogGeneration = 0
    private var detailGeneration = 0
    private var lastSuccessfulCatalogRefresh: Date?
    private var connectionObservation: AnyCancellable?

    init(
        connectionStore: NavidromeConnectionStore,
        client: any OpenSubsonicCatalogClientProtocol = OpenSubsonicClient(),
        pageSize: Int = 500,
        foregroundRefreshInterval: TimeInterval = 5 * 60,
        now: @escaping () -> Date = Date.init
    ) {
        self.connection = connectionStore
        self.client = client
        self.pageSize = min(max(pageSize, 1), 500)
        self.foregroundRefreshInterval = max(foregroundRefreshInterval, 0)
        self.now = now
        connectionObservation = connectionStore.$catalogConnectionRevision
            .dropFirst()
            .sink { @MainActor [weak self, weak connectionStore] _ in
                guard let self else { return }
                self.invalidateCatalog()
                let generation = self.catalogGeneration
                Task { @MainActor [weak self, weak connectionStore] in
                    guard let self, let connectionStore,
                          generation == self.catalogGeneration,
                          connectionStore.isConfigured else { return }
                    await self.refreshCatalog()
                }
            }
    }

    init(
        connection: any NavidromeCatalogConnectionProviding,
        client: any OpenSubsonicCatalogClientProtocol,
        pageSize: Int = 500,
        foregroundRefreshInterval: TimeInterval = 5 * 60,
        now: @escaping () -> Date = Date.init
    ) {
        self.connection = connection
        self.client = client
        self.pageSize = min(max(pageSize, 1), 500)
        self.foregroundRefreshInterval = max(foregroundRefreshInterval, 0)
        self.now = now
    }

    var availabilityChanges: AnyPublisher<Void, Never> {
        objectWillChange.eraseToAnyPublisher()
    }

    func refreshCatalog() async {
        if let catalogRefreshTask {
            await catalogRefreshTask.value
            return
        }

        let refreshGeneration = catalogGeneration
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performCatalogRefresh(generation: refreshGeneration)
        }
        catalogRefreshTask = task
        await task.value
        if refreshGeneration == catalogGeneration {
            catalogRefreshTask = nil
        }
    }

    func refreshCatalogIfNeeded() async {
        if let lastSuccessfulCatalogRefresh {
            let age = now().timeIntervalSince(lastSuccessfulCatalogRefresh)
            if age >= 0, age < foregroundRefreshInterval {
                return
            }
        }
        await refreshCatalog()
    }

    private func performCatalogRefresh(generation refreshGeneration: Int) async {
        catalogState = .loading

        do {
            let credentials = try connection.catalogCredentials()
            var refreshedReleaseIDs = Set<String>()
            var refreshedAlbumIDsByReleaseID = [String: Set<String>]()
            var refreshedCatalogReleasesByID =
                [String: LibraryCatalogRelease]()
            var releasesMissingTrackLists = Set<String>()
            var refreshedArtistCredits = Set<String>()
            var refreshedArtistCreditsByAlbumTitle = [String: Set<String>]()
            var seenAlbumIDs = Set<String>()
            var offset = 0

            while true {
                try Task.checkCancellation()
                let albums = try await client.albumListPage(
                    profile: credentials.profile,
                    password: credentials.password,
                    offset: offset,
                    size: pageSize
                )

                let pageAlbumIDs = Set(albums.map(\.id))
                if !albums.isEmpty,
                   pageAlbumIDs.isSubset(of: seenAlbumIDs) {
                    throw NavidromeConnectionError.invalidResponse
                }
                seenAlbumIDs.formUnion(pageAlbumIDs)

                for album in albums {
                    let artistCredits = Self.normalizedArtistCredits(
                        in: album
                    )
                    guard let releaseID = Self.releaseID(
                        from: album.musicBrainzID
                    ) else {
                        continue
                    }
                    // Only identified albums are playable MusicBrainz
                    // results. Artist credits from untagged Navidrome albums
                    // must not paint unrelated MB artist rows as playable.
                    refreshedArtistCredits.formUnion(artistCredits)
                    refreshedReleaseIDs.insert(releaseID)
                    refreshedAlbumIDsByReleaseID[releaseID, default: []]
                        .insert(album.id)
                    if refreshedCatalogReleasesByID[releaseID] == nil {
                        refreshedCatalogReleasesByID[releaseID] =
                            Self.catalogRelease(
                                releaseID: releaseID,
                                album: album
                            )
                        if album.listedSongs == nil {
                            releasesMissingTrackLists.insert(releaseID)
                        }
                    }
                    let albumTitle = Self.normalizedLibraryText(
                        album.name
                    )
                    if !albumTitle.isEmpty {
                        refreshedArtistCreditsByAlbumTitle[
                            albumTitle,
                            default: []
                        ].formUnion(artistCredits)
                    }
                }

                offset += albums.count
                if albums.count < pageSize {
                    break
                }
            }

            try Task.checkCancellation()
            guard refreshGeneration == catalogGeneration else { return }
            // A stable album ID says nothing about its songs after a server scan.
            invalidateTrackDetailLoads()
            matchedSongsByReleaseID = matchedSongsByReleaseID.filter {
                refreshedAlbumIDsByReleaseID[$0.key] == albumIDsByReleaseID[$0.key]
            }
            positionedSongsByReleaseID = positionedSongsByReleaseID.filter {
                refreshedAlbumIDsByReleaseID[$0.key] == albumIDsByReleaseID[$0.key]
            }
            // An omitted track list leaves the last known titles usable for search.
            for releaseID in releasesMissingTrackLists {
                if credentials.profile.id == catalogProfileID,
                   refreshedAlbumIDsByReleaseID[releaseID] == albumIDsByReleaseID[releaseID],
                   let refreshedRelease = refreshedCatalogReleasesByID[releaseID],
                   let previous = catalogReleasesByID[releaseID] {
                    refreshedCatalogReleasesByID[releaseID] = Self.withTrackMetadata(
                        refreshedRelease, titles: previous.trackTitles, format: refreshedRelease.format ?? previous.format
                    )
                }
            }
            releaseIDs = refreshedReleaseIDs
            catalogProfileID = credentials.profile.id
            albumIDsByReleaseID = refreshedAlbumIDsByReleaseID
            catalogReleasesByID = refreshedCatalogReleasesByID
            normalizedArtistCredits = refreshedArtistCredits
            normalizedArtistCreditsByAlbumTitle =
                refreshedArtistCreditsByAlbumTitle
            catalogSummary = LibraryCatalogSummary(
                identifiedAlbumCount: refreshedAlbumIDsByReleaseID.values
                    .reduce(0) { $0 + $1.count },
                totalAlbumCount: seenAlbumIDs.count
            )
            lastSuccessfulCatalogRefresh = now()
            catalogState = .ready
        } catch is CancellationError {
            guard refreshGeneration == catalogGeneration else { return }
            catalogState = lastSuccessfulCatalogRefresh == nil
                ? .unknown : .ready
        } catch {
            guard refreshGeneration == catalogGeneration else { return }
            catalogState = lastSuccessfulCatalogRefresh == nil
                ? .failed(error.localizedDescription) : .ready
        }
    }

    func prepareTrackAvailability(forRelease releaseID: String) async {
        guard let releaseID = Self.releaseID(from: releaseID) else { return }
        let connectionGeneration = catalogGeneration
        repeat {
            if catalogState != .ready {
                await refreshCatalog()
            }
            guard !Task.isCancelled, catalogGeneration == connectionGeneration,
                  catalogState == .ready else { return }
            let generation = detailGeneration
            await prepareTrackAvailability(releaseID: releaseID, generation: generation)
            if generation == detailGeneration { return }
        } while !Task.isCancelled && catalogGeneration == connectionGeneration
    }

    private func prepareTrackAvailability(releaseID: String, generation: Int) async {
        guard !releasesWithCurrentTrackDetails.contains(releaseID),
              let albumIDs = albumIDsByReleaseID[releaseID],
              !albumIDs.isEmpty else {
            return
        }

        if let detailLoadTask = detailLoadTasks[releaseID] {
            await detailLoadTask.value
            return
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.loadTrackAvailability(
                releaseID: releaseID,
                albumIDs: albumIDs,
                generation: generation
            )
        }
        detailLoadTasks[releaseID] = task
        await task.value
        if generation == detailGeneration {
            detailLoadTasks[releaseID] = nil
        }
    }

    func searchCatalog(
        query: LibraryCatalogQuery,
        limit: Int
    ) -> [LibraryCatalogRelease] {
        return LibraryCatalogSearch.search(
            catalogReleasesByID.keys.sorted().compactMap {
                catalogReleasesByID[$0]
            },
            query: query,
            limit: limit
        )
    }

    private func loadTrackAvailability(
        releaseID: String,
        albumIDs: Set<String>,
        generation: Int
    ) async {
        let hasMultipleAlbums = albumIDs.count > 1
        do {
            let credentials = try connection.catalogCredentials()
            var candidates: [OpenSubsonicAlbum] = []
            for albumID in albumIDs.sorted() {
                try Task.checkCancellation()
                let detail = try await client.album(
                    profile: credentials.profile, password: credentials.password, id: albumID
                )
                try Task.checkCancellation()
                guard generation == detailGeneration,
                      albumIDsByReleaseID[releaseID] == albumIDs else { return }
                guard detail.id == albumID else { throw NavidromeConnectionError.invalidResponse }
                if hasMultipleAlbums, let returnedRelease = Self.releaseID(from: detail.musicBrainzID),
                   returnedRelease != releaseID {
                    throw NavidromeConnectionError.invalidResponse
                }
                candidates.append(detail)
            }

            releasesWithCurrentTrackDetails.insert(releaseID)
            guard let detail = hasMultipleAlbums ? Self.preferredAlbum(in: candidates) : candidates.first else {
                setPlaybackIssue(.ambiguousNavidromeAlbums, forRelease: releaseID)
                return
            }
            playbackIssuesByReleaseID[releaseID] = nil
            let matched = Self.uniqueMatchedSongs(in: detail)
            let positioned = Self.uniquelyPositionedSongs(in: detail)
            matchedSongsByReleaseID[releaseID] = hasMultipleAlbums
                ? matched.filter { ($0.value.song.size ?? 0) > 0 } : matched
            positionedSongsByReleaseID[releaseID] = hasMultipleAlbums
                ? positioned.filter { ($0.value.song.size ?? 0) > 0 } : positioned
            if let existing = catalogReleasesByID[releaseID] {
                catalogReleasesByID[releaseID] = Self.withTrackMetadata(
                    existing, titles: detail.songs.compactMap(\.title),
                    format: Self.albumFormat(detail) ?? existing.format
                )
            }
            objectWillChange.send()
        } catch {
            guard hasMultipleAlbums, !Task.isCancelled, generation == detailGeneration else { return }
            // An unread candidate may contain a better match. Retry on the next access.
            setPlaybackIssue(.unverifiedNavidromeAlbums, forRelease: releaseID)
        }
    }

    private func setPlaybackIssue(_ issue: PlaybackAssetResolutionError, forRelease releaseID: String) {
        playbackIssuesByReleaseID[releaseID] = issue
        matchedSongsByReleaseID[releaseID] = nil
        positionedSongsByReleaseID[releaseID] = nil
        objectWillChange.send()
    }

    func playbackIssue(forRelease releaseID: String) -> PlaybackAssetResolutionError? {
        guard let releaseID = Self.releaseID(from: releaseID) else { return nil }
        return playbackIssuesByReleaseID[releaseID]
    }

    func containsRelease(_ releaseID: String) -> Bool {
        guard let releaseID = Self.releaseID(from: releaseID) else {
            return false
        }
        return releaseIDs.contains(releaseID)
    }

    func containsArtist(named artistName: String) -> Bool {
        let artist = Self.normalizedLibraryText(artistName)
        guard !artist.isEmpty else { return false }
        return normalizedArtistCredits.contains(artist)
    }

    func containsReleaseGroup(title: String, artistName: String) -> Bool {
        let artist = Self.normalizedLibraryText(artistName)
        let album = Self.normalizedLibraryText(title)
        guard !artist.isEmpty, !album.isEmpty else { return false }
        return normalizedArtistCreditsByAlbumTitle[album]?.contains {
            Self.artistCredit($0, contains: artist)
        } == true
    }

    func containsTrack(_ identity: LibraryTrackIdentity) -> Bool {
        matchedSong(for: identity) != nil
    }

    func playableTrack(
        for identity: LibraryTrackIdentity
    ) -> LibraryPlayableTrack? {
        guard let releaseID = Self.releaseID(from: identity.releaseID),
              let recordingID = Self.recordingID(from: identity.recordingID),
              let profileID = catalogProfileID,
              let match = matchedSong(for: identity)
        else {
            return nil
        }
        let song = match.song
        return LibraryPlayableTrack(
            id: song.id,
            releaseTrackID: identity.releaseTrackID,
            recordingID: recordingID,
            releaseID: releaseID,
            fallbackArtist: match.fallbackArtist,
            duration: song.duration.map(TimeInterval.init),
            audioFormat: Self.playbackAudioFormat(for: song),
            assetReference: PlaybackAssetReference(
                source: source,
                providerItemID: song.id,
                displayName: "NAVIDROME",
                navidromeTrack: NavidromeTrackReference(profileID: profileID, identity: identity)
            )
        )
    }

    func resolvePlaybackAsset(
        _ reference: PlaybackAssetReference
    ) async throws -> PlaybackSource {
        guard reference.source == source else {
            throw PlaybackAssetResolutionError.assetUnavailable
        }
        let match: NavidromeMatchedSong?
        if let track = reference.navidromeTrack {
            let generation = catalogGeneration
            await prepareTrackAvailability(forRelease: track.identity.releaseID)
            try Task.checkCancellation()
            guard generation == catalogGeneration, track.profileID == catalogProfileID else {
                throw PlaybackAssetResolutionError.assetUnavailable
            }
            if let issue = playbackIssue(forRelease: track.identity.releaseID) { throw issue }
            match = matchedSong(for: track.identity)
        } else {
            match = cachedMatch(withSongID: reference.providerItemID)
        }
        guard let match,
              let mediaSize = match.song.size,
              mediaSize > 0 else {
            throw PlaybackAssetResolutionError.assetUnavailable
        }
        return .remoteAudio(
            NavidromeRemoteAudioByteSourceProvider.playbackAsset(
                for: match.song, size: mediaSize, connection: connection, client: client
            )
        )
    }

    /// Reconstructs the album queue around a song URI reported by a renderer.
    /// The returned items already own remote assets so adopting playback does
    /// not depend on which release details happen to be cached in the UI.
    func playbackQueue(
        containingNavidromeSongID songID: String
    ) async throws -> ReleasePlaybackQueue {
        let credentials = try connection.catalogCredentials()
        let currentSong = try await client.song(
            profile: credentials.profile,
            password: credentials.password,
            id: songID
        )
        guard let albumID = currentSong.albumID?.nilIfBlank else {
            throw PlaybackAssetResolutionError.assetUnavailable
        }
        let album = try await client.album(
            profile: credentials.profile,
            password: credentials.password,
            id: albumID
        )
        let fallbackArtist = album.artist?.nilIfBlank
            ?? album.artists.map(\.name).joined(separator: ", ")
        let releaseID = Self.releaseID(from: album.musicBrainzID)
        var selectedIndex: Int?
        var items = [PlaybackQueueItem]()

        for song in album.songs {
            guard let mediaSize = song.size, mediaSize > 0 else { continue }
            if song.id == songID {
                selectedIndex = items.count
            }
            let asset = NavidromeRemoteAudioByteSourceProvider.playbackAsset(
                for: song, size: mediaSize, connection: connection, client: client
            )
            let track = PlaybackTrack(
                id: song.id,
                releaseTrackID: nil,
                recordingID: Self.recordingID(from: song.musicBrainzID),
                releaseID: releaseID,
                title: song.title?.nilIfBlank ?? "Unknown track",
                artist: song.artist?.nilIfBlank ?? fallbackArtist,
                albumTitle: song.album?.nilIfBlank ?? album.name,
                duration: song.duration.map(TimeInterval.init),
                artworkData: nil,
                discNumber: song.discNumber,
                trackNumber: song.track,
                audioFormat: Self.playbackAudioFormat(for: song)
            )
            items.append(
                PlaybackQueueItem(track: track, source: .remoteAudio(asset))
            )
        }

        guard let selectedIndex, !items.isEmpty else {
            throw PlaybackAssetResolutionError.assetUnavailable
        }
        return ReleasePlaybackQueue(items: items, selectedIndex: selectedIndex)
    }

    private func invalidateCatalog() {
        catalogGeneration += 1
        catalogRefreshTask?.cancel()
        catalogRefreshTask = nil
        invalidateTrackDetailLoads()
        releaseIDs.removeAll()
        albumIDsByReleaseID.removeAll()
        catalogReleasesByID.removeAll()
        catalogProfileID = nil
        matchedSongsByReleaseID.removeAll()
        positionedSongsByReleaseID.removeAll()
        normalizedArtistCredits.removeAll()
        normalizedArtistCreditsByAlbumTitle.removeAll()
        catalogSummary = LibraryCatalogSummary()
        lastSuccessfulCatalogRefresh = nil
        catalogState = .unknown
    }

    private func invalidateTrackDetailLoads() {
        detailGeneration &+= 1
        for task in detailLoadTasks.values { task.cancel() }
        detailLoadTasks.removeAll()
        releasesWithCurrentTrackDetails.removeAll()
        playbackIssuesByReleaseID.removeAll()
    }

    /// Candidates arrive in album ID order. Prefer a copy that covers every
    /// other candidate's verified tracks. Equivalent coverage keeps that order.
    nonisolated private static func preferredAlbum(in candidates: [OpenSubsonicAlbum]) -> OpenSubsonicAlbum? {
        let indexed = candidates.map { album in
            let positioned = uniquelyPositionedSongs(in: album).filter { ($0.value.song.size ?? 0) > 0 }
            let positionedIDs = Set(positioned.values.map { $0.song.id })
            let conflictingPositions = Dictionary(grouping: positioned.keys, by: \.discNumber)
                .values.contains { tracks in Set(tracks.map(\.trackNumber)).count != tracks.count }
            var required = Set(positioned.keys.map(NavidromeAlbumTrack.positioned))
            var offered = required
            for (recordingID, match) in uniqueMatchedSongs(in: album)
            where (match.song.size ?? 0) > 0 {
                let recording = NavidromeAlbumTrack.recording(recordingID)
                offered.insert(recording)
                if !positionedIDs.contains(match.song.id) {
                    required.insert(recording)
                }
            }
            return (album: album, required: required, offered: offered, conflictingPositions: conflictingPositions)
        }
        return indexed.first { candidate in
            !candidate.conflictingPositions && !candidate.required.isEmpty
                && indexed.allSatisfy { candidate.offered.isSuperset(of: $0.required) }
        }?.album
    }

    nonisolated static func releaseID(from value: String?) -> String? {
        canonicalMBID(from: value)
    }

    nonisolated static func recordingID(from value: String?) -> String? {
        canonicalMBID(from: value)
    }

    nonisolated private static func canonicalMBID(from value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let uuid = UUID(uuidString: trimmed),
              uuid.uuidString.caseInsensitiveCompare(trimmed) == .orderedSame else {
            return nil
        }
        return uuid.uuidString.lowercased()
    }

    nonisolated private static func normalizedArtistCredits(
        in album: OpenSubsonicAlbum
    ) -> Set<String> {
        let values = album.artists.map(\.name) + [album.artist].compactMap { $0 }
        return Set(
            values.compactMap { value in
                let normalized = normalizedLibraryText(value)
                return normalized.isEmpty ? nil : normalized
            }
        )
    }

    nonisolated private static func catalogRelease(
        releaseID: String,
        album: OpenSubsonicAlbum
    ) -> LibraryCatalogRelease {
        let artistName = album.artist?.trimmingCharacters(
            in: .whitespacesAndNewlines
        ) ?? ""
        let fallbackArtist = artistName.isEmpty
            ? album.artists.map(\.name).joined(separator: ", ")
            : artistName
        return LibraryCatalogRelease(
            releaseID: releaseID,
            title: album.name,
            artistName: fallbackArtist,
            format: albumFormat(album),
            trackTitles: album.songs.compactMap(\.title)
        )
    }

    nonisolated private static func albumFormat(
        _ album: OpenSubsonicAlbum
    ) -> String? {
        let formats = Set(
            album.songs.compactMap { song in
                let suffix = song.suffix?.trimmingCharacters(
                    in: .whitespacesAndNewlines
                ) ?? ""
                return suffix.isEmpty ? nil : suffix.uppercased()
            }
        )
        guard !formats.isEmpty else { return nil }
        return formats.sorted().joined(separator: "/")
    }

    nonisolated private static func withTrackMetadata(
        _ release: LibraryCatalogRelease, titles: [String], format: String?
    ) -> LibraryCatalogRelease {
        LibraryCatalogRelease(
            releaseID: release.releaseID, title: release.title, artistName: release.artistName,
            date: release.date, country: release.country, label: release.label,
            format: format, trackTitles: titles
        )
    }

    nonisolated private static func normalizedLibraryText(
        _ value: String
    ) -> String {
        LibraryCatalogSearch.normalizedText(value)
    }

    nonisolated private static func artistCredit(
        _ credit: String,
        contains artist: String
    ) -> Bool {
        credit == artist
            || credit.hasPrefix("\(artist) ")
            || credit.hasSuffix(" \(artist)")
            || credit.contains(" \(artist) ")
    }

    nonisolated private static func uniqueRecordingIDs(
        in songs: [OpenSubsonicSong]
    ) -> Set<String> {
        var occurrenceCounts = [String: Int]()
        for song in songs {
            guard let recordingID = recordingID(from: song.musicBrainzID) else {
                continue
            }
            occurrenceCounts[recordingID, default: 0] += 1
        }
        return Set(
            occurrenceCounts.compactMap { recordingID, count in
                count == 1 ? recordingID : nil
            }
        )
    }

    nonisolated private static func uniqueMatchedSongs(
        in album: OpenSubsonicAlbum
    ) -> [String: NavidromeMatchedSong] {
        let uniqueIDs = uniqueRecordingIDs(in: album.songs)
        let albumArtist = album.artist?.trimmingCharacters(
            in: .whitespacesAndNewlines
        ) ?? ""
        let fallbackArtist = albumArtist.isEmpty
            ? album.artists.map(\.name).joined(separator: ", ")
            : albumArtist
        var matches = [String: NavidromeMatchedSong]()
        for song in album.songs {
            guard let recordingID = recordingID(from: song.musicBrainzID),
                  uniqueIDs.contains(recordingID) else {
                continue
            }
            matches[recordingID] = NavidromeMatchedSong(
                song: song,
                fallbackArtist: fallbackArtist
            )
        }
        return matches
    }

    nonisolated private static func uniquelyPositionedSongs(
        in album: OpenSubsonicAlbum
    ) -> [NavidromeTrackPositionKey: NavidromeMatchedSong] {
        let albumArtist = album.artist?.trimmingCharacters(
            in: .whitespacesAndNewlines
        ) ?? ""
        let fallbackArtist = albumArtist.isEmpty
            ? album.artists.map(\.name).joined(separator: ", ")
            : albumArtist
        var candidates = [
            NavidromeTrackPositionKey: [NavidromeMatchedSong]
        ]()

        for song in album.songs {
            guard let recordingID = recordingID(from: song.musicBrainzID),
                  let discNumber = song.discNumber,
                  discNumber > 0,
                  let trackNumber = song.track,
                  trackNumber > 0 else {
                continue
            }
            let key = NavidromeTrackPositionKey(
                recordingID: recordingID,
                discNumber: discNumber,
                trackNumber: trackNumber
            )
            candidates[key, default: []].append(
                NavidromeMatchedSong(
                    song: song,
                    fallbackArtist: fallbackArtist
                )
            )
        }

        return candidates.compactMapValues { matches in
            matches.count == 1 ? matches[0] : nil
        }
    }

    private func matchedSong(
        for identity: LibraryTrackIdentity
    ) -> NavidromeMatchedSong? {
        guard let releaseID = Self.releaseID(from: identity.releaseID),
              let recordingID = Self.recordingID(from: identity.recordingID)
        else {
            return nil
        }

        if let mediumPosition = identity.mediumPosition,
           let trackPosition = identity.trackPosition {
            let key = NavidromeTrackPositionKey(
                recordingID: recordingID,
                discNumber: mediumPosition,
                trackNumber: trackPosition
            )
            if let match = positionedSongsByReleaseID[releaseID]?[key] {
                return match
            }
        }

        guard identity.allowsRecordingFallback else { return nil }
        return matchedSongsByReleaseID[releaseID]?[recordingID]
    }

    private func cachedMatch(withSongID songID: String) -> NavidromeMatchedSong? {
        if let match = matchedSongsByReleaseID.values.lazy.compactMap({ matches in
            matches.values.first { $0.song.id == songID }
        }).first {
            return match
        }
        return positionedSongsByReleaseID.values.lazy.compactMap({ matches in
            matches.values.first { $0.song.id == songID }
        }).first
    }

    nonisolated private static func playbackAudioFormat(
        for song: OpenSubsonicSong
    ) -> PlaybackAudioFormat? {
        guard let sampleRate = song.samplingRate,
              sampleRate > 0,
              let channelCount = song.channelCount,
              channelCount > 0 else {
            return nil
        }
        return PlaybackAudioFormat(
            codec: song.suffix?.uppercased() ?? "REMOTE",
            bitDepth: song.bitDepth,
            sampleRate: Double(sampleRate),
            bitrate: song.bitRate.map { Double($0) * 1_000 },
            channelCount: channelCount
        )
    }
}

private extension String {
    var nilIfBlank: String? {
        trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self
    }
}
