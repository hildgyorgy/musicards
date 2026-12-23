import Combine
import Foundation
import XCTest
@testable import MusiCards

final class PlaybackControllerTests: XCTestCase {
    @MainActor
    func testTrackListPublishesPlaybackChangesWithoutPositionMeterOrArtworkUpdates() async {
        let engine = PlaybackEngineSpy()
        let controller = PlaybackController(engine: engine)
        let first = item(1)
        let second = item(2)
        await controller.replaceQueue(with: [first, second])
        await controller.play()

        var updates: [TrackListPlayback.State] = []
        let observation = controller.trackListPlayback.$state.sink { updates.append($0) }
        defer { observation.cancel() }

        controller.setSignalMeteringActive(true, observerID: UUID())
        for tick in 1...12 {
            engine.emit(.positionChanged(Double(tick) / 10))
            engine.emit(.signalLevelsChanged(.init(left: Double(tick) / 12, right: 0.5)))
        }
        controller.updateArtwork(Data([1, 2, 3]), forReleaseID: "release")
        XCTAssertEqual(controller.position, 1.2)
        XCTAssertEqual(controller.signalLevels?.left, 1)
        XCTAssertNotNil(controller.currentItem?.track.artworkData)
        XCTAssertEqual(updates, [.init(track: first.track, isPlaying: true)])

        engine.emit(.advancedToNext(itemID: second.id, duration: nil, audioFormat: nil, position: 0))
        await controller.pause()
        await controller.play()

        XCTAssertEqual(updates, [
            .init(track: first.track, isPlaying: true),
            .init(track: second.track, isPlaying: true),
            .init(track: second.track, isPlaying: false),
            .init(track: second.track, isPlaying: true)
        ])
    }

    @MainActor
    func testTrackListFollowsQueueReplacementWithSameSelectedIndex() async {
        let controller = PlaybackController(engine: PlaybackEngineSpy())
        let first = item(1)
        let replacement = item(2, releaseID: "another-release")
        await controller.replaceQueue(with: [first])

        var updates: [TrackListPlayback.State] = []
        let observation = controller.trackListPlayback.$state.sink { updates.append($0) }
        defer { observation.cancel() }

        await controller.replaceQueue(with: [replacement])
        await controller.replaceQueue(with: [])

        XCTAssertEqual(updates, [.init(track: first.track), .init(track: replacement.track), .init()])
    }

    @MainActor
    func testLateArtworkUpdatesWholeAlbumWithoutTouchingPlayback() async {
        let engine = PlaybackEngineSpy()
        let controller = PlaybackController(engine: engine)
        await controller.replaceQueue(with: [item(1), item(2), item(3, releaseID: "other")])
        await controller.play()
        engine.emit(.positionChanged(42))
        let prepared = engine.preparedIDs
        let plays = engine.playCount
        let stops = engine.stopCount
        let art = Data([1, 2, 3])
        controller.updateArtwork(art, forReleaseID: "other")
        XCTAssertTrue(controller.queue.allSatisfy { $0.track.artworkData == nil })
        controller.updateArtwork(art, forReleaseID: "release")
        XCTAssertEqual(controller.queue[0].track.artworkData, art)
        XCTAssertEqual(controller.queue[1].track.artworkData, art)
        XCTAssertNil(controller.queue[2].track.artworkData)
        XCTAssertEqual(controller.currentIndex, 0)
        XCTAssertEqual(controller.position, 42)
        XCTAssertEqual(controller.status, .playing)
        XCTAssertEqual(controller.queue.map(\.id), ["item-1", "item-2", "item-3"])
        XCTAssertEqual(engine.preparedIDs, prepared)
        XCTAssertEqual(engine.playCount, plays)
        XCTAssertEqual(engine.stopCount, stops)
    }

    @MainActor
    func testRendererAlbumQueueStopsAtReleaseBoundaryAndPreservesSelectedOffset() async throws {
        let controller = PlaybackController(engine: PlaybackEngineSpy())
        await controller.replaceQueue(with: [
            item(1, releaseID: "other"), item(2), item(3), item(4), item(5, releaseID: "next")
        ], startingAt: 2)
        let resolved = try await controller.resolvedReleaseQueueForRenderer()
        let album = try XCTUnwrap(resolved)
        XCTAssertEqual(album.items.map(\.id), ["item-2", "item-3", "item-4"])
        XCTAssertEqual(album.selectedIndex, 1)
        XCTAssertEqual(controller.currentIndex, 2)
    }

