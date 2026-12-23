//
//  PlaybackController.swift
//  MusiCards
//

import Combine
import Foundation
#if os(iOS)
import AVFAudio
#endif

struct PlaybackQueueRequest: Equatable, Sendable {
    fileprivate let generation: UInt64
}

@MainActor
final class TrackListPlayback: ObservableObject {
    struct State: Equatable {
        let releaseID: String?
        let releaseTrackID: String?
        let recordingID: String?
        let isPlaying: Bool

        init(track: PlaybackTrack? = nil, isPlaying: Bool = false) {
            releaseID = track?.releaseID
            releaseTrackID = track?.releaseTrackID
            recordingID = track?.recordingID
            self.isPlaying = isPlaying
        }
    }

    @Published fileprivate(set) var state = State()
}

@MainActor
final class PlaybackController: ObservableObject {
    @Published private(set) var queue: [PlaybackQueueItem] = []
    @Published private(set) var currentIndex: Int?
    @Published private(set) var status: PlaybackStatus = .idle
    @Published private(set) var position: TimeInterval = 0
    @Published private(set) var preparedDuration: TimeInterval?
    @Published private(set) var preparedItemID: PlaybackQueueItem.ID?
    @Published private(set) var preparedAudioFormat: PlaybackAudioFormat?
    @Published private(set) var outputRoute = AudioOutputRouteInspector.current()
    @Published private(set) var externalOutputDisplayName: String?
    @Published private(set) var outputVolumeState: PlaybackVolumeState?
    @Published private(set) var outputVolumeErrorMessage: String?
    @Published private(set) var isRendererReconnecting = false
    @Published private(set) var rendererPlaybackNotice: String?
    @Published private(set) var signalLevels: PlaybackSignalLevels?

    let trackListPlayback = TrackListPlayback()
    private var trackListPlaybackObservation: AnyCancellable?

    var rendererQueueResolver: ((String) async throws -> ReleasePlaybackQueue)?
    var rendererPlaybackAdopted: ((ReleasePlaybackQueue) -> Void)?
    private(set) var rendererFollowTask: Task<Void, Never>?
    private var pendingRendererSongID: String?
    private var rendererFollowSequence: UInt64 = 0
    private var rendererFollowRetryAfter = Date.distantPast

    private let engine: PlaybackEngine
    private let assetResolver: (any PlaybackAssetResolving)?
    private var pendingOutputResumePosition: TimeInterval?
    private var needsNavidromePreparation = false
    private var playbackGeneration: UInt64 = 0
    private var outputVolumeGeneration: UInt64 = 0
    private var signalMeterObservers: Set<UUID> = []

    /// A lease per visible view avoids one closing window disabling another.
    func setSignalMeteringActive(_ active: Bool, observerID: UUID) {
        let wasActive = !signalMeterObservers.isEmpty
        if active { signalMeterObservers.insert(observerID) }
        else { signalMeterObservers.remove(observerID) }
        let isActive = !signalMeterObservers.isEmpty
        if wasActive != isActive {
            engine.setSignalMeteringEnabled(isActive)
            if !isActive { signalLevels = nil }
        }
    }
    private var outputRouteObservation: AnyCancellable?
    #if os(macOS)
    private var macOutputRouteObserver: MacOutputRouteObserver?
    #endif

