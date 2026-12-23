import Foundation
import OSLog

@MainActor
protocol RendererPlaybackSessionControlling: AnyObject {
    func rendererSnapshot() async throws -> AVTransportSnapshot?
    func adoptRendererSession(
        item: PlaybackQueueItem,
        snapshot: AVTransportSnapshot
    ) async throws
}

enum UPnPPlaybackError: LocalizedError {
    case rendererUnavailable(String)
    case navidromeOnly
    case missingNavidromeConnection
    case rendererSessionMismatch

    var errorDescription: String? {
        switch self {
        case .rendererUnavailable(let name):
            "The selected network renderer, \(name), is not available. Open OUTPUT and search for it again."
        case .navidromeOnly:
            "Network renderer playback currently supports Navidrome tracks only."
        case .missingNavidromeConnection:
            "Connect the Navidrome library before using a network renderer."
        case .rendererSessionMismatch:
            "The renderer changed tracks before MusiCards could adopt its session."
        }
    }
}

@MainActor
final class NavidromeRendererStreamURLProvider {
    private let connection: any NavidromeCatalogConnectionProviding

    init(connection: any NavidromeCatalogConnectionProviding) {
        self.connection = connection
    }

    func streamURL(for asset: RemotePlaybackAsset) throws -> URL {
        guard asset.source == .navidrome else {
            throw UPnPPlaybackError.navidromeOnly
        }
        let credentials: NavidromeCatalogCredentials
        do {
            credentials = try connection.rendererCredentials()
        } catch let error as NavidromeConnectionStoreError {
            throw error
        } catch {
            throw UPnPPlaybackError.missingNavidromeConnection
        }
        let salt = try OpenSubsonicAuthentication.makeSalt()
        return try OpenSubsonicRequestBuilder().rendererStreamURL(
            profile: credentials.profile,
            password: credentials.password,
            salt: salt,
            songID: asset.providerItemID
        )
    }
}

@MainActor
final class UPnPPlaybackEngine: PlaybackEngine {
    private struct StreamItem {
        let item: PlaybackQueueItem
        let url: URL
    }

    private struct RendererPlaylist {
        var entries: [StreamItem]
        var trackOffset: Int
    }

    private enum QueueAuthority {
        case controller
        case rendererPlaylist(RendererPlaylist)
        case passive

        var mayFeedNext: Bool {
            if case .controller = self { return true }
            return false
        }

        var isPlaylist: Bool {
            if case .rendererPlaylist = self { return true }
            return false
        }
    }

    private struct Session {
        var current: StreamItem?
        var stagedNext: StreamItem?
        var authority: QueueAuthority = .controller
        // These are orthogonal to queue authority: observation can continue
        // through Pause/Stop, while Play verification and EOS tracking vary.
        var observesExternalChanges = false
        var needsPlayVerification = false
        var hasObservedPlaying = false
    }

    typealias ClientFactory = @Sendable (UPnPServiceDescriptor)
        -> any AVTransportControlling
    typealias VolumeClientFactory = @Sendable (UPnPServiceDescriptor)
        -> any RenderingControlControlling

    var eventHandler: ((PlaybackEngineEvent) -> Void)?
    var isSystemAudioActive: Bool { false }
    var canSeek: Bool {
        session.current != nil && renderer?.capabilities.supportsSeek == true
    }

    private static let logger = Logger(subsystem: "hu.hildgyorgy.musicards", category: "UPnPPlayback")
    private let pollInterval: Duration
    private let streamURLProvider: NavidromeRendererStreamURLProvider
    private let clientFactory: ClientFactory
    private let volumeClientFactory: VolumeClientFactory
    private var renderer: UPnPRendererDescriptor?
    private var client: (any AVTransportControlling)?
    private var volumeClient: (any RenderingControlControlling)?
    private var session = Session()
    private(set) var pollTask: Task<Void, Never>?
    private var consecutivePollFailures = 0
    private var volumePollCounter = 0
    private var lastPlayingPosition: TimeInterval?
    private var lastPlayingDuration: TimeInterval?
    private var pollGeneration: UInt64 = 0
    private var playlistServer: (any RendererPlaylistServing)?
    private let playlistServerFactory: @Sendable () -> any RendererPlaylistServing

    var releaseQueueProvider: (() async throws -> ReleasePlaybackQueue?)?
    var nextItemProvider: (() async throws -> PlaybackQueueItem?)?