    @MainActor
    func testRendererConnectionWarningPreservesPreparedPlaybackAndClearsOnStop() async {
        let engine = PlaybackEngineSpy()
        let controller = PlaybackController(engine: engine)
        await controller.replaceQueue(with: [item(1), item(2)])
        await controller.play()
        engine.emit(.positionChanged(42))
        engine.emit(.rendererConnectionChanged(isReconnecting: true))
        XCTAssertTrue(controller.isRendererReconnecting)
        XCTAssertEqual(controller.status, .playing)
        XCTAssertEqual(controller.position, 42)
        XCTAssertEqual(controller.currentIndex, 0)
        engine.emit(.rendererConnectionChanged(isReconnecting: false))
        XCTAssertFalse(controller.isRendererReconnecting)
        await controller.pause()
        await controller.play()
        XCTAssertEqual(engine.preparedIDs.count, 1)
        engine.emit(.rendererConnectionChanged(isReconnecting: true))
        await controller.stop()
        XCTAssertFalse(controller.isRendererReconnecting)
    }

    @MainActor
    func testEndpointChangeWaitsForExplicitPlayAndRepreparesAtCurrentPosition() async throws {
        let engine = PlaybackEngineSpy()
        let controller = PlaybackController(engine: engine)
        let remote = try remoteAsset(id: "song", suffix: "m4a", contentType: "audio/mp4").asset
        await controller.replaceQueue(with: [PlaybackQueueItem(
            id: "item-1", track: item(1).track, source: .remoteAudio(remote)
        )])
        await controller.play()
        engine.emit(.positionChanged(30))
        controller.navidromeEndpointDidChange()
        XCTAssertEqual(engine.playCount, 1, "A network change must not start playback")
        XCTAssertEqual(engine.preparedIDs.count, 1)
        engine.emit(.positionChanged(42))
        await controller.pause()
        await controller.play()
        XCTAssertEqual(engine.preparedIDs, ["item-1", "item-1"])
        XCTAssertEqual(engine.seekPositions, [42], "Resume at the latest position, not the network-change time")
    }

    @MainActor
    func testSignalMeterRunsOnlyWhileAtLeastOneViewRequestsIt() {
        let engine = PlaybackEngineSpy()
        let controller = PlaybackController(engine: engine)
        let first = UUID(), second = UUID()
        engine.emit(.signalLevelsChanged(.init(left: 1, right: 1)))
        XCTAssertNil(controller.signalLevels)
        controller.setSignalMeteringActive(true, observerID: first)
        controller.setSignalMeteringActive(true, observerID: first)
        controller.setSignalMeteringActive(true, observerID: second)
        XCTAssertEqual(engine.signalMeteringRequests, [true])
        engine.emit(.signalLevelsChanged(.init(left: 0.5, right: 0.25)))
        XCTAssertNotNil(controller.signalLevels)
        controller.setSignalMeteringActive(false, observerID: first)
        XCTAssertEqual(engine.signalMeteringRequests, [true])
        controller.setSignalMeteringActive(false, observerID: second)
        XCTAssertEqual(engine.signalMeteringRequests, [true, false])
        XCTAssertNil(controller.signalLevels)
        engine.emit(.signalLevelsChanged(.init(left: 1, right: 1)))
        XCTAssertNil(controller.signalLevels)
    }
    @MainActor
    func testSignalMeterClearsOnPauseRouteChangeAndQueueReplacement() async throws {
        let engine = PlaybackEngineSpy()
        let controller = PlaybackController(engine: engine)
        controller.setSignalMeteringActive(true, observerID: UUID())
        await controller.replaceQueue(with: [item(1)])
        await controller.play()
        engine.emit(.signalLevelsChanged(.init(left: 0.5, right: 0.25)))
        XCTAssertEqual(controller.signalLevels?.left, 0.5)
        await controller.pause()
        XCTAssertEqual(controller.signalLevels, .silence)
        controller.setExternalOutputDisplayName("Test renderer")
        engine.emit(.signalLevelsChanged(.init(left: 1, right: 1)))
        XCTAssertNil(controller.signalLevels, "UPnP must never show a fabricated or stale system level")
        controller.setExternalOutputDisplayName(nil)
        engine.emit(.signalLevelsChanged(.init(left: 0.5, right: 0.25)))
        await controller.replaceQueue(with: [item(2)])
        XCTAssertNil(controller.signalLevels)
    }
    @MainActor
    func testOlderMuteResponseCannotOverwriteNewerVolumeCommand() async {
        let engine = PlaybackEngineSpy()
        let controller = PlaybackController(engine: engine)
        let gate = TestResponseGate()
        defer { gate.open() }
        engine.stubbedVolumeState = PlaybackVolumeState(level: 0.3, isMuted: true)
        engine.beforeMuteReturns = { await gate.wait() }
        let mute = Task { await controller.setOutputMuted(true) }
        await eventually { gate.isWaiting }

        let current = PlaybackVolumeState(level: 0.7, isMuted: false)
        engine.stubbedVolumeState = current
        await controller.setOutputVolume(0.7)
        gate.open()
        await mute.value
        XCTAssertEqual(controller.outputVolumeState, current)
    }

