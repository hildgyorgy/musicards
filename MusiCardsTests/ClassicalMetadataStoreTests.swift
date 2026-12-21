import XCTest
@testable import MusiCards

@MainActor
final class ClassicalMetadataStoreTests: XCTestCase {
    func testFailedWorkCanBeRetriedWithoutResolvingRecordingAgain() async {
        let service = ClassicalTrackMetadataStub()
        service.loadWork = {
            throw MusicBrainzServiceError.serverUnavailable(statusCode: 503)
        }
        let store = ClassicalMetadataStore(service: WorkCachingTrackDetailService(service: service))
        let tracks = [track("recording"), track("same-work")]

        await store.preload(for: tracks)
        XCTAssertNil(store.composerName(for: "recording"))
        XCTAssertEqual(store.failedRecordingIDs, ["recording", "same-work"])
        XCTAssertEqual(service.workIDs, ["work"])

        service.loadWork = { Self.workWithComposer }
        await store.preload(for: tracks)

        XCTAssertEqual(store.composerName(for: "recording"), "Composer")
        XCTAssertEqual(store.composerName(for: "same-work"), "Composer")
        XCTAssertTrue(store.failedRecordingIDs.isEmpty)
        XCTAssertEqual(service.recordingIDs, ["recording", "same-work"])
        XCTAssertEqual(service.workIDs, ["work", "work"])
    }

    func testCancelledReleaseStopsItsBatchAndCanReuseTheWorkOnReturn() async {
        let service = ClassicalTrackMetadataStub()
        let started = expectation(description: "Work lookup started")
        var pending: CheckedContinuation<MBWork, Never>?
        service.loadWork = {
            await withCheckedContinuation {
                pending = $0
                started.fulfill()
            }
        }
        let store = ClassicalMetadataStore(service: WorkCachingTrackDetailService(service: service))
        let original = Task {
            await store.preload(for: [track("first"), track("second")])
        }
        await fulfillment(of: [started], timeout: 2)

        original.cancel()
        let inFlightWork = pending
        service.loadWork = { Self.workWithComposer }
        inFlightWork?.resume(returning: Self.workWithComposer)
        await original.value
        XCTAssertNil(store.composerName(for: "first"))
        XCTAssertTrue(store.failedRecordingIDs.isEmpty)
        XCTAssertEqual(service.recordingIDs, ["first"])

        await store.preload(for: [track("first"), track("second")])
        XCTAssertEqual(store.composerName(for: "first"), "Composer")
        XCTAssertEqual(store.composerName(for: "second"), "Composer")
        XCTAssertEqual(service.recordingIDs, ["first", "second"])
        XCTAssertEqual(service.workIDs, ["work"])
    }

    func testComposerPreloadAndTrackDetailsShareTheInFlightWork() async {
        let service = ClassicalTrackMetadataStub()
        let started = expectation(description: "Work lookup started")
        let detailRecordingStarted = expectation(description: "Track details reached the recording lookup")
        var pending: CheckedContinuation<MBWork, Never>?
        service.loadWork = {
            await withCheckedContinuation {
                pending = $0
                started.fulfill()
            }
        }
        service.didFetchRecording = { id in
            if id == "second" { detailRecordingStarted.fulfill() }
        }
        let metadata = WorkCachingTrackDetailService(service: service)
        let composers = ClassicalMetadataStore(service: metadata)
        let details = TrackDetailStore(service: metadata)
        let preload = Task { await composers.preload(for: [track("first")]) }
        await fulfillment(of: [started], timeout: 2)

        details.fetchIfNeeded(recordingID: "second")
        await fulfillment(of: [detailRecordingStarted], timeout: 2)
        let inFlightWork = pending
        service.loadWork = { Self.workWithComposer }
        inFlightWork?.resume(returning: Self.workWithComposer)
        await preload.value

        for _ in 0..<100 where details.isLoading("second") { await Task.yield() }
        XCTAssertEqual(composers.composerName(for: "first"), "Composer")
        XCTAssertEqual(details.data(for: "second")?.creators.first?.artists.first?.name, "Composer")
        XCTAssertEqual(service.workIDs, ["work"])
    }

    func testSuccessfulWorkWithoutComposerIsAlsoCached() async {
        let service = ClassicalTrackMetadataStub()
        service.loadWork = { MBWork(id: "work", title: "Work") }
        let store = ClassicalMetadataStore(service: WorkCachingTrackDetailService(service: service))
        let tracks = [track("one"), track("two")]

        await store.preload(for: tracks)
        await store.preload(for: tracks)

        XCTAssertTrue(store.composerNames.isEmpty)
        XCTAssertTrue(store.failedRecordingIDs.isEmpty)
        XCTAssertEqual(service.recordingIDs, ["one", "two"])
        XCTAssertEqual(service.workIDs, ["work"])
    }

    private func track(_ recordingID: String) -> MBTrack {
        MBTrack(title: recordingID, recording: MBRecording(id: recordingID))
    }

    private static let workWithComposer = MBWork(
        id: "work", title: "Work",
        relations: [MBRelation(type: "composer", artist: MBArtist(id: "artist", name: "Composer"))]
    )
}

@MainActor
private final class ClassicalTrackMetadataStub: TrackDetailServing {
    var loadWork: (() async throws -> MBWork)?
    var didFetchRecording: ((String) -> Void)?
    private(set) var recordingIDs: [String] = []
    private(set) var workIDs: [String] = []

    func fetchRecording(id: String) async throws -> MBRecording {
        recordingIDs.append(id)
        didFetchRecording?(id)
        return MBRecording(
            id: id,
            relations: [MBRelation(type: "performance", work: MBWorkReference(id: "work"))]
        )
    }

    func fetchWork(id: String) async throws -> MBWork {
        workIDs.append(id)
        return try await XCTUnwrap(loadWork)()
    }
}