    init(
        streamURLProvider: NavidromeRendererStreamURLProvider,
        clientFactory: @escaping ClientFactory = { service in
            AVTransportClient(service: service)
        },
        volumeClientFactory: @escaping VolumeClientFactory = { service in
            RenderingControlClient(service: service)
        },
        pollInterval: Duration = .seconds(1),
        playlistServerFactory: @escaping @Sendable () -> any RendererPlaylistServing = { RendererPlaylistHTTPServer() }
    ) {
        self.playlistServerFactory = playlistServerFactory
        self.pollInterval = pollInterval
        self.streamURLProvider = streamURLProvider
        self.clientFactory = clientFactory
        self.volumeClientFactory = volumeClientFactory
    }

    deinit {
        pollTask?.cancel()
        if let server = playlistServer { Task { _ = await server.finish() } }
    }

    /// Observation never changes transport; keep it alive through Pause/Stop.
    func beginObservingRenderer() {
        session.observesExternalChanges = true
        if pollTask == nil { startPolling() }
    }

    func endObservingRenderer() {
        session.observesExternalChanges = false
        pollGeneration &+= 1
        pollTask?.cancel()
        pollTask = nil
    }

    func configure(renderer: UPnPRendererDescriptor) {
        guard self.renderer != renderer else { return }
        if self.renderer?.id == renderer.id {
            // SSDP identity is stable, but a renderer can change its IP/port.
            // Refresh the clients without discarding an adopted/playing queue.
            self.renderer = renderer
            client = clientFactory(renderer.avTransport)
            volumeClient = renderer.renderingControl.map(volumeClientFactory)
            return
        }
        pollGeneration &+= 1
        if let server = playlistServer {
            playlistServer = nil
            Task { _ = await server.finish() }
        }
        pollTask?.cancel()
        pollTask = nil
        self.renderer = renderer
        client = clientFactory(renderer.avTransport)
        volumeClient = renderer.renderingControl.map(volumeClientFactory)
        session.current = nil
        if consecutivePollFailures >= 3 {
            eventHandler?(.rendererConnectionChanged(isReconnecting: false))
        }
        consecutivePollFailures = 0
        session.hasObservedPlaying = false
        volumePollCounter = 0
        session.needsPlayVerification = false
        session.stagedNext = nil
        session.authority = .controller
    }

    func prepare(_ item: PlaybackQueueItem) async throws {
        guard renderer != nil, let client else {
            throw UPnPPlaybackError.rendererUnavailable("network renderer")
        }
        guard case .remoteAudio(let asset) = item.source,
              asset.source == .navidrome else {
            throw UPnPPlaybackError.navidromeOnly
        }

        pollGeneration &+= 1
        let generation = pollGeneration
        let previousServer = playlistServer
        playlistServer = nil
        _ = await previousServer?.finish()
        try ensureCurrent(generation)
        session.authority = .controller
        session.stagedNext = nil
        if renderer?.capabilities.supportsDIDLPlaylist == true {
            eventHandler?(.rendererPlaybackNotice(nil))
        }
        lastPlayingPosition = nil
        lastPlayingDuration = nil
        pollTask?.cancel()
        pollTask = nil
        session.hasObservedPlaying = false
        if consecutivePollFailures >= 3 {
            eventHandler?(.rendererConnectionChanged(isReconnecting: false))
        }
        consecutivePollFailures = 0
        let streamURL = try streamURLProvider.streamURL(for: asset)
        if renderer?.capabilities.supportsDIDLPlaylist == true {
            do {
                if let queue = try await releaseQueueProvider?(),
                   queue.items.indices.contains(queue.selectedIndex),
                   queue.items[queue.selectedIndex].id == item.id,
                   queue.items.count - queue.selectedIndex > 1 {
                    try ensureCurrent(generation)
                    let remaining = Array(queue.items[queue.selectedIndex...])
                    try await handoffPlaylist(remaining, client: client, generation: generation)
                }
            } catch {
                if error is CancellationError { throw error }
                try ensureCurrent(generation)
                Self.logger.notice("Renderer album handoff unavailable; using controller-managed queue")
                eventHandler?(.rendererPlaybackNotice(
                    "Album handoff is unavailable on this renderer. Keep MusiCards open for continuous playback."
                ))
            }
        }
        try ensureCurrent(generation)
        if !session.authority.isPlaylist {
            let metadata = DIDLPlaylistDocument.trackMetadata(for: item, streamURL: streamURL, asset: asset)
            try await client.setTransportURI(streamURL, metadata: metadata)
            try ensureCurrent(generation)
            session.current = StreamItem(item: item, url: streamURL)
            await stageNextItemIfAvailable()
        }
        try ensureCurrent(generation)
        await publishVolumeStateIfAvailable()
        try ensureCurrent(generation)
        session.needsPlayVerification = false
        eventHandler?(
            .prepared(
                duration: item.track.duration,
                audioFormat: item.track.audioFormat
            )
        )
    }