    @MainActor
    func testRendererVolumeStateAndCommandsStaySeparateFromPlaybackStatus() async {
        let engine = PlaybackEngineSpy()
        engine.canControlVolume = true
        engine.stubbedVolumeState = PlaybackVolumeState(
            level: 0.42,
            isMuted: false
        )
        let controller = PlaybackController(engine: engine)

        await controller.refreshOutputVolume()
        XCTAssertEqual(controller.outputVolumeState?.level, 0.42)

        await controller.setOutputVolume(0.61)
        await controller.setOutputMuted(true)

        XCTAssertEqual(engine.volumeLevels, [0.61])
        XCTAssertEqual(engine.muteStates, [true])
        XCTAssertEqual(controller.status, .idle)

        engine.emit(.volumeChanged(.init(level: 0.25, isMuted: true)))
        XCTAssertEqual(
            controller.outputVolumeState,
            PlaybackVolumeState(level: 0.25, isMuted: true)
        )
    }

    @MainActor
    func testQueueReplacementClampsIndexAndNavigationStopsAtEdges() async {
        let engine = PlaybackEngineSpy()
        let controller = PlaybackController(engine: engine)
        let items = [item(1), item(2), item(3)]

        let didReplaceQueue = await controller.replaceQueue(
            with: items,
            startingAt: 99
        )
        XCTAssertTrue(didReplaceQueue)
        XCTAssertEqual(controller.currentIndex, 2)
        XCTAssertFalse(controller.hasNext)
        XCTAssertTrue(controller.hasPrevious)

        await controller.selectNext()
        XCTAssertEqual(controller.currentIndex, 2)

        await controller.selectPrevious()
        XCTAssertEqual(controller.currentIndex, 1)
        XCTAssertEqual(controller.position, 0)
    }

    @MainActor
    func testPlayPreparesOnceAndPauseDoesNotPrepareAgain() async {
        let engine = PlaybackEngineSpy()
        let controller = PlaybackController(engine: engine)
        await controller.replaceQueue(with: [item(1)])

        await controller.play()
        XCTAssertEqual(engine.preparedIDs, ["item-1"])
        XCTAssertEqual(engine.playCount, 1)
        XCTAssertEqual(controller.status, .playing)

        await controller.pause()
        await controller.play()
        XCTAssertEqual(engine.preparedIDs, ["item-1"])
        XCTAssertEqual(engine.playCount, 2)
    }

    @MainActor
    func testMicrophoneCapturePausesSystemPlaybackAndExplicitPlayKeepsPosition() async {
        let engine = PlaybackEngineSpy()
        let controller = PlaybackController(engine: engine)
        await controller.replaceQueue(with: [item(1)])
        await controller.play()
        engine.emit(.positionChanged(47))
        let stopCount = engine.stopCount

        await controller.withSystemAudioPausedForMicrophone {
            XCTAssertEqual(engine.microphoneCaptureChanges, [true])
            XCTAssertEqual(controller.status, .paused)
            XCTAssertEqual(controller.position, 47)
        }

        XCTAssertEqual(engine.microphoneCaptureChanges, [true, false])
        XCTAssertEqual(engine.playCount, 1)
        XCTAssertEqual(controller.status, .paused)
        await controller.play()
        XCTAssertEqual(engine.pauseCount, 1)
        XCTAssertEqual(engine.stopCount, stopCount)
        XCTAssertEqual(engine.preparedIDs, ["item-1"])
        XCTAssertTrue(engine.seekPositions.isEmpty)
        XCTAssertEqual(controller.status, .playing)
        XCTAssertEqual(controller.position, 47)
    }

