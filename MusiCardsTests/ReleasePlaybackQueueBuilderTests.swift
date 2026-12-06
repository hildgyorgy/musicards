import Combine
import Foundation
import MediaPlayer
import XCTest
@testable import MusiCards

final class ReleasePlaybackQueueBuilderTests: XCTestCase {
    @MainActor
    func testCarPlayAlbumWaitingForMetadataCannotCrossNavidromeProfiles() async throws {
        let suite = "CarPlayProfileSwitchTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let identity = NavidromeServerIdentity(serverVersion: "0.58.0", protocolVersion: "1.16.1")
        let identifier = NavidromeIdentifierStub(resultsByHost: [
            "one.example.com": .success(identity), "two.example.com": .success(identity)
        ])
        let store = NavidromeConnectionStore(
            defaults: defaults, credentialStore: NavidromeCredentialStoreStub(),
            client: identifier, reachabilityClient: identifier
        )
        store.remoteServerURL = "https://one.example.com"
        store.username = "listener"
        store.password = "password-one"
        await store.verifyAndSave()
        let activation = store.connectionActivationRevision

        let fixture = try makeCarPlayFixture(navidromeConnection: store)
        let session = fixture.model.beginCarPlaySession()
        let load = Task { await fixture.model.playCarPlayRelease(fixture.releaseID, in: session) }
        await fixture.waitForMetadataRequest()

        store.newConnectionProfile()
        store.remoteServerURL = "https://two.example.com"
        store.username = "listener"
        store.password = "password-two"
        await store.verifyAndSave()
        XCTAssertEqual(store.savedProfile?.baseURL.host, "two.example.com")
        XCTAssertNotEqual(store.connectionActivationRevision, activation)
        XCTAssertTrue(fixture.model.libraryManager.containsRelease(fixture.releaseID))
        fixture.finishMetadataRequest()

        let played = await load.value
        XCTAssertFalse(played)
        XCTAssertNil(fixture.model.playbackController.currentItem)
        XCTAssertEqual(fixture.engine.playCount, 0)
    }

    @MainActor
    func testCarPlayAlbumWaitingForMetadataCannotStartAfterReconnect() async throws {
        let fixture = try makeCarPlayFixture()
        let session = fixture.model.beginCarPlaySession()
        let load = Task { await fixture.model.playCarPlayRelease(fixture.releaseID, in: session) }
        await fixture.waitForMetadataRequest()

        fixture.model.endCarPlaySession(session)
        _ = fixture.model.beginCarPlaySession()
        fixture.finishMetadataRequest()

        let played = await load.value
        XCTAssertFalse(played)
        XCTAssertNil(fixture.model.playbackController.currentItem)
        XCTAssertEqual(fixture.model.playbackController.status, .idle)
        XCTAssertEqual(fixture.engine.playCount, 0)
    }

    @MainActor
    func testCarPlayAlbumSurvivesRendererSelectionWhileWaitingForMetadata() async throws {
        let fixture = try makeCarPlayFixture()
        let session = fixture.model.beginCarPlaySession()
        let load = Task { await fixture.model.playCarPlayRelease(fixture.releaseID, in: session) }
        await fixture.waitForMetadataRequest()

        let renderer = try UPnPDeviceDescriptionParser.parse(Data("""
        <root><device><deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>
        <friendlyName>Test Renderer</friendlyName><UDN>uuid:carplay-test</UDN>
        <serviceList><service><serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>
        <controlURL>/control</controlURL></service></serviceList></device></root>
        """.utf8), descriptionURL: URL(string: "http://192.168.1.50/device.xml")!)
        fixture.model.rendererBrowser.selectImmediately(renderer)
        fixture.finishMetadataRequest()

        let played = await load.value
        XCTAssertTrue(played)
        XCTAssertEqual(fixture.engine.playCount, 1)
        XCTAssertEqual(fixture.model.playbackController.currentItem?.track.releaseID, fixture.releaseID)
        XCTAssertNil(fixture.model.playbackController.externalOutputDisplayName)
        XCTAssertTrue(fixture.model.rendererBrowser.isSelected(renderer))
    }