    func play() async throws {
        guard let item = session.current?.item, let client else {
            throw UPnPPlaybackError.rendererUnavailable(
                renderer?.friendlyName ?? "network renderer"
            )
        }
        if session.needsPlayVerification {
            let previousGeneration = pollGeneration
            let position = try await client.positionInfo()
            try ensureCurrent(previousGeneration)
            if !Self.sameStream(position.trackURI, session.current?.url) {
                // Play acts on the renderer's loaded URI, which another control
                // point may have replaced since this item was prepared.
                try await prepare(item)
            }
        }
        let generation = pollGeneration
        session.needsPlayVerification = true
        do {
            try await client.play()
        } catch {
            // A renderer may reject a redundant Play, or start despite the
            // response timing out. Reconcile with the actual matching stream
            // before treating the command as failed; never resend SetURI here.
            let commandError = error
            guard !(error is CancellationError), !Task.isCancelled else { throw error }
            let snapshot = try? await client.snapshot()
            guard generation == pollGeneration, !Task.isCancelled else { throw CancellationError() }
            if snapshot?.transport.state != .playing ||
                snapshot?.transport.status?.uppercased() == "ERROR_OCCURRED" ||
                !Self.sameStream(snapshot?.position.trackURI, session.current?.url) {
                // If even verification timed out, don't claim playback started.
                // Keep observing so the UI can recover when the renderer answers.
                if snapshot == nil || (snapshot?.transport.state == .transitioning &&
                    Self.sameStream(snapshot?.position.trackURI, session.current?.url)) {
                    consecutivePollFailures = max(consecutivePollFailures, 3)
                    eventHandler?(.rendererConnectionChanged(isReconnecting: true))
                    startPolling()
                }
                throw commandError
            }
            Self.logger.notice("Play response failed; matching renderer stream confirmed playing")
        }
        guard generation == pollGeneration, !Task.isCancelled else { return }
        eventHandler?(.started)
        startPolling()
    }

    func pause() async {
        guard let client else { return }
        pollGeneration &+= 1
        pollTask?.cancel()
        pollTask = nil
        do {
            try await client.pause()
            eventHandler?(.paused)
        } catch {
            eventHandler?(.failed(PlaybackFailure(error)))
        }
        if session.observesExternalChanges { startPolling() }
    }

    func stop() async {
        pollGeneration &+= 1
        let generation = pollGeneration
        let stoppedClient = client
        let server = playlistServer
        playlistServer = nil
        session.authority = .passive
        session.stagedNext = nil
        pollTask?.cancel()
        pollTask = nil
        session.hasObservedPlaying = false
        if consecutivePollFailures >= 3 {
            eventHandler?(.rendererConnectionChanged(isReconnecting: false))
        }
        consecutivePollFailures = 0
        _ = await server?.finish()
        guard generation == pollGeneration, !Task.isCancelled else { return }
        try? await stoppedClient?.stop()
        guard generation == pollGeneration else { return }
        if session.observesExternalChanges { startPolling() }
    }