    @MainActor
    func testFailedMicrophoneCaptureReleasesSystemAudioWithoutPausingRenderer() async {
        let engine = PlaybackEngineSpy()
        engine.isSystemAudioActive = false
        let controller = PlaybackController(engine: engine)
        await controller.replaceQueue(with: [item(1)])
        await controller.play()

        do {
            try await controller.withSystemAudioPausedForMicrophone {
                XCTAssertEqual(controller.status, .playing)
                throw CancellationError()
            }
            XCTFail("Expected capture failure")
        } catch is CancellationError {
            XCTAssertEqual(engine.microphoneCaptureChanges, [true, false])
            XCTAssertEqual(engine.pauseCount, 0)
            XCTAssertEqual(controller.status, .playing)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    @MainActor
    func testStopThenPlayPreparesARecoverableFreshSession() async {
        let engine = PlaybackEngineSpy()
        let controller = PlaybackController(engine: engine)
        await controller.replaceQueue(with: [item(1)])

        await controller.play()
        await controller.stop()
        await controller.play()

        XCTAssertEqual(engine.preparedIDs, ["item-1", "item-1"])
        XCTAssertEqual(engine.playCount, 2)
        XCTAssertEqual(controller.status, .playing)
    }

    @MainActor
    func testStoppedQueueAllowsRendererPlaybackAdoption() async {
        let engine = PlaybackEngineSpy()
        let controller = PlaybackController(engine: engine)
        await controller.replaceQueue(with: [item(1)])

        XCTAssertFalse(controller.canAdoptRendererPlayback)

        await controller.stop()

        XCTAssertNotNil(controller.currentItem)
        XCTAssertTrue(controller.canAdoptRendererPlayback)
    }

    @MainActor
    func testActivePlaybackDoesNotAllowRendererPlaybackAdoption() async {
        let engine = PlaybackEngineSpy()
        let controller = PlaybackController(engine: engine)
        await controller.replaceQueue(with: [item(1)])
        await controller.play()

        XCTAssertFalse(controller.canAdoptRendererPlayback)

        await controller.pause()

        XCTAssertFalse(controller.canAdoptRendererPlayback)
    }

    @MainActor
    func testChangingOutputWhilePlayingRepreparesAndResumesCurrentItem() async {
        let engine = PlaybackEngineSpy()
        let controller = PlaybackController(engine: engine)
        await controller.replaceQueue(with: [item(1)])
        await controller.play()
        engine.emit(.positionChanged(47))

        await controller.outputSelectionDidChange()

        XCTAssertEqual(engine.preparedIDs, ["item-1", "item-1"])
        XCTAssertEqual(engine.playCount, 2)
        XCTAssertEqual(controller.currentItem?.id, "item-1")
        XCTAssertEqual(engine.seekPositions, [47])
        XCTAssertEqual(controller.position, 47)
        XCTAssertEqual(controller.status, .playing)
    }

    @MainActor
    func testChangingOutputWhilePausedWaitsForExplicitPlay() async {
        let engine = PlaybackEngineSpy()
        let controller = PlaybackController(engine: engine)
        await controller.replaceQueue(with: [item(1)])
        await controller.play()
        engine.emit(.positionChanged(38))
        await controller.pause()

        await controller.outputSelectionDidChange()

        XCTAssertEqual(engine.preparedIDs, ["item-1"])
        XCTAssertEqual(engine.playCount, 1)
        XCTAssertEqual(controller.position, 38)
        XCTAssertEqual(controller.status, .stopped)

        await controller.play()

        XCTAssertEqual(engine.seekPositions, [38])
        XCTAssertEqual(controller.position, 38)
        XCTAssertEqual(controller.status, .playing)
    }

    @MainActor
    func testFinishedEventAdvancesAndAutoplaysNextTrack() async {
        let engine = PlaybackEngineSpy()
        let controller = PlaybackController(engine: engine)
        await controller.replaceQueue(with: [item(1), item(2)])
        await controller.play()

        engine.emit(.finished)
        await eventually { controller.currentIndex == 1 && controller.status == .playing }

        XCTAssertEqual(engine.preparedIDs, ["item-1", "item-2"])
    }

    @MainActor
    func testRendererAdvanceMovesQueueWithoutReplacingItsTransportURI() async {
        let engine = PlaybackEngineSpy()
        let controller = PlaybackController(engine: engine)
        await controller.replaceQueue(with: [item(1), item(2), item(3)])
        await controller.play()

        engine.emit(
            .advancedToNext(
                itemID: "item-2",
                duration: 202,
                audioFormat: nil,
                position: 1.5
            )
        )

        XCTAssertEqual(controller.currentIndex, 1)
        XCTAssertEqual(controller.currentItem?.id, "item-2")
        XCTAssertEqual(controller.position, 1.5)
        XCTAssertEqual(controller.status, .playing)
        XCTAssertEqual(engine.preparedIDs, ["item-1"])
    }

    @MainActor
    func testFinishedEventStopsAtEndAndRestoresOutput() async {
        let engine = PlaybackEngineSpy()
        let controller = PlaybackController(engine: engine)
        await controller.replaceQueue(with: [item(1)])
        await controller.play()

        engine.emit(.finished)
        await eventually { controller.status == .stopped }

        XCTAssertEqual(controller.position, 0)
        XCTAssertEqual(engine.restoreCount, 1)
    }

    @MainActor
    func testSeekClampsToKnownDuration() async {
        let engine = PlaybackEngineSpy()
        let controller = PlaybackController(engine: engine)
        await controller.replaceQueue(with: [item(1, duration: 120)])
        await controller.play()

        await controller.seek(to: 999)

        XCTAssertEqual(engine.seekPositions, [120])
        XCTAssertEqual(controller.position, 120)
    }

    @MainActor
    func testRelativeSeekUsesCurrentPositionAndClampsWhilePlayingOrPaused() async {
        let engine = PlaybackEngineSpy()
        let controller = PlaybackController(engine: engine)
        let track = item(1, duration: 25)
        await controller.replaceQueue(with: [track])
        await controller.play()
        engine.emit(.positionChanged(18))

        await controller.seek(by: 10, for: track.id)
        await controller.pause()
        await controller.seek(by: -10, for: track.id)
        engine.emit(.positionChanged(4))
        await controller.seek(by: -10, for: track.id)

        XCTAssertEqual(engine.seekPositions, [25, 15, 0])
        XCTAssertEqual(controller.position, 0)
        XCTAssertEqual(controller.status, .paused)
    }

    @MainActor
    func testRelativeSeekRequiresPreparedSeekableItemWithKnownDuration() async {
        let engine = PlaybackEngineSpy()
        let controller = PlaybackController(engine: engine)
        let first = item(1)
        let second = item(2)
        let unknownDuration = item(3, duration: nil)
        await controller.replaceQueue(with: [first, second, unknownDuration])

        await controller.seek(by: 10, for: first.id)
        await controller.play()
        await controller.stop()
        await controller.seek(by: 10, for: first.id)
        await controller.selectItem(at: 1, autoplay: true)
        await controller.seek(by: 10, for: first.id)
        engine.canSeek = false
        await controller.seek(by: 10, for: second.id)
        engine.canSeek = true
        await controller.selectItem(at: 2, autoplay: true)
        await controller.seek(by: 10, for: unknownDuration.id)

        XCTAssertTrue(engine.seekPositions.isEmpty)
    }

    @MainActor
    func testSeekRequiresPreparationForLocalFLACAndRemoteFLACAndALAC() async throws {
        let engine = PlaybackEngineSpy()
        let flacReference = PlaybackAssetReference(
            source: .navidrome,
            providerItemID: "remote-flac",
            displayName: "NAVIDROME"
        )
        let alacReference = PlaybackAssetReference(
            source: .navidrome,
            providerItemID: "remote-alac",
            displayName: "NAVIDROME"
        )
        let flacAsset = try remoteAsset(
            id: "remote-flac",
            suffix: "flac",
            contentType: "audio/flac"
        )
        let alacAsset = try remoteAsset(
            id: "remote-alac",
            suffix: "m4a",
            contentType: "audio/mp4"
        )
        defer {
            flacAsset.source.cancel()
            alacAsset.source.cancel()
        }
        let resolver = PlaybackAssetResolverSpy(
            sources: [
                flacReference: .remoteAudio(flacAsset.asset),
                alacReference: .remoteAudio(alacAsset.asset)
            ]
        )
        let controller = PlaybackController(
            engine: engine,
            assetResolver: resolver
        )
        let flacItem = PlaybackQueueItem(
            id: "flac-item",
            track: item(1).track,
            source: .libraryAsset(flacReference)
        )
        let alacItem = PlaybackQueueItem(
            id: "alac-item",
            track: item(2).track,
            source: .libraryAsset(alacReference)
        )

        let queue = [item(3), flacItem, alacItem]
        engine.beforePrepareReturns = { [weak controller] in
            guard let controller else { return XCTFail("Expected a controller") }
            XCTAssertEqual(controller.status, .loading)
            XCTAssertFalse(controller.canSeek)
            await controller.seek(to: 10)
        }
        await controller.replaceQueue(with: queue)
        for index in queue.indices {
            await controller.selectItem(at: index)
            XCTAssertFalse(controller.canSeek)
            await controller.seek(to: 15)

            await controller.play()
            XCTAssertEqual(controller.status, .playing)
            XCTAssertTrue(controller.canSeek)
            await controller.seek(to: 20)

            await controller.pause()
            XCTAssertTrue(controller.canSeek)
            await controller.seek(to: 30)

            await controller.stop()
            XCTAssertFalse(controller.canSeek)
            await controller.seek(to: 40)
        }
        XCTAssertEqual(engine.preparedIDs, queue.map(\.id))
        XCTAssertEqual(engine.seekPositions, [20, 30, 20, 30, 20, 30])
    }

    @MainActor
    func testPreparedSessionRespectsEngineSeekCapability() async {
        let engine = PlaybackEngineSpy()
        engine.canSeek = false
        let controller = PlaybackController(engine: engine)
        await controller.replaceQueue(with: [item(1)])
        await controller.play()

        XCTAssertEqual(controller.status, .playing)
        XCTAssertFalse(controller.canSeek)
        await controller.seek(to: 20)
        XCTAssertTrue(engine.seekPositions.isEmpty)
    }

    @MainActor
    func testSupportedSeekFailureAllowsFreshPrepareAndAnotherTrack() async {
        let engine = PlaybackEngineSpy()
        let controller = PlaybackController(engine: engine)
        await controller.replaceQueue(with: [item(1), item(2)])
        await controller.play()
        engine.seekError = PlaybackTestError.seekFailed

        await controller.seek(to: 60)
        guard case .failed = controller.status else {
            return XCTFail("Expected failed seek state")
        }

        engine.seekError = nil
        await controller.play()
        XCTAssertEqual(engine.preparedIDs, ["item-1", "item-1"])
        XCTAssertEqual(controller.status, .playing)

        await controller.selectNext(autoplay: true)
        XCTAssertEqual(controller.currentItem?.id, "item-2")
        XCTAssertEqual(controller.status, .playing)
    }

    @MainActor
    func testLibraryAssetIsResolvedLazilyAndPreparedOnlyOnce() async {
        let engine = PlaybackEngineSpy()
        let reference = PlaybackAssetReference(
            source: .local,
            providerItemID: "local-item",
            displayName: "LOCAL"
        )
        let resolvedURL = URL(fileURLWithPath: "/tmp/resolved.flac")
        let resolver = PlaybackAssetResolverSpy(
            sources: [reference: .localFile(resolvedURL)]
        )
        let controller = PlaybackController(
            engine: engine,
            assetResolver: resolver
        )
        let unresolvedItem = PlaybackQueueItem(
            id: "item-1",
            track: item(1).track,
            source: .libraryAsset(reference)
        )

        await controller.replaceQueue(with: [unresolvedItem])

        XCTAssertTrue(resolver.references.isEmpty)
        await controller.play()
        XCTAssertEqual(resolver.references, [reference])
        XCTAssertEqual(engine.preparedSources, [.localFile(resolvedURL)])
        XCTAssertEqual(controller.queue.first?.source, .libraryAsset(reference))

        await controller.pause()
        await controller.play()
        XCTAssertEqual(resolver.references, [reference])
        XCTAssertEqual(engine.preparedSources, [.localFile(resolvedURL)])
    }

    @MainActor
    func testRemoteLibraryAssetIsResolvedLazily() async throws {
        let engine = PlaybackEngineSpy()
        let reference = PlaybackAssetReference(
            source: .navidrome,
            providerItemID: "remote-song",
            displayName: "NAVIDROME"
        )
        let byteSource = try HTTPRandomAccessByteSource(
            baseRequest: URLRequest(
                url: URL(string: "https://example.invalid/rest/stream")!
            ),
            length: 1
        )
        let remoteAsset = RemotePlaybackAsset(
            source: .navidrome,
            providerItemID: "remote-song",
            displayName: "NAVIDROME",
            mediaSize: 1,
            suffix: "flac",
            contentType: "audio/flac",
            byteSourceProvider: ControllerRemoteByteSourceProviderStub(
                source: byteSource
            )
        )
        let resolver = PlaybackAssetResolverSpy(
            sources: [reference: .remoteAudio(remoteAsset)]
        )
        let controller = PlaybackController(
            engine: engine,
            assetResolver: resolver
        )
        let unresolvedItem = PlaybackQueueItem(
            id: "remote-item",
            track: item(1).track,
            source: .libraryAsset(reference)
        )

        await controller.replaceQueue(with: [unresolvedItem])
        await controller.play()

        XCTAssertEqual(resolver.references, [reference])
        XCTAssertEqual(
            engine.preparedSources,
            [.remoteAudio(remoteAsset)]
        )
        byteSource.cancel()
    }

    @MainActor
    func testStaleAssetResolutionDoesNotStopNewerQueue() async {
        let engine = PlaybackEngineSpy()
        let resolver = SuspendedPlaybackAssetResolver()
        let reference = PlaybackAssetReference(
            source: .local,
            providerItemID: "delayed-item",
            displayName: "LOCAL"
        )
        let controller = PlaybackController(
            engine: engine,
            assetResolver: resolver
        )
        let delayedItem = PlaybackQueueItem(
            id: "delayed",
            track: item(1).track,
            source: .libraryAsset(reference)
        )

        await controller.replaceQueue(with: [delayedItem])
        let stalePlay = Task { @MainActor in
            await controller.play()
        }
        await eventually { resolver.hasPendingResolution }

        await controller.replaceQueue(with: [item(2)])
        let stopCountAfterReplacement = engine.stopCount
        resolver.resolve(with: .localFile(
            URL(fileURLWithPath: "/tmp/delayed.flac")
        ))
        await stalePlay.value

        XCTAssertTrue(engine.preparedIDs.isEmpty)
        XCTAssertEqual(engine.stopCount, stopCountAfterReplacement)
        XCTAssertEqual(controller.currentItem?.id, "item-2")
    }

    @MainActor
    func testStaleEnginePreparationDoesNotStopNewerPlayback() async {
        await assertStaleEngineOperationDoesNotStopNewerPlayback { engine, suspend in
            engine.beforePrepareReturns = suspend
        }
    }

    @MainActor
    func testStaleEnginePlayDoesNotStopNewerPlayback() async {
        await assertStaleEngineOperationDoesNotStopNewerPlayback { engine, suspend in
            engine.beforePlayReturns = suspend
        }
    }

    @MainActor
    private func assertStaleEngineOperationDoesNotStopNewerPlayback(
        suspendOperation: (PlaybackEngineSpy, @escaping @MainActor () async -> Void) -> Void
    ) async {
        let engine = PlaybackEngineSpy()
        let controller = PlaybackController(engine: engine)
        var oldOperation: CheckedContinuation<Void, Never>?
        suspendOperation(engine) {
            await withCheckedContinuation { oldOperation = $0 }
        }
        await controller.replaceQueue(with: [item(1)])
        let oldPlay = Task { await controller.play() }
        await eventually { oldOperation != nil }
        guard let oldOperation else {
            oldPlay.cancel()
            return
        }

        oldPlay.cancel()
        engine.beforePrepareReturns = nil
        engine.beforePlayReturns = nil
        await controller.replaceQueue(with: [item(2)])
        await controller.play()
        let stopCount = engine.stopCount
        oldOperation.resume()
        await oldPlay.value

        XCTAssertEqual(engine.stopCount, stopCount)
        XCTAssertEqual(controller.currentItem?.id, "item-2")
        XCTAssertEqual(controller.status, .playing)
    }

    @MainActor
    private func item(
        _ number: Int,
        duration: TimeInterval? = 180,
        releaseID: String = "release"
    ) -> PlaybackQueueItem {
        PlaybackQueueItem(
            id: "item-\(number)",
            track: PlaybackTrack(
                id: "track-\(number)",
                releaseTrackID: "release-track-\(number)",
                recordingID: "recording-\(number)",
                releaseID: releaseID,
                title: "Track \(number)",
                artist: "Artist",
                albumTitle: "Album",
                duration: duration,
                artworkData: nil
            ),
            source: .localFile(
                URL(fileURLWithPath: "/tmp/track-\(number).flac")
            )
        )
    }

    @MainActor
    private func remoteAsset(
        id: String,
        suffix: String,
        contentType: String
    ) throws -> (
        asset: RemotePlaybackAsset,
        source: HTTPRandomAccessByteSource
    ) {
        let source = try HTTPRandomAccessByteSource(
            baseRequest: URLRequest(
                url: URL(string: "https://example.invalid/rest/stream")!
            ),
            length: 1
        )
        return (
            RemotePlaybackAsset(
                source: .navidrome,
                providerItemID: id,
                displayName: "NAVIDROME",
                mediaSize: 1,
                suffix: suffix,
                contentType: contentType,
                byteSourceProvider: ControllerRemoteByteSourceProviderStub(
                    source: source
                )
            ),
            source
        )
    }

}

@MainActor
private final class PlaybackEngineSpy: PlaybackEngine, PlaybackVolumeControlling {
    var eventHandler: ((PlaybackEngineEvent) -> Void)?
    var canSeek = true
    var isSystemAudioActive = true
    var microphoneCaptureChanges: [Bool] = []
    var preparedIDs: [String] = []
    var preparedSources: [PlaybackSource] = []
    var beforePrepareReturns: (@MainActor () async -> Void)?
    var beforePlayReturns: (@MainActor () async -> Void)?
    var playCount = 0
    var pauseCount = 0
    var stopCount = 0
    var restoreCount = 0
    var seekPositions: [TimeInterval] = []
    var seekError: Error?
    var canControlVolume = false
    var stubbedVolumeState: PlaybackVolumeState?
    var volumeLevels: [Double] = []
    var muteStates: [Bool] = []
    var beforeMuteReturns: (() async -> Void)?
    var signalMeteringRequests: [Bool] = []

    func setSignalMeteringEnabled(_ enabled: Bool) {
        signalMeteringRequests.append(enabled)
    }

    func setMicrophoneCaptureActive(_ active: Bool) {
        microphoneCaptureChanges.append(active)
    }

    func prepare(_ item: PlaybackQueueItem) async throws {
        preparedIDs.append(item.id)
        preparedSources.append(item.source)
        eventHandler?(.prepared(
            duration: item.track.duration,
            audioFormat: item.track.audioFormat
        ))
        await beforePrepareReturns?()
    }

    func play() async throws {
        playCount += 1
        eventHandler?(.started)
        await beforePlayReturns?()
    }

    func pause() async {
        pauseCount += 1
        eventHandler?(.paused)
    }

    func stop() async {
        stopCount += 1
    }

    func seek(to position: TimeInterval) async throws {
        if let seekError { throw seekError }
        seekPositions.append(position)
    }

    func restoreOutputConfiguration() {
        restoreCount += 1
    }

    func outputVolumeState() async throws -> PlaybackVolumeState? {
        stubbedVolumeState
    }

    func setOutputVolume(_ level: Double) async throws -> PlaybackVolumeState? {
        volumeLevels.append(level)
        return stubbedVolumeState
    }

    func setOutputMuted(_ isMuted: Bool) async throws -> PlaybackVolumeState? {
        muteStates.append(isMuted)
        let response = stubbedVolumeState
        await beforeMuteReturns?()
        return response
    }

    func emit(_ event: PlaybackEngineEvent) {
        eventHandler?(event)
    }
}

private enum PlaybackTestError: Error {
    case seekFailed
}

@MainActor
private final class PlaybackAssetResolverSpy: PlaybackAssetResolving {
    let sources: [PlaybackAssetReference: PlaybackSource]
    var references = [PlaybackAssetReference]()

    init(sources: [PlaybackAssetReference: PlaybackSource]) {
        self.sources = sources
    }

    func resolvePlaybackAsset(
        _ reference: PlaybackAssetReference
    ) async throws -> PlaybackSource {
        references.append(reference)
        guard let source = sources[reference] else {
            throw PlaybackAssetResolutionError.assetUnavailable
        }
        return source
    }
}

@MainActor
private final class SuspendedPlaybackAssetResolver: PlaybackAssetResolving {
    private var continuation: CheckedContinuation<PlaybackSource, Error>?

    var hasPendingResolution: Bool {
        continuation != nil
    }

    func resolvePlaybackAsset(
        _ reference: PlaybackAssetReference
    ) async throws -> PlaybackSource {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
        }
    }

    func resolve(with source: PlaybackSource) {
        continuation?.resume(returning: source)
        continuation = nil
    }
}

@MainActor
private final class ControllerRemoteByteSourceProviderStub:
    RemoteAudioByteSourceProviding
{
    private let source: HTTPRandomAccessByteSource

    init(source: HTTPRandomAccessByteSource) {
        self.source = source
    }

    func makeByteSource() throws -> HTTPRandomAccessByteSource {
        source
    }
}
