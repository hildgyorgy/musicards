import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

@MainActor
final class PlaybackStarter {
    private let playbackController: PlaybackController
    private let libraryManager: LibraryManager
    private let releasePlaybackQueueBuilder: ReleasePlaybackQueueBuilder
    private let navidromeConnection: NavidromeConnectionStore
    private let releaseDetailLoader: @Sendable (String) async throws -> MBRelease
    private let releaseCoverLoader: @Sendable (String) async -> PlatformImage?

    init(
        playbackController: PlaybackController, libraryManager: LibraryManager,
        releasePlaybackQueueBuilder: ReleasePlaybackQueueBuilder,
        navidromeConnection: NavidromeConnectionStore,
        releaseDetailLoader: @escaping @Sendable (String) async throws -> MBRelease,
        releaseCoverLoader: @escaping @Sendable (String) async -> PlatformImage?
    ) {
        self.playbackController = playbackController
        self.libraryManager = libraryManager
        self.releasePlaybackQueueBuilder = releasePlaybackQueueBuilder
        self.navidromeConnection = navidromeConnection
        self.releaseDetailLoader = releaseDetailLoader
        self.releaseCoverLoader = releaseCoverLoader
    }

    func playIndexedTrack(
        release: MBRelease,
        releaseTrackID: String?,
        recordingID: String?,
        artworkData: @escaping (String) -> Data?
    ) {
        let selection = ReleasePlaybackSelection(
            releaseTrackID: releaseTrackID, recordingID: recordingID
        )
        startNativePlayback(release, selection: selection, artworkData: artworkData)
    }

    private func completePlaybackArtwork(for queue: ReleasePlaybackQueue, releaseID: String, artworkData: (String) -> Data?) {
        guard queue.items[queue.selectedIndex].track.artworkData == nil else { return }
        if let data = artworkData(releaseID) {
            playbackController.updateArtwork(data, forReleaseID: releaseID)
        } else {
            // The playing release can outlive its browsing selection.
            Task(priority: .utility) { [weak self] in
                await self?.preloadPlaybackArtwork(from: queue)
            }
        }
    }

    func playSelectedRelease(_ release: MBRelease, artworkData: @escaping (String) -> Data?) {
        startNativePlayback(release, selection: nil, artworkData: artworkData)
    }

    private func startNativePlayback(
        _ release: MBRelease, selection: ReleasePlaybackSelection?, artworkData: @escaping (String) -> Data?
    ) {
        let source = libraryManager.source
        let request = playbackController.beginQueueRequest()
        Task {
            guard await playbackController.prepareForQueueReplacement(request) else { return }
            if selection == nil {
                await libraryManager.prepareTrackAvailability(forRelease: release.id, from: source)
            }
            guard let playableSelection = selection ?? releasePlaybackQueueBuilder.firstPlayableSelection(
                in: release, source: source
            ), let queue = await releasePlaybackQueueBuilder.buildQueue(
                for: release, selection: playableSelection, source: source, artworkData: artworkData(release.id)
            ) else {
                playbackController.abandonQueueRequest(request)
                return
            }
            guard await playbackController.replaceQueue(
                with: queue.items, startingAt: queue.selectedIndex, request: request
            ) else { return }
            completePlaybackArtwork(for: queue, releaseID: release.id, artworkData: artworkData)
            await playbackController.play()
        }
    }

    func playCarPlayRelease(_ releaseID: String, isSessionCurrent: () -> Bool) async -> Bool {
        guard isSessionCurrent(), MBIdentifiers.isMBID(releaseID),
              libraryManager.containsRelease(releaseID) else { return false }
        let source = libraryManager.source
        let activation = navidromeConnection.connectionActivationRevision
        func isCurrentAlbumRequest() -> Bool {
            isSessionCurrent() && libraryManager.source == source
                && (source != .navidrome || navidromeConnection.connectionActivationRevision == activation)
        }
        let request = playbackController.beginQueueRequest()
        var shouldAbandon = true
        defer {
            if shouldAbandon { playbackController.abandonQueueRequest(request) }
        }
        guard await playbackController.prepareForQueueReplacement(request),
              isCurrentAlbumRequest() else { return false }
        do {
            let release = try await releaseDetailLoader(releaseID)
            guard isCurrentAlbumRequest(),
                  release.id.caseInsensitiveCompare(releaseID) == .orderedSame else { return false }
            await libraryManager.prepareTrackAvailability(forRelease: releaseID, from: source)
            guard isCurrentAlbumRequest(),
                  let selection = releasePlaybackQueueBuilder.firstPlayableSelection(in: release, source: source),
                  let queue = await releasePlaybackQueueBuilder.buildQueue(
                    for: release, selection: selection, source: source
                  ),
                  isCurrentAlbumRequest() else { return false }
            guard await playbackController.replaceQueue(
                with: queue.items, startingAt: queue.selectedIndex, request: request
            ), isCurrentAlbumRequest() else { return false }
            await playbackController.play()
            shouldAbandon = !isCurrentAlbumRequest()
            guard !shouldAbandon, playbackController.status.isPlaying else { return false }
            Task(priority: .utility) { [weak self] in
                await self?.preloadPlaybackArtwork(from: queue)
            }
            return true
        } catch {
            return false
        }
    }

    func preloadPlaybackArtwork(from queue: ReleasePlaybackQueue) async {
        guard queue.items.indices.contains(queue.selectedIndex) else { return }
        let track = queue.items[queue.selectedIndex].track
        guard let releaseID = track.releaseID, !releaseID.isEmpty,
              playbackController.currentItem?.track.releaseID == releaseID,
              playbackController.currentItem?.track.artworkData == nil else { return }
        let cover = await releaseCoverLoader(releaseID)
        guard !Task.isCancelled, let data = Self.imageData(for: cover) else { return }
        playbackController.updateArtwork(data, forReleaseID: releaseID)
    }

    static func imageData(for image: PlatformImage?) -> Data? {
        #if canImport(UIKit)
        image?.pngData()
        #elseif canImport(AppKit)
        guard let bitmap = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        return NSBitmapImageRep(cgImage: bitmap).representation(using: .png, properties: [:])
        #else
        nil
        #endif
    }
}