    func seek(to position: TimeInterval) async throws {
        guard let client else {
            throw UPnPPlaybackError.rendererUnavailable(
                renderer?.friendlyName ?? "network renderer"
            )
        }
        try await client.seek(to: position)
        lastPlayingPosition = position
        eventHandler?(.positionChanged(position))
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    guard let self else { return }
                    // Transient control failures must not abandon a renderer
                    // that is still fetching and playing audio independently.
                    let backoff = 1 << min(max(self.consecutivePollFailures - 2, 0), 3)
                    let interval = self.pollInterval * backoff
                    try await Task.sleep(for: interval)
                } catch {
                    return
                }
                guard !Task.isCancelled, let self else { return }
                await self.pollRenderer()
            }
        }
    }

    func pollRenderer() async {
        guard let client else { return }
        let generation = pollGeneration
        do {
            let snapshot = try await client.snapshot()
            guard generation == pollGeneration, !Task.isCancelled else { return }
            let wasReconnecting = consecutivePollFailures >= 3
            consecutivePollFailures = 0
            if wasReconnecting {
                Self.logger.notice("Renderer state polling recovered")
                eventHandler?(.rendererConnectionChanged(isReconnecting: false))
            }
            if detectForeignTakeover(snapshot) {
                await publishVolumeStateIfAvailable()
                return
            }
            if updateRendererPlaylist(snapshot) { return }
            await advanceStagedTrackIfNeeded(snapshot)
            guard generation == pollGeneration, !Task.isCancelled else { return }
            if handleUnexpectedTrack(snapshot) { return }
            confirmObservedPlayback(snapshot, wasReconnecting: wasReconnecting)
            if let position = snapshot.position.relativeTime {
                eventHandler?(.positionChanged(position))
            }
            volumePollCounter += 1
            if volumePollCounter >= 2 {
                volumePollCounter = 0
                await publishVolumeStateIfAvailable()
            }
            guard generation == pollGeneration, !Task.isCancelled else { return }
            handleStoppedTrack(snapshot)
        } catch is CancellationError {
            return
        } catch {
            guard generation == pollGeneration, !Task.isCancelled else { return }
            consecutivePollFailures += 1
            if consecutivePollFailures == 3 {
                // Connection loss is not evidence that playback stopped.
                // Keep the queue and prepared item, and recover without Play
                // or SetAVTransportURI when control responses resume.
                Self.logger.error("Renderer state polling interrupted; retrying")
                eventHandler?(.rendererConnectionChanged(isReconnecting: true))
            }
        }
    }

    private func detectForeignTakeover(_ snapshot: AVTransportSnapshot) -> Bool {
        guard session.observesExternalChanges,
              snapshot.transport.state.isActive,
              let uri = snapshot.position.trackURI,
              !Self.sameStream(uri, session.current?.url),
              !Self.sameStream(uri, session.stagedNext?.url),
              playlistEntry(for: snapshot.position) == nil else { return false }
        // Revoke our feeder before catalog resolution can suspend.
        session.authority = .passive
        session.stagedNext = nil
        session.needsPlayVerification = true
        session.hasObservedPlaying = false
        eventHandler?(.rendererSessionChanged(snapshot))
        return true
    }

    private func updateRendererPlaylist(_ snapshot: AVTransportSnapshot) -> Bool {
        guard session.authority.isPlaylist else { return false }
        let state = snapshot.transport.state
        if state.isActive, let entry = playlistEntry(for: snapshot.position) {
            if entry.item.id != session.current?.item.id {
                lastPlayingPosition = nil
                lastPlayingDuration = nil
            }
            session.current = StreamItem(item: entry.item, url: snapshot.position.trackURI ?? entry.url)
            eventHandler?(.rendererTrackChanged(
                itemID: entry.item.id, duration: snapshot.position.duration ?? entry.item.track.duration,
                audioFormat: entry.item.track.audioFormat,
                position: snapshot.position.relativeTime ?? 0, isPlaying: state != .pausedPlayback
            ))
        }
        guard state == .stopped || state == .noMediaPresent else { return false }
        // Rygel can reset TrackURI to item 1 at EOS. Never rewind or requeue.
        if session.hasObservedPlaying {
            session.hasObservedPlaying = false
            if snapshot.transport.status?.uppercased() == "ERROR_OCCURRED" {
                eventHandler?(.failed(PlaybackFailure(NativePlaybackEngineError("The renderer reported a playback error."))))
            } else {
                eventHandler?(.rendererPlaylistStopped)
            }
        }
        return true
    }

    private func advanceStagedTrackIfNeeded(_ snapshot: AVTransportSnapshot) async {
        guard !session.authority.isPlaylist, let stagedNext = session.stagedNext,
              Self.sameStream(snapshot.position.trackURI, stagedNext.url),
              !Self.sameStream(session.current?.url, stagedNext.url) else { return }
        session.current = stagedNext
        session.stagedNext = nil
        lastPlayingPosition = nil
        lastPlayingDuration = nil
        eventHandler?(.advancedToNext(
            itemID: stagedNext.item.id, duration: stagedNext.item.track.duration,
            audioFormat: stagedNext.item.track.audioFormat,
            position: snapshot.position.relativeTime ?? 0
        ))
        await stageNextItemIfAvailable()
    }

    private func handleUnexpectedTrack(_ snapshot: AVTransportSnapshot) -> Bool {
        guard let reportedURI = snapshot.position.trackURI,
              !Self.sameStream(reportedURI, session.current?.url) else { return false }
        session.needsPlayVerification = true
        if !session.observesExternalChanges {
            pollTask?.cancel()
            pollTask = nil
        }
        session.hasObservedPlaying = false
        eventHandler?(.paused)
        return true
    }

    private func confirmObservedPlayback(_ snapshot: AVTransportSnapshot, wasReconnecting: Bool) {
        let state = snapshot.transport.state
        if wasReconnecting || session.observesExternalChanges,
           let preparedItem = session.current?.item,
           Self.sameStream(snapshot.position.trackURI, session.current?.url),
           snapshot.transport.status?.uppercased() != "ERROR_OCCURRED",
           state.isActive {
            eventHandler?(.rendererPlaybackStateConfirmed(
                itemID: preparedItem.id, isPlaying: state != .pausedPlayback
            ))
        }
        if state == .playing || state == .transitioning {
            session.hasObservedPlaying = true
            if let position = snapshot.position.relativeTime, position.isFinite {
                lastPlayingPosition = position
            }
            if let duration = snapshot.position.duration, duration.isFinite, duration > 0 {
                lastPlayingDuration = duration
            }
        }
    }

    private func handleStoppedTrack(_ snapshot: AVTransportSnapshot) {
        guard session.hasObservedPlaying,
              snapshot.transport.state == .stopped || snapshot.transport.state == .noMediaPresent else { return }
        if !session.observesExternalChanges {
            pollTask?.cancel()
            pollTask = nil
        }
        session.hasObservedPlaying = false
        if session.observesExternalChanges && !session.authority.mayFeedNext {
            eventHandler?(.rendererPlaylistStopped)
            return
        }
        let duration = lastPlayingDuration ?? session.current?.item.track.duration
        let position = max(lastPlayingPosition ?? 0, snapshot.position.relativeTime ?? 0)
        if snapshot.transport.status?.uppercased() == "ERROR_OCCURRED" {
            eventHandler?(.failed(PlaybackFailure(NativePlaybackEngineError(
                "The renderer reported a playback error. Check its connection to Navidrome and try again."
            ))))
        } else if let duration, duration.isFinite, duration > 0,
                  position >= max(0, duration - min(2, duration * 0.02)) {
            eventHandler?(.finished)
        } else {
            // External Stop or mid-track failure must not consume the queue.
            eventHandler?(.paused)
        }
    }

    private func publishVolumeStateIfAvailable() async {
        guard let volumeClient else { return }
        if let state = try? await volumeClient.volumeState() {
            eventHandler?(.volumeChanged(state))
        }
    }

    private func stageNextItemIfAvailable() async {
        guard session.authority.mayFeedNext else { return }
        let generation = pollGeneration
        guard renderer?.capabilities.supportsSetNext == true,
              let client else {
            session.stagedNext = nil
            return
        }
        do {
            let nextItem = try await nextItemProvider?()
            guard generation == pollGeneration, session.authority.mayFeedNext,
                  !Task.isCancelled else { return }
            guard let item = nextItem else {
                try? await client.setNextTransportURI(nil, metadata: "")
                if generation == pollGeneration { session.stagedNext = nil }
                return
            }
            guard case .remoteAudio(let asset) = item.source,
                  asset.source == .navidrome else {
                session.stagedNext = nil
                return
            }
            let streamURL = try streamURLProvider.streamURL(for: asset)
            let itemMetadata = DIDLPlaylistDocument.trackMetadata(
                for: item,
                streamURL: streamURL,
                asset: asset
            )
            guard generation == pollGeneration, session.authority.mayFeedNext,
                  !Task.isCancelled else { return }
            try await client.setNextTransportURI(
                streamURL,
                metadata: itemMetadata
            )
            if generation == pollGeneration, session.authority.mayFeedNext {
                session.stagedNext = StreamItem(item: item, url: streamURL)
            }
        } catch {
            guard generation == pollGeneration, session.authority.mayFeedNext else { return }
            // Do not log the error text: it can contain an authenticated URL.
            let code = (error as NSError).code
            Self.logger.error("Preparing the next renderer track failed code=\(code, privacy: .public)")
            session.stagedNext = nil
        }
    }

    private func ensureCurrent(_ generation: UInt64) throws {
        guard generation == pollGeneration, !Task.isCancelled else { throw CancellationError() }
    }

    private func handoffPlaylist(_ items: [PlaybackQueueItem], client: any AVTransportControlling, generation: UInt64) async throws {
        guard let renderer else { throw RendererPlaylistError.unavailable }
        let urls = try items.map { item -> URL in
            guard case .remoteAudio(let asset) = item.source else { throw RendererPlaylistError.invalidQueue }
            return try streamURLProvider.streamURL(for: asset)
        }
        let document = try DIDLPlaylistDocument.make(items: items, urls: urls)
        let server = playlistServerFactory()
        playlistServer = server
        do {
            let url = try await server.start(document: document, rendererURL: renderer.descriptionURL)
            try ensureCurrent(generation)
            try await client.stop()
            try ensureCurrent(generation)
            if renderer.capabilities.supportsSetNext {
                try await client.setNextTransportURI(nil, metadata: "")
                try ensureCurrent(generation)
            }
            try await client.setTransportURI(url, metadata: DIDLPlaylistDocument.metadata(title: items[0].track.albumTitle, url: url))
            try ensureCurrent(generation)
            let info = try await client.mediaInfo()
            try ensureCurrent(generation)
            let downloaded = await server.finish()
            if playlistServer === server { playlistServer = nil }
            try ensureCurrent(generation)
            guard downloaded else { throw RendererPlaylistError.notDownloaded }
            guard info.numberOfTracks == items.count, info.currentURI == url, info.nextURI == nil else {
                throw RendererPlaylistError.notConfirmed
            }
            try await client.setNormalPlayMode()
            try ensureCurrent(generation)
            let entries = zip(items, urls).map { StreamItem(item: $0.0, url: $0.1) }
            session.authority = .rendererPlaylist(RendererPlaylist(entries: entries, trackOffset: 0))
            session.stagedNext = nil
            session.current = StreamItem(item: items[0], url: urls[0])
            Self.logger.notice("Renderer accepted an autonomous album playlist tracks=\(items.count, privacy: .public)")
        } catch {
            _ = await server.finish()
            if playlistServer === server { playlistServer = nil }
            throw error
        }
    }

    private func playlistEntry(for position: AVTransportPosition) -> StreamItem? {
        guard case .rendererPlaylist(let playlist) = session.authority else { return nil }
        if let number = position.trackNumber {
            let index = playlist.trackOffset + number - 1
            if playlist.entries.indices.contains(index), Self.sameStream(position.trackURI, playlist.entries[index].url) {
                return playlist.entries[index]
            }
        }
        return playlist.entries.first { Self.sameStream(position.trackURI, $0.url) }
    }

    private static func sameStream(_ lhs: URL?, _ rhs: URL?) -> Bool {
        guard let lhs, let rhs else { return false }
        if lhs == rhs { return true }
        guard lhs.scheme?.lowercased() == rhs.scheme?.lowercased(),
              lhs.host?.lowercased() == rhs.host?.lowercased(),
              (lhs.port ?? (lhs.scheme?.lowercased() == "https" ? 443 : 80)) ==
              (rhs.port ?? (rhs.scheme?.lowercased() == "https" ? 443 : 80)),
              lhs.path == rhs.path,
              let id = navidromeSongID(in: lhs) else { return false }
        return id == navidromeSongID(in: rhs)
    }

    static func navidromeSongID(in url: URL?) -> String? {
        guard let url,
              url.path.hasSuffix("/rest/stream.view"),
              let components = URLComponents(
                url: url,
                resolvingAgainstBaseURL: false
              ) else { return nil }
        return components.queryItems?.first(where: {
            $0.name.caseInsensitiveCompare("id") == .orderedSame
        })?.value?.nilIfBlank
    }


}