    init(
        engine: PlaybackEngine,
        assetResolver: (any PlaybackAssetResolving)? = nil
    ) {
        self.engine = engine
        self.assetResolver = assetResolver
        trackListPlaybackObservation = Publishers.CombineLatest3($queue, $currentIndex, $status)
            .map { queue, index, status in
                TrackListPlayback.State(track: Self.item(in: queue, at: index)?.track, isPlaying: status.isPlaying)
            }
            .removeDuplicates()
            .sink { [trackListPlayback] state in
                trackListPlayback.state = state
            }
        engine.eventHandler = { [weak self] event in
            self?.handle(event)
        }
        #if os(iOS)
        outputRouteObservation = NotificationCenter.default.publisher(
            for: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance()
        ).sink { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshOutputRoute()
            }
        }
        #elseif os(macOS)
        macOutputRouteObserver = MacOutputRouteObserver { [weak self] in
            self?.refreshOutputRoute()
        }
        if macOutputRouteObserver?.hasSystemListener == false {
            // Retain the previous fallback only when Core Audio cannot install
            // its default-device notification.
            outputRouteObservation = Timer.publish(
                every: 2,
                on: .main,
                in: .common
            ).autoconnect().sink { [weak self] _ in
                self?.refreshOutputRoute()
            }
        }
        #endif
    }

    var currentItem: PlaybackQueueItem? {
        Self.item(in: queue, at: currentIndex)
    }

    private static func item(in queue: [PlaybackQueueItem], at index: Int?) -> PlaybackQueueItem? {
        guard let index, queue.indices.contains(index) else { return nil }
        return queue[index]
    }

    var canAdoptRendererPlayback: Bool {
        switch status {
        case .idle:
            queue.isEmpty
        case .stopped, .failed:
            true
        case .loading, .ready, .playing, .paused:
            false
        }
    }

    var outputDisplayName: String {
        externalOutputDisplayName ?? outputRoute.detailDisplayName
    }

    var outputSampleRateText: String? {
        externalOutputDisplayName == nil ? outputRoute.sampleRateText : nil
    }

    var canControlOutputVolume: Bool {
        (engine as? any PlaybackVolumeControlling)?.canControlVolume == true
    }

    var hasPrevious: Bool {
        guard let currentIndex else { return false }
        return currentIndex > queue.startIndex
    }

    var hasNext: Bool {
        guard let currentIndex else { return false }
        return currentIndex < queue.index(before: queue.endIndex)
    }

    var canSeek: Bool {
        guard let preparedItemID, preparedItemID == currentItem?.id else { return false }
        switch status {
        case .ready, .playing, .paused:
            return engine.canSeek
        case .idle, .loading, .stopped, .failed:
            return false
        }
    }

    func beginQueueRequest() -> PlaybackQueueRequest {
        let generation = advancePlaybackGeneration()
        pendingOutputResumePosition = nil
        status = .loading
        return PlaybackQueueRequest(generation: generation)
    }

    @discardableResult
    func prepareForQueueReplacement(
        _ request: PlaybackQueueRequest
    ) async -> Bool {
        guard isCurrent(request) else { return false }
        preparedItemID = nil
        await engine.stop()
        guard isCurrent(request) else { return false }
        position = 0
        preparedDuration = nil
        preparedAudioFormat = nil
        return true
    }

    func abandonQueueRequest(_ request: PlaybackQueueRequest) {
        guard isCurrent(request) else { return }
        preparedItemID = nil
        status = queue.isEmpty ? .idle : .stopped
    }

    @discardableResult
    func replaceQueue(
        with items: [PlaybackQueueItem],
        startingAt requestedIndex: Int = 0,
        request: PlaybackQueueRequest? = nil
    ) async -> Bool {
        let generation: UInt64
        if let request {
            guard isCurrent(request) else { return false }
            generation = request.generation
        } else {
            generation = advancePlaybackGeneration()
        }

        preparedItemID = nil
        await engine.stop()
        guard generation == playbackGeneration, !Task.isCancelled else { return false }

        queue = items
        pendingOutputResumePosition = nil
        position = 0
        preparedDuration = nil
        preparedAudioFormat = nil

        guard !items.isEmpty else {
            currentIndex = nil
            status = .idle
            return true
        }

        currentIndex = min(max(requestedIndex, 0), items.count - 1)
        status = .idle
        return true
    }

    func play() async {
        guard status != .loading, let currentItem else { return }
        cancelRendererFollowLookup()
        if needsNavidromePreparation {
            needsNavidromePreparation = false
            if currentItem.source.isNavidrome {
                preparedItemID = nil
                pendingOutputResumePosition = position > 0 ? position : nil
            }
        }
        let generation = playbackGeneration
        let itemID = currentItem.id

        do {
            if preparedItemID != itemID {
                status = .loading
                if pendingOutputResumePosition == nil {
                    position = 0
                }
                preparedDuration = currentItem.track.duration
                preparedAudioFormat = nil
                let resolvedItem = try await resolvedItem(currentItem)
                guard isCurrent(generation: generation, itemID: itemID),
                      !Task.isCancelled else {
                    return
                }
                try await engine.prepare(resolvedItem)
                guard isCurrent(generation: generation, itemID: itemID) else { return }
                guard !Task.isCancelled else {
                    await engine.stop()
                    return
                }
                preparedItemID = itemID
                status = .ready
            }

            try await engine.play()
            guard isCurrent(generation: generation, itemID: itemID) else { return }
            guard !Task.isCancelled else {
                await engine.stop()
                return
            }
            if let resumePosition = pendingOutputResumePosition {
                pendingOutputResumePosition = nil
                if engine.canSeek, resumePosition > 0 {
                    do {
                        try await engine.seek(to: resumePosition)
                    } catch {
                        guard isCurrent(generation: generation, itemID: itemID) else { return }
                        await engine.stop()
                        throw error
                    }
                    guard isCurrent(generation: generation, itemID: itemID) else { return }
                    guard !Task.isCancelled else {
                        await engine.stop()
                        return
                    }
                    position = resumePosition
                } else {
                    position = 0
                }
            }
            status = .playing
        } catch {
            guard isCurrent(generation: generation, itemID: itemID),
                  !(error is CancellationError) else {
                return
            }
            fail(with: error)
        }
    }

    func pause() async {
        cancelRendererFollowLookup()
        guard status.isPlaying else { return }
        await engine.pause()
        status = .paused
        silenceSignalMeter()
    }

    func withSystemAudioPausedForMicrophone<Result>(
        _ capture: () async throws -> Result
    ) async rethrows -> Result {
        engine.setMicrophoneCaptureActive(true)
        defer { engine.setMicrophoneCaptureActive(false) }
        if engine.isSystemAudioActive, status.isPlaying {
            await pause()
        }
        return try await capture()
    }

    /// A new endpoint must be used on the next explicit Play, without
    /// interrupting buffered system audio or starting another output now.
    func navidromeEndpointDidChange() {
        if let currentItem, currentItem.source.isNavidrome {
            needsNavidromePreparation = true
        }
    }

    func togglePlayback() async {
        guard status != .loading else { return }
        if status.isPlaying {
            await pause()
        } else {
            await play()
        }
    }

    func stop() async {
        _ = advancePlaybackGeneration()
        preparedItemID = nil
        pendingOutputResumePosition = nil
        position = 0
        preparedAudioFormat = nil
        status = queue.isEmpty ? .idle : .stopped
        await engine.stop()
        engine.restoreOutputConfiguration()
    }

    func restoreOutputConfiguration() {
        engine.restoreOutputConfiguration()
    }

    func setExternalOutputDisplayName(_ name: String?) {
        externalOutputDisplayName = name
        signalLevels = nil
        if name == nil {
            isRendererReconnecting = false
            rendererPlaybackNotice = nil
            outputVolumeState = nil
            outputVolumeErrorMessage = nil
        }
    }

    func refreshOutputVolume() async {
        guard let controller = engine as? any PlaybackVolumeControlling,
              controller.canControlVolume else {
            outputVolumeState = nil
            outputVolumeErrorMessage = nil
            return
        }
        do {
            outputVolumeState = try await controller.outputVolumeState()
            outputVolumeErrorMessage = nil
        } catch {
            outputVolumeErrorMessage = error.localizedDescription
        }
    }

    func setOutputVolume(_ level: Double) async {
        guard let controller = engine as? any PlaybackVolumeControlling else {
            return
        }
        outputVolumeGeneration &+= 1
        let generation = outputVolumeGeneration
        let clampedLevel = min(max(level, 0), 1)
        outputVolumeState = PlaybackVolumeState(
            level: clampedLevel,
            isMuted: outputVolumeState?.isMuted ?? false
        )
        do {
            let confirmedState = try await controller.setOutputVolume(
                clampedLevel
            )
            guard generation == outputVolumeGeneration else { return }
            if let confirmedState {
                outputVolumeState = confirmedState
            }
            outputVolumeErrorMessage = nil
        } catch {
            guard generation == outputVolumeGeneration,
                  !(error is CancellationError) else { return }
            outputVolumeErrorMessage = error.localizedDescription
        }
    }

    func setOutputMuted(_ isMuted: Bool) async {
        guard let controller = engine as? any PlaybackVolumeControlling else {
            return
        }
        outputVolumeGeneration &+= 1
        let generation = outputVolumeGeneration
        do {
            let state = try await controller.setOutputMuted(isMuted)
            guard generation == outputVolumeGeneration else { return }
            outputVolumeState = state
            outputVolumeErrorMessage = nil
        } catch {
            guard generation == outputVolumeGeneration,
                  !(error is CancellationError) else { return }
            outputVolumeErrorMessage = error.localizedDescription
        }
    }

    /// Stops the previous route and prepares the current item again on the
    /// newly committed output. A playing queue continues automatically;
    /// paused and stopped queues wait for the next explicit Play command.
    func outputSelectionDidChange() async {
        let shouldResume = status.isPlaying
        let previousPosition = position
        let generation = advancePlaybackGeneration()
        preparedItemID = nil
        await engine.stop()
        guard generation == playbackGeneration else { return }

        pendingOutputResumePosition = previousPosition > 0
            ? previousPosition : nil
        position = previousPosition
        preparedAudioFormat = nil
        status = queue.isEmpty ? .idle : .stopped

        await refreshOutputVolume()
        guard generation == playbackGeneration else { return }

        if shouldResume {
            await play()
        }
    }

    func rendererSnapshot() async throws -> AVTransportSnapshot? {
        guard let renderer = engine as? any RendererPlaybackSessionControlling
        else { return nil }
        return try await renderer.rendererSnapshot()
    }

    func adoptRendererPlayback(
        queue newQueue: ReleasePlaybackQueue,
        snapshot: AVTransportSnapshot
    ) async throws {
        guard let renderer = engine as? any RendererPlaybackSessionControlling,
              newQueue.items.indices.contains(newQueue.selectedIndex) else {
            return
        }
        let generation = advancePlaybackGeneration()
        pendingOutputResumePosition = nil
        preparedItemID = nil
        queue = newQueue.items
        currentIndex = newQueue.selectedIndex
        let item = newQueue.items[newQueue.selectedIndex]
        position = snapshot.position.relativeTime ?? 0
        preparedDuration = snapshot.position.duration ?? item.track.duration
        preparedAudioFormat = item.track.audioFormat
        status = .ready
        do {
            let resolved = try await resolvedItem(item)
            guard generation == playbackGeneration, !Task.isCancelled else { throw CancellationError() }
            try await renderer.adoptRendererSession(
                item: resolved,
                snapshot: snapshot
            )
            guard generation == playbackGeneration, !Task.isCancelled else { throw CancellationError() }
            preparedItemID = item.id
        } catch {
            guard generation == playbackGeneration else { throw error }
            queue = []
            currentIndex = nil
            preparedItemID = nil
            position = 0
            preparedDuration = nil
            preparedAudioFormat = nil
            status = .idle
            throw error
        }
    }

    /// Catalog lookup can be slow. Deduplicate observations and recheck transport
    /// before adopting; explicit Play/source/output changes always win the race.
    func followRendererPlaybackIfAvailable(_ snapshot: AVTransportSnapshot) {
        guard status != .loading,
              snapshot.transport.state.isActive,
              let resolve = rendererQueueResolver,
              let songID = UPnPPlaybackEngine.navidromeSongID(in: snapshot.position.trackURI),
              pendingRendererSongID != songID,
              Date() >= rendererFollowRetryAfter else { return }
        cancelRendererFollowLookup()
        rendererFollowSequence &+= 1
        let sequence = rendererFollowSequence
        let generation = playbackGeneration
        pendingRendererSongID = songID
        rendererFollowTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.rendererFollowSequence == sequence {
                    self.pendingRendererSongID = nil
                    self.rendererFollowTask = nil
                }
            }
            do {
                let queue = try await resolve(songID)
                guard generation == self.playbackGeneration, !Task.isCancelled else { return }
                guard let latest = try await self.rendererSnapshot(),
                      latest.position.trackURI?.host == snapshot.position.trackURI?.host,
                      latest.position.trackURI?.port == snapshot.position.trackURI?.port,
                      UPnPPlaybackEngine.navidromeSongID(in: latest.position.trackURI) == songID,
                      latest.transport.state.isActive,
                      generation == self.playbackGeneration, !Task.isCancelled else { return }
                // Adoption advances the generation, which cancels pending lookups.
                self.rendererFollowTask = nil
                self.pendingRendererSongID = nil
                try await self.adoptRendererPlayback(queue: queue, snapshot: latest)
                self.rendererPlaybackAdopted?(queue)
            } catch {
                guard generation == self.playbackGeneration, !Task.isCancelled else { return }
                self.rendererFollowRetryAfter = Date().addingTimeInterval(3)
            }
        }
    }

    /// Artwork is display metadata: never replace the queue or touch transport.
    /// A late response for an album we have left must not update another session.
    func updateArtwork(_ data: Data, forReleaseID releaseID: String) {
        guard currentItem?.track.releaseID == releaseID else { return }
        let updated = queue.map { item in
            item.track.releaseID == releaseID && item.track.artworkData == nil
                ? item.replacingArtwork(data) : item
        }
        if updated != queue { queue = updated }
    }

    /// Preserve the queue's MB release boundary, even if future queues contain
    /// multiple albums. Resolve sources without changing logical playback.
    func resolvedReleaseQueueForRenderer() async throws -> ReleasePlaybackQueue? {
        guard let index = currentIndex, let releaseID = currentItem?.track.releaseID else { return nil }
        let generation = playbackGeneration
        var lower = index
        var upper = index + 1
        while lower > 0 && queue[lower - 1].track.releaseID == releaseID { lower -= 1 }
        while upper < queue.count && queue[upper].track.releaseID == releaseID { upper += 1 }
        guard upper - lower <= 1_000 else { throw RendererPlaylistError.tooLarge }
        let items = Array(queue[lower..<upper])
        var resolved: [PlaybackQueueItem] = []
        for item in items {
            resolved.append(try await resolvedItem(item))
            guard generation == playbackGeneration, currentIndex == index, !Task.isCancelled else { throw CancellationError() }
        }
        return ReleasePlaybackQueue(items: resolved, selectedIndex: index - lower)
    }

    func resolvedNextItemForRenderer() async throws -> PlaybackQueueItem? {
        guard let currentIndex else { return nil }
        let nextIndex = currentIndex + 1
        guard queue.indices.contains(nextIndex) else { return nil }
        return try await resolvedItem(queue[nextIndex])
    }

    func seek(by offset: TimeInterval, for itemID: PlaybackQueueItem.ID) async {
        guard let item = currentItem, item.id == itemID,
              (preparedDuration ?? item.track.duration) != nil else { return }
        await seek(to: position + offset)
    }

    func seek(to requestedPosition: TimeInterval) async {
        guard let currentItem, requestedPosition.isFinite, canSeek else { return }
        let generation = playbackGeneration
        let itemID = currentItem.id
        let upperBound = preparedDuration ?? currentItem.track.duration
        let position = min(max(requestedPosition, 0), upperBound ?? requestedPosition)

        do {
            try await engine.seek(to: position)
            guard isCurrent(generation: generation, itemID: itemID) else { return }
            self.position = position
        } catch is CancellationError {
            return
        } catch {
            guard isCurrent(generation: generation, itemID: itemID) else { return }
            preparedItemID = nil
            preparedAudioFormat = nil
            fail(with: error)
        }
    }

    func selectItem(at index: Int, autoplay: Bool = false) async {
        guard queue.indices.contains(index) else { return }
        let generation = advancePlaybackGeneration()

        preparedItemID = nil
        await engine.stop()
        guard generation == playbackGeneration else { return }
        currentIndex = index
        pendingOutputResumePosition = nil
        position = 0
        preparedDuration = queue[index].track.duration
        preparedAudioFormat = nil
        status = .idle

        if autoplay {
            await play()
        }
    }

    func selectNext(autoplay: Bool? = nil) async {
        guard hasNext, let currentIndex else { return }
        let shouldAutoplay = autoplay ?? status.isPlaying
        await selectItem(at: currentIndex + 1, autoplay: shouldAutoplay)
    }

    func selectPrevious(autoplay: Bool? = nil) async {
        guard hasPrevious, let currentIndex else { return }
        let shouldAutoplay = autoplay ?? status.isPlaying
        await selectItem(at: currentIndex - 1, autoplay: shouldAutoplay)
    }

    private func handle(_ event: PlaybackEngineEvent) {
        switch event {
        case .prepared(let duration, let audioFormat):
            signalLevels = nil
            refreshOutputRoute()
            preparedDuration = duration ?? currentItem?.track.duration
            preparedAudioFormat = audioFormat
        case .started:
            refreshOutputRoute()
            status = .playing
        case .paused:
            status = .paused
            silenceSignalMeter()
        case .signalLevelsChanged(let levels):
            guard !signalMeterObservers.isEmpty, externalOutputDisplayName == nil else { return }
            let previous = levels == .silence ? .silence : (signalLevels ?? .silence)
            // Fast attack, gentle fall. No extra UI timer: use existing 10 Hz
            // playback updates, with a short interpolation in the meter view.
            signalLevels = PlaybackSignalLevels(
                left: max(levels.left, previous.left * 0.65),
                right: max(levels.right, previous.right * 0.65),
                spectrumLeft: levels.spectrumLeft.enumerated().map { index, value in
                    max(value, previous.spectrumLeft.indices.contains(index) ? previous.spectrumLeft[index] * 0.72 : 0)
                },
                spectrumRight: levels.spectrumRight.enumerated().map { index, value in
                    max(value, previous.spectrumRight.indices.contains(index) ? previous.spectrumRight[index] * 0.72 : 0)
                }
            )
        case .positionChanged(let position):
            self.position = max(position, 0)
        case let .advancedToNext(itemID, duration, audioFormat, position):
            guard let currentIndex else { return }
            let nextIndex = currentIndex + 1
            guard queue.indices.contains(nextIndex),
                  queue[nextIndex].id == itemID else { return }
            self.currentIndex = nextIndex
            preparedItemID = itemID
            preparedDuration = duration ?? queue[nextIndex].track.duration
            preparedAudioFormat = audioFormat
            self.position = max(position, 0)
            status = .playing
        case let .rendererTrackChanged(itemID, duration, audioFormat, position, isPlaying):
            guard status != .loading else { return }
            guard let index = queue.firstIndex(where: { $0.id == itemID }) else { return }
            currentIndex = index
            preparedItemID = itemID
            preparedDuration = duration ?? queue[index].track.duration
            preparedAudioFormat = audioFormat
            self.position = max(0, position)
            status = isPlaying ? .playing : .paused
        case .rendererSessionChanged(let snapshot):
            if preparedItemID != nil { preparedItemID = nil }
            followRendererPlaybackIfAvailable(snapshot)
        case .rendererPlaylistStopped:
            guard status != .loading else { return }
            // A renderer-owned list must never trigger the app's fallback Next.
            preparedItemID = nil
            status = .stopped
        case .rendererPlaybackNotice(let notice):
            rendererPlaybackNotice = notice
        case .rendererConnectionChanged(let isReconnecting):
            isRendererReconnecting = isReconnecting
        case let .rendererPlaybackStateConfirmed(itemID, isPlaying):
            guard status != .loading else { return }
            guard currentItem?.id == itemID else { return }
            preparedItemID = itemID
            status = isPlaying ? .playing : .paused
        case .volumeChanged(let state):
            outputVolumeState = state
            outputVolumeErrorMessage = nil
        case .outputConfigurationChanged:
            refreshOutputRoute()
        case .finished:
            preparedItemID = nil
            silenceSignalMeter()
            Task {
                if hasNext {
                    await selectNext(autoplay: true)
                } else {
                    await stop()
                }
            }
        case .failed(let failure):
            silenceSignalMeter()
            preparedItemID = nil
            preparedAudioFormat = nil
            status = .failed(failure)
        }
    }

    private func refreshOutputRoute() {
        let currentRoute = AudioOutputRouteInspector.current()
        if outputRoute != currentRoute {
            outputRoute = currentRoute
        }
    }

    private func fail(with error: Error) {
        silenceSignalMeter()
        status = .failed(PlaybackFailure(error))
    }

    private func silenceSignalMeter() {
        if signalLevels != nil { signalLevels = .silence }
    }

    private func resolvedItem(
        _ item: PlaybackQueueItem
    ) async throws -> PlaybackQueueItem {
        switch item.source {
        case .localFile, .remoteAudio:
            return item
        case .libraryAsset(let reference):
            guard let assetResolver else {
                throw PlaybackAssetResolutionError.providerUnavailable(
                    reference.source
                )
            }
            let source = try await assetResolver.resolvePlaybackAsset(reference)
            switch source {
            case .localFile, .remoteAudio:
                return item.replacingSource(source)
            case .libraryAsset:
                throw PlaybackAssetResolutionError.assetUnavailable
            }
        }
    }

    private func cancelRendererFollowLookup() {
        rendererFollowSequence &+= 1
        rendererFollowTask?.cancel()
        rendererFollowTask = nil
        pendingRendererSongID = nil
    }

    @discardableResult
    private func advancePlaybackGeneration() -> UInt64 {
        cancelRendererFollowLookup()
        rendererFollowRetryAfter = .distantPast
        signalLevels = nil
        isRendererReconnecting = false
        rendererPlaybackNotice = nil
        playbackGeneration &+= 1
        return playbackGeneration
    }

    private func isCurrent(_ request: PlaybackQueueRequest) -> Bool {
        request.generation == playbackGeneration
    }

    private func isCurrent(
        generation: UInt64,
        itemID: PlaybackQueueItem.ID
    ) -> Bool {
        generation == playbackGeneration && currentItem?.id == itemID
    }
}
