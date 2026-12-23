import Foundation
#if os(iOS)
import MediaPlayer
#endif

@MainActor
final class AppleMusicReleaseLookup {
    struct Match {
        let release: SearchReleaseRow
        let releaseGroupID: String?
        let releaseGroupTitle: String
        let artist: String
    }

    private struct AlbumKey: Equatable {
        let album: String
        let artist: String

        init?(album: String?, artist: String?) {
            guard let album = album?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let artist = artist?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !album.isEmpty, !artist.isEmpty else { return nil }
            self.album = album
            self.artist = artist
        }
    }

    private var matchedAlbum: AlbumKey?
    private let load: (String, String) async throws -> Match?
    private var generation: UInt64 = 0
    private(set) var match: Match?

    init(load: @escaping (String, String) async throws -> Match?) {
        self.load = load
    }

    func refresh(album: String?, artist: String?, onChange: (Match?) -> Void) async {
        guard !Task.isCancelled else { return }
        generation &+= 1
        let request = generation
        let key = AlbumKey(album: album, artist: artist)
        if let key, key == matchedAlbum, let match {
            onChange(match)
            return
        }

        let result: Match?
        if let key {
            result = try? await load(key.album, key.artist)
        } else {
            result = nil
        }

        guard request == generation, !Task.isCancelled else { return }
        matchedAlbum = result == nil ? nil : key
        match = result
        onChange(result)
    }

    #if os(iOS)
    private var observer: NSObjectProtocol?
    private var refreshTask: Task<Void, Never>?
    private var refreshingAlbum: AlbumKey?

    convenience init(service: MusicBrainzService) {
        self.init { album, artist in
            let results = try await service.searchReleases(
                query: "\(artist), \(album)", limit: 5, offset: 0
            )
            guard let best = results.first else { return nil }

            let hasCoverArt = await CoverArtCache.shared.image(for: best.id, size: .thumbnail) != nil
            try Task.checkCancellation()
            let detail = try? await service.loadRelease(id: best.id)
            let row = SearchReleaseRow(
                id: best.id,
                title: best.title,
                artistLine: best.artistCredit?.compactMap { $0.name }.joined(separator: ", ") ?? "",
                metaLine: MBTextFormatter.releaseMetaLine(
                    year: MBTextFormatter.year(from: best.date),
                    country: best.country,
                    label: best.labelInfo?.compactMap { $0.label?.name }.first,
                    format: best.media?.compactMap { $0.format }.first
                ),
                disambiguation: best.disambiguation ?? "",
                hasCoverArt: hasCoverArt
            )
            return Match(
                release: row, releaseGroupID: detail?.releaseGroup?.id,
                releaseGroupTitle: detail?.releaseGroup?.title ?? best.title, artist: artist
            )
        }
    }

    func start(onChange: @escaping @MainActor (Match?) -> Void) {
        guard observer == nil else { return }
        let status = MPMediaLibrary.authorizationStatus()
        if status == .authorized {
            refreshFromPlayer(onChange: onChange)
        } else if status == .notDetermined {
            MPMediaLibrary.requestAuthorization { [weak self] status in
                guard status == .authorized else { return }
                Task { @MainActor in self?.refreshFromPlayer(onChange: onChange) }
            }
        }

        let player = MPMusicPlayerController.systemMusicPlayer
        player.beginGeneratingPlaybackNotifications()
        observer = NotificationCenter.default.addObserver(
            forName: .MPMusicPlayerControllerNowPlayingItemDidChange,
            object: player,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshFromPlayer(onChange: onChange) }
        }
    }

    private func refreshFromPlayer(onChange: @escaping @MainActor (Match?) -> Void) {
        let item = MPMusicPlayerController.systemMusicPlayer.nowPlayingItem
        let album = item?.albumTitle
        let artist = item?.albumArtist?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? item?.albumArtist : item?.artist
        let key = AlbumKey(album: album, artist: artist)
        if refreshTask != nil, key == refreshingAlbum { return }
        refreshTask?.cancel()
        refreshingAlbum = key
        refreshTask = Task { [weak self] in
            await self?.refresh(album: album, artist: artist, onChange: onChange)
            guard !Task.isCancelled else { return }
            self?.refreshTask = nil
        }
    }

    isolated deinit {
        refreshTask?.cancel()
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            MPMusicPlayerController.systemMusicPlayer.endGeneratingPlaybackNotifications()
        }
    }
    #endif
}