extension UPnPPlaybackEngine: PlaybackVolumeControlling {
    var canControlVolume: Bool { volumeClient != nil }

    func outputVolumeState() async throws -> PlaybackVolumeState? {
        try await volumeClient?.volumeState()
    }

    func setOutputVolume(_ level: Double) async throws -> PlaybackVolumeState? {
        guard let volumeClient else { return nil }
        try await volumeClient.setVolume(level)
        // Keep drag updates to one SOAP request. The regular renderer poll
        // confirms the actual value and reflects changes made elsewhere.
        return nil
    }

    func setOutputMuted(_ isMuted: Bool) async throws -> PlaybackVolumeState? {
        guard let volumeClient else { return nil }
        try await volumeClient.setMuted(isMuted)
        return try await volumeClient.volumeState()
    }
}

extension UPnPPlaybackEngine: RendererPlaybackSessionControlling {
    func rendererSnapshot() async throws -> AVTransportSnapshot? {
        guard let client else { return nil }
        var snapshot = try await client.snapshot()
        snapshot.mediaInfo = try? await client.mediaInfo()
        return snapshot
    }

    func adoptRendererSession(
        item: PlaybackQueueItem,
        snapshot: AVTransportSnapshot
    ) async throws {
        guard case .remoteAudio(let asset) = item.source,
              asset.source == .navidrome else {
            throw UPnPPlaybackError.navidromeOnly
        }
        let streamURL = try streamURLProvider.streamURL(for: asset)
        guard Self.sameStream(snapshot.position.trackURI, streamURL) else {
            throw UPnPPlaybackError.rendererSessionMismatch
        }

        pollGeneration &+= 1
        let generation = pollGeneration
        var adoptionCompleted = false
        defer {
            if session.observesExternalChanges && !adoptionCompleted && generation == pollGeneration {
                // A catalog/asset failure must not permanently detach observation.
                session.current = nil
                session.stagedNext = nil
                session.authority = .passive
                startPolling()
            }
        }
        pollTask?.cancel()
        pollTask = nil
        session.current = StreamItem(item: item, url: snapshot.position.trackURI ?? streamURL)
        session.needsPlayVerification = true
        lastPlayingPosition = snapshot.position.relativeTime
        lastPlayingDuration = snapshot.position.duration
        session.hasObservedPlaying = snapshot.transport.state == .playing
        consecutivePollFailures = 0
        volumePollCounter = 0
        eventHandler?(
            .prepared(
                duration: snapshot.position.duration ?? item.track.duration,
                audioFormat: item.track.audioFormat
            )
        )
        eventHandler?(.positionChanged(snapshot.position.relativeTime ?? 0))
        switch snapshot.transport.state {
        case .playing, .transitioning:
            eventHandler?(.started)
        case .pausedPlayback:
            eventHandler?(.paused)
        default:
            break
        }
        var media = snapshot.mediaInfo
        if media == nil { media = try? await client?.mediaInfo() }
        try ensureCurrent(generation)
        // A playlist adopted from another controller owns its own end-of-list.
        // An unknown media response on a playlist-capable renderer must not
        // receive a speculative SetNext that could extend an existing album.
        let isRendererPlaylist = session.observesExternalChanges || (media?.numberOfTracks ?? 0) > 1 ||
            (media == nil && renderer?.capabilities.supportsDIDLPlaylist == true)
        if isRendererPlaylist {
            session.authority = .rendererPlaylist(RendererPlaylist(entries: [], trackOffset: 0))
        } else {
            session.authority = .controller
        }
        session.stagedNext = nil
        if isRendererPlaylist, let queue = try await releaseQueueProvider?() {
            try ensureCurrent(generation)
            var entries: [StreamItem] = []
            for entry in queue.items {
                guard case .remoteAudio(let asset) = entry.source else { continue }
                entries.append(StreamItem(item: entry, url: try streamURLProvider.streamURL(for: asset)))
            }
            let offset = max(0, queue.selectedIndex - max(0, (snapshot.position.trackNumber ?? 1) - 1))
            session.authority = .rendererPlaylist(RendererPlaylist(entries: entries, trackOffset: offset))
        }
        try ensureCurrent(generation)
        await stageNextItemIfAvailable()
        try ensureCurrent(generation)
        await publishVolumeStateIfAvailable()
        try ensureCurrent(generation)
        startPolling()
        adoptionCompleted = true
    }
}

private extension String {
    var nilIfBlank: String? {
        trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self
    }
}