    @MainActor
    func testCarPlayPublishesLateArtworkWithoutRestartingPlayback() async throws {
        let png = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        ))
        let image = try XCTUnwrap(PlatformImage(data: png))
        let cover = AsyncStream<Void>.makeStream()
        defer { cover.continuation.finish() }
        let fixture = try makeCarPlayFixture { _ in
            for await _ in cover.stream {}
            return image
        }
        let session = fixture.model.beginCarPlaySession()
        fixture.model.selectedReleaseID = "other-release"
        fixture.finishMetadataRequest()

        let played = await fixture.model.playCarPlayRelease(fixture.releaseID, in: session)
        XCTAssertTrue(played)
        XCTAssertNil(fixture.model.playbackController.currentItem?.track.artworkData)
        let infoCenter = MPNowPlayingInfoCenter.default()
        XCTAssertNil(infoCenter.nowPlayingInfo?[MPMediaItemPropertyArtwork])

        let published = expectation(description: "Late cover reaches the playback queue")
        let observation = fixture.model.playbackController.$queue
            .first { $0.first?.track.artworkData != nil }
            .sink { _ in published.fulfill() }
        defer { observation.cancel() }
        cover.continuation.finish()
        await fulfillment(of: [published], timeout: 2)

        XCTAssertTrue(infoCenter.nowPlayingInfo?[MPMediaItemPropertyArtwork] is MPMediaItemArtwork)
        XCTAssertEqual(fixture.engine.playCount, 1)
        XCTAssertEqual(fixture.model.selectedReleaseID, "other-release")
    }

    @MainActor
    private func makeCarPlayFixture(
        navidromeConnection: NavidromeConnectionStore? = nil,
        coverLoader: @escaping @Sendable (String) async -> PlatformImage? = { _ in nil }
    ) throws -> CarPlayFixture {
        let releaseID = "08e344af-03b3-4f3e-8068-91d2e0eb982b"
        let release = try makeRelease(id: releaseID)
        let source: LibrarySource = navidromeConnection == nil ? .local : .navidrome
        let provider = QueueLibraryProvider(source: source)
        let reference = PlaybackAssetReference(source: source, providerItemID: "file-1", displayName: "TEST")
        provider.playableTracks["release-track-1"] = LibraryPlayableTrack(
            id: "file-1", releaseTrackID: "release-track-1", recordingID: "recording-1",
            releaseID: releaseID, fallbackArtist: "Artist", duration: 180,
            audioFormat: nil, assetReference: reference
        )
        provider.resolvedSources[reference] = .localFile(URL(fileURLWithPath: "/tmp/carplay-test.flac"))
        let started = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        let engine = CarPlayTestEngine()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "CarPlayTests.\(UUID())"))
        let manager = source == .navidrome
            ? LibraryManager(localProvider: QueueLibraryProvider(), navidromeProvider: provider)
            : LibraryManager(provider: provider)
        let model = MusiCardsAppModel(
            playbackEngine: engine,
            libraryManager: manager,
            rendererBrowser: UPnPRendererBrowser(userDefaults: defaults),
            navidromeConnection: navidromeConnection ?? NavidromeConnectionStore(defaults: defaults),
            releaseDetailLoader: { _ in
                started.continuation.finish()
                for await _ in resume.stream {}
                return release
            },
            releaseCoverLoader: coverLoader
        )
        manager.setActiveSource(source)
        return CarPlayFixture(
            releaseID: releaseID, model: model, engine: engine,
            waitForMetadataRequest: { for await _ in started.stream {} },
            finishMetadataRequest: { resume.continuation.finish() }
        )
    }

    @MainActor
    private struct CarPlayFixture {
        let releaseID: String
        let model: MusiCardsAppModel
        let engine: CarPlayTestEngine
        let waitForMetadataRequest: () async -> Void
        let finishMetadataRequest: () -> Void
    }

    @MainActor
    func testBuildPreservesLocalQueueMetadataAndUsesOpaqueAssets() async throws {
        let release = try makeRelease()
        let provider = QueueLibraryProvider()
        let firstReference = PlaybackAssetReference(
            source: .local,
            providerItemID: "file-1",
            displayName: "LOCAL"
        )
        let secondReference = PlaybackAssetReference(
            source: .local,
            providerItemID: "file-2",
            displayName: "DROPBOX"
        )
        let format = PlaybackAudioFormat(
            codec: "flac",
            bitDepth: 24,
            sampleRate: 96_000,
            bitrate: 2_000_000,
            channelCount: 2
        )
        provider.playableTracks = [
            "release-track-1": LibraryPlayableTrack(
                id: "file-1",
                releaseTrackID: "release-track-1",
                recordingID: "recording-1",
                releaseID: "release-1",
                fallbackArtist: "File Artist",
                duration: 181,
                audioFormat: format,
                assetReference: firstReference
            ),
            "release-track-2": LibraryPlayableTrack(
                id: "file-2",
                releaseTrackID: nil,
                recordingID: "recording-2",
                releaseID: "release-1",
                fallbackArtist: "File Artist",
                duration: nil,
                audioFormat: format,
                assetReference: secondReference
            )
        ]
        let manager = LibraryManager(provider: provider)
        let builder = ReleasePlaybackQueueBuilder(libraryManager: manager)
        let selection = ReleasePlaybackSelection(
            releaseTrackID: "release-track-2",
            recordingID: "recording-2"
        )

        let builtQueue = await builder.buildQueue(
            for: release,
            selection: selection
        )
        let queue = try XCTUnwrap(builtQueue)

        XCTAssertEqual(queue.selectedIndex, 1)
        XCTAssertEqual(queue.items.count, 2)
        XCTAssertTrue(provider.resolvedReferences.isEmpty)

        let first = queue.items[0]
        XCTAssertEqual(first.id, "file-1")
        XCTAssertEqual(first.source, .libraryAsset(firstReference))
        XCTAssertEqual(first.track.releaseTrackID, "release-track-1")
        XCTAssertEqual(first.track.recordingID, "recording-1")
        XCTAssertEqual(first.track.releaseID, "release-1")
        XCTAssertEqual(first.track.title, "First Track")
        XCTAssertEqual(first.track.artist, "Release Artist")
        XCTAssertEqual(first.track.albumTitle, "Release Title")
        XCTAssertEqual(first.track.duration, 181)
        XCTAssertNil(first.track.artworkData)
        XCTAssertEqual(first.track.mediumFormat, "CD")
        XCTAssertEqual(first.track.discNumber, 1)
        XCTAssertEqual(first.track.trackNumber, 1)
        XCTAssertEqual(first.track.audioFormat, format)

        let second = queue.items[1]
        XCTAssertEqual(second.source, .libraryAsset(secondReference))
        XCTAssertEqual(second.track.releaseTrackID, "release-track-2")
        XCTAssertEqual(second.track.duration, 200)
    }

    @MainActor
    func testFirstPlayableSelectionUsesProviderMatches() throws {
        let release = try makeRelease()
        let provider = QueueLibraryProvider()
        provider.playableTracks = [
            "release-track-2": LibraryPlayableTrack(
                id: "file-2",
                releaseTrackID: "release-track-2",
                recordingID: "recording-2",
                releaseID: "release-1",
                fallbackArtist: "Artist",
                duration: nil,
                audioFormat: nil,
                assetReference: PlaybackAssetReference(
                    source: .local,
                    providerItemID: "file-2",
                    displayName: "LOCAL"
                )
            )
        ]
        let manager = LibraryManager(provider: provider)
        let builder = ReleasePlaybackQueueBuilder(libraryManager: manager)

        XCTAssertEqual(
            builder.firstPlayableSelection(in: release),
            ReleasePlaybackSelection(
                releaseTrackID: "release-track-2",
                recordingID: "recording-2"
            )
        )
    }

    @MainActor
    func testQueueRemainsBoundToRequestedProvider() async throws {
        let release = try makeRelease()
        let local = QueueLibraryProvider(source: .local)
        let navidrome = QueueLibraryProvider(source: .navidrome)
        let navidromeReference = PlaybackAssetReference(
            source: .navidrome,
            providerItemID: "navidrome-song",
            displayName: "NAVIDROME"
        )
        navidrome.playableTracks = [
            "release-track-1": LibraryPlayableTrack(
                id: "navidrome-song",
                releaseTrackID: "release-track-1",
                recordingID: "recording-1",
                releaseID: "release-1",
                fallbackArtist: "Release Artist",
                duration: 180,
                audioFormat: nil,
                assetReference: navidromeReference
            )
        ]
        let manager = LibraryManager(
            localProvider: local,
            navidromeProvider: navidrome
        )
        let builder = ReleasePlaybackQueueBuilder(libraryManager: manager)

        let queue = await builder.buildQueue(
            for: release,
            selection: ReleasePlaybackSelection(
                releaseTrackID: "release-track-1",
                recordingID: "recording-1"
            ),
            source: .navidrome
        )

        XCTAssertEqual(manager.source, .local)
        XCTAssertEqual(
            queue?.items.first?.source,
            .libraryAsset(navidromeReference)
        )
    }

    @MainActor
    func testHybridSelectionPassesMediumAndTrackPositionToProvider() throws {
        let release = try makeHybridRelease()
        let provider = QueueLibraryProvider(source: .navidrome)
        let manager = LibraryManager(provider: provider)
        let builder = ReleasePlaybackQueueBuilder(libraryManager: manager)

        _ = builder.canBuildQueue(
            for: release,
            selection: ReleasePlaybackSelection(
                releaseTrackID: "sacd-track",
                recordingID: "shared-recording"
            )
        )

        XCTAssertTrue(
            provider.requestedIdentities.contains(
                LibraryTrackIdentity(
                    releaseID: "hybrid-release",
                    releaseTrackID: "sacd-track",
                    recordingID: "shared-recording",
                    allowsRecordingFallback: false,
                    mediumPosition: 2,
                    trackPosition: 1
                )
            )
        )
    }

    @MainActor
    private func makeRelease(id: String = "release-1") throws -> MBRelease {
        try JSONDecoder().decode(
            MBRelease.self,
            from: Data(
                """
                {
                  "id": "\(id)",
                  "title": "Release Title",
                  "artist-credit": [{"name": "Release Artist"}],
                  "media": [{
                    "position": 1,
                    "format": "CD",
                    "tracks": [{
                      "id": "release-track-1",
                      "position": 1,
                      "title": "First Track",
                      "length": 180000,
                      "recording": {"id": "recording-1"}
                    }, {
                      "id": "release-track-2",
                      "position": 2,
                      "title": "Second Track",
                      "length": 200000,
                      "recording": {"id": "recording-2"}
                    }]
                  }]
                }
                """.utf8
            )
        )
    }

    @MainActor
    private func makeHybridRelease() throws -> MBRelease {
        try JSONDecoder().decode(
            MBRelease.self,
            from: Data(
                """
                {
                  "id": "hybrid-release",
                  "title": "Hybrid Release",
                  "media": [{
                    "position": 1,
                    "format": "Hybrid SACD (CD layer)",
                    "tracks": [{
                      "id": "cd-track",
                      "position": 1,
                      "title": "Track",
                      "recording": {"id": "shared-recording"}
                    }]
                  }, {
                    "position": 2,
                    "format": "Hybrid SACD (SACD layer, 2 channels)",
                    "tracks": [{
                      "id": "sacd-track",
                      "position": 1,
                      "title": "Track",
                      "recording": {"id": "shared-recording"}
                    }]
                  }]
                }
                """.utf8
            )
        )
    }
}

