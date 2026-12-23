import XCTest
@testable import MusiCards

@MainActor
final class ClassicalMetadataStoreTests: XCTestCase {
    func testReleaseWorkCreditAvoidsSeparateComposerRequests() async throws {
        // The nested recording and work relation from the live Become Desert lookup.
        let fixture = Data("""
        {"id":"987f3e2d-22a6-4a4f-b840-c80c26b8b91a","title":"Become Desert","media":[
          {"tracks":[{"title":"Become Desert","recording":{
            "id":"d90bc0ff-c7d9-4c09-a12b-d46f46f7281d","relations":[
              {"type":"performance","work":{"id":"b6cb19ec-08d3-4563-9e82-9562e5cab030",
                "title":"Become Desert","relations":[
                  {"type":"composer","artist":{"name":"John Luther Adams","id":"96681463-98e2-4032-9728-5fbb7b002427"}}
                ]}}
            ]}}]}
        ]}
        """.utf8)
        let musicBrainz = MusicBrainzService(
            rateLimiter: RateLimiter(minimumInterval: 0), retryDelays: [],
            requestExecutor: { request in
                let url = try XCTUnwrap(request.url)
                let inc = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first { $0.name == "inc" }?.value?.split(separator: "+") ?? []
                XCTAssertTrue(inc.contains("work-rels"))
                XCTAssertTrue(inc.contains("work-level-rels"))
                return (fixture, try XCTUnwrap(HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: nil, headerFields: nil
                )))
            }
        )
        let release = try await musicBrainz.loadRelease(id: "987f3e2d-22a6-4a4f-b840-c80c26b8b91a")
        let tracks = try XCTUnwrap(release.media?.first?.tracks)
        let service = ClassicalTrackMetadataStub()
        let store = ClassicalMetadataStore(service: service)

        await store.preload(for: tracks)

        XCTAssertEqual(store.composerName(for: tracks.first?.recording?.id), "John Luther Adams")
        XCTAssertTrue(service.recordingIDs.isEmpty)
        XCTAssertTrue(service.workIDs.isEmpty)
    }

    func testRecordingWorkCreditAvoidsSeparateWorkRequest() async {
        let service = ClassicalTrackMetadataStub()
        service.recordingWork = MBWorkReference(
            id: "work", relations: Self.workWithComposer.relations
        )
        let store = ClassicalMetadataStore(service: service)

        await store.preload(for: [track("recording")])

        XCTAssertEqual(store.composerName(for: "recording"), "Composer")
        XCTAssertEqual(service.recordingIDs, ["recording"])
        XCTAssertTrue(service.workIDs.isEmpty)
    }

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

        await eventually { !details.isLoading("second") }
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
    var recordingWork = MBWorkReference(id: "work")
    private(set) var recordingIDs: [String] = []
    private(set) var workIDs: [String] = []

    func fetchRecording(id: String) async throws -> MBRecording {
        recordingIDs.append(id)
        didFetchRecording?(id)
        return MBRecording(
            id: id,
            relations: [MBRelation(type: "performance", work: recordingWork)]
        )
    }

    func fetchWork(id: String) async throws -> MBWork {
        workIDs.append(id)
        return try await XCTUnwrap(loadWork)()
    }
}
