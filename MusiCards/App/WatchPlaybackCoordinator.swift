#if os(iOS)
import Combine
import Foundation
import OSLog
import WatchConnectivity

@MainActor
final class WatchPlaybackCoordinator: NSObject, WCSessionDelegate {
    nonisolated private static let logger = Logger(subsystem: "hu.hildgyorgy.musicards", category: "WatchPlayback")

    private let playback: PlaybackController
    private let details: TrackDetailStore
    private let session: WCSession
    private var observations: Set<AnyCancellable> = []
    private var lastUpdate: WatchPlaybackUpdate?
    private var publishedSnapshot: WatchPlaybackSnapshot?
    private var currentIdentity: (String?, String?, Int?) = (nil, nil, nil)
    private var currentWatchItemID = UUID()
    private var artworkSource: Data?
    private var artworkThumbnail: Data?
    private var artworkTask: Task<Void, Never>?

    init(playback: PlaybackController, details: TrackDetailStore) {
        self.playback = playback
        self.details = details
        self.session = .default
        super.init()

        Publishers.CombineLatest3(playback.$queue, playback.$currentIndex, playback.$status)
            .combineLatest(playback.$preparedDuration, playback.$preparedItemID, playback.$isRendererReconnecting)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.publish() }
            .store(in: &observations)
        playback.$position
            .throttle(for: .seconds(4), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in
                guard let self, session.activationState == .activated, session.isReachable else { return }
                publish()
            }
            .store(in: &observations)
        Publishers.CombineLatest3(details.$cache, details.$loadingIDs, details.$failedIDs)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.publish() }
            .store(in: &observations)

        session.delegate = self
        session.activate()
    }

    private func snapshot(at date: Date) -> WatchPlaybackSnapshot {
        let item = playback.currentItem
        let recordingID = item?.track.recordingID
        let watchItemID = watchID(for: item)
        updateArtwork(item?.track.artworkData)
        let data = details.data(for: recordingID)
        let detailStatus: WatchPlaybackSnapshot.DetailStatus
        if recordingID == nil {
            detailStatus = .unavailable
        } else if details.isLoading(recordingID) {
            detailStatus = .loading
        } else if details.didFail(recordingID) {
            detailStatus = .failed
        } else {
            detailStatus = data == nil ? .pending : .loaded
        }

        return WatchPlaybackSnapshot(
            track: item.map {
                .init(id: watchItemID, title: $0.track.title, artist: $0.track.artist,
                      album: $0.track.albumTitle, hasRecordingID: recordingID != nil,
                      artworkThumbnail: artworkThumbnail)
            },
            isPlaying: playback.status.isPlaying,
            isLoading: playback.status == .loading,
            hasPrevious: playback.hasPrevious,
            hasNext: playback.hasNext,
            progress: item.flatMap { progress(for: $0, watchID: watchItemID, at: date) },
            detailStatus: detailStatus,
            credits: data.map {
                .init(
                    creators: $0.creators.map { .init(role: $0.role, names: $0.artists.map(\.name)) },
                    workHierarchy: $0.workHierarchy,
                    performers: $0.performers.map { .init(role: $0.role, names: $0.artists.map(\.name)) },
                    technical: $0.technical.map { .init(role: $0.role, names: $0.names) },
                    notes: $0.notes
                )
            }
        )
    }

    private func updateArtwork(_ data: Data?) {
        guard artworkSource != data else { return }
        artworkSource = data
        artworkThumbnail = nil
        artworkTask?.cancel()
        artworkTask = nil
        guard let data else { return }
        artworkTask = Task { [weak self] in
            let thumbnail = await PlayerArtworkCache.watchThumbnail(from: data)
            guard !Task.isCancelled, let self else { return }
            artworkThumbnail = thumbnail
            artworkTask = nil
            publish()
        }
    }

    private func progress(
        for item: PlaybackQueueItem, watchID: UUID, at date: Date
    ) -> WatchPlaybackSnapshot.Progress? {
        guard let duration = playback.preparedDuration ?? item.track.duration,
              duration.isFinite, duration > 0, playback.position.isFinite else { return nil }
        let position = min(max(playback.position, 0), duration)
        let isAdvancing = playback.status.isPlaying && !playback.isRendererReconnecting
        let canSeek = playback.canSeek
        if let snapshot = lastUpdate?.snapshot, snapshot.track?.id == watchID,
           let previous = snapshot.progress, previous.duration == duration,
           previous.isAdvancing == isAdvancing, previous.canSeek == canSeek,
           abs(previous.position(at: date) - position) < (isAdvancing ? 1.5 : 0.05) {
            return previous
        }
        return .init(duration: duration, position: position, sampledAt: date,
                     isAdvancing: isAdvancing, canSeek: canSeek)
    }

    private func watchID(for item: PlaybackQueueItem?) -> UUID {
        // Local-library item IDs contain file paths. Keep those IDs on iPhone.
        let identity = (item?.id, item?.track.recordingID, playback.currentIndex)
        if currentIdentity != identity {
            currentIdentity = identity
            currentWatchItemID = UUID()
        }
        return currentWatchItemID
    }

    private func currentUpdate() -> WatchPlaybackUpdate {
        let date = Date()
        let snapshot = snapshot(at: date)
        if let lastUpdate, lastUpdate.snapshot == snapshot {
            return lastUpdate
        }
        let update = WatchPlaybackUpdate(date: date, snapshot: snapshot)
        lastUpdate = update
        return update
    }

    private func publish() {
        guard session.activationState == .activated, session.isWatchAppInstalled else { return }
        let update = currentUpdate()
        guard update.snapshot != publishedSnapshot,
              let data = try? JSONEncoder().encode(update) else { return }
        do {
            try session.updateApplicationContext([WatchPlaybackSnapshot.contextKey: data])
            publishedSnapshot = update.snapshot
        } catch {
            Self.logger.error("Watch context update failed (code \((error as NSError).code, privacy: .public))")
        }
    }

    private func handle(_ request: WatchPlaybackRequest) async {
        guard let item = playback.currentItem, request.itemID == watchID(for: item) else { return }
        if request.action == .details {
            if let recordingID = item.track.recordingID {
                details.fetchIfNeeded(recordingID: recordingID)
            }
            return
        }

        guard playback.status != .loading else { return }
        switch request.action {
        case .play:
            if !playback.status.isPlaying { await playback.play() }
        case .pause:
            await playback.pause()
        case .previous:
            await playback.selectPrevious()
        case .next:
            await playback.selectNext()
        case .seek:
            guard let position = request.position, position.isFinite, playback.canSeek,
                  let duration = playback.preparedDuration ?? item.track.duration,
                  duration.isFinite, duration > 0 else { return }
            await playback.seek(to: min(max(position, 0), duration))
            // Return the confirmed position even for a seek too small to correct normal clock drift.
            lastUpdate = nil
        case .refresh, .details:
            break
        }
    }

    nonisolated func session(
        _ session: WCSession, didReceiveMessageData data: Data, replyHandler: @escaping (Data) -> Void
    ) {
        // WatchConnectivity provides a callback that can be called asynchronously.
        nonisolated(unsafe) let reply = replyHandler
        Task { @MainActor in
            if let request = try? JSONDecoder().decode(WatchPlaybackRequest.self, from: data) {
                await handle(request)
            }
            publish()
            reply((try? JSONEncoder().encode(currentUpdate())) ?? Data())
        }
    }

    nonisolated func session(
        _ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?
    ) {
        if let error {
            Self.logger.error("Watch session activation failed (code \((error as NSError).code, privacy: .public))")
        }
        Task { @MainActor in
            publishedSnapshot = nil
            publish()
        }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in
            publishedSnapshot = nil
            publish()
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in publish() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }
}
#endif