@MainActor
private final class QueueLibraryProvider: LibraryProvider {
    let source: LibrarySource
    let catalogState: LibraryCatalogState = .ready
    let catalogSummary = LibraryCatalogSummary()
    let availabilitySubject = PassthroughSubject<Void, Never>()
    var playableTracks = [String: LibraryPlayableTrack]()
    var resolvedSources = [PlaybackAssetReference: PlaybackSource]()
    var resolvedReferences = [PlaybackAssetReference]()
    var requestedIdentities = [LibraryTrackIdentity]()

    init(source: LibrarySource = .local) {
        self.source = source
    }

    var availabilityChanges: AnyPublisher<Void, Never> {
        availabilitySubject.eraseToAnyPublisher()
    }

    func refreshCatalog() async {}

    func searchCatalog(
        query: LibraryCatalogQuery,
        limit: Int
    ) -> [LibraryCatalogRelease] {
        []
    }
    func prepareTrackAvailability(forRelease releaseID: String) async {}
    func containsRelease(_ releaseID: String) -> Bool {
        playableTracks.values.contains { $0.releaseID == releaseID }
    }
    func containsArtist(named artistName: String) -> Bool { false }
    func containsReleaseGroup(title: String, artistName: String) -> Bool { false }

    func containsTrack(_ identity: LibraryTrackIdentity) -> Bool {
        playableTrack(for: identity) != nil
    }

    func playableTrack(
        for identity: LibraryTrackIdentity
    ) -> LibraryPlayableTrack? {
        requestedIdentities.append(identity)
        guard let releaseTrackID = identity.releaseTrackID else { return nil }
        return playableTracks[releaseTrackID]
    }

    func resolvePlaybackAsset(
        _ reference: PlaybackAssetReference
    ) async throws -> PlaybackSource {
        resolvedReferences.append(reference)
        guard let source = resolvedSources[reference] else {
            throw PlaybackAssetResolutionError.assetUnavailable
        }
        return source
    }
}

@MainActor
private final class CarPlayTestEngine: PlaybackEngine {
    var eventHandler: ((PlaybackEngineEvent) -> Void)?
    let canSeek = false
    private(set) var playCount = 0

    func prepare(_ item: PlaybackQueueItem) async throws {}
    func play() async throws { playCount += 1 }
    func pause() async {}
    func seek(to position: TimeInterval) async throws {}
    func stop() async {}
}
