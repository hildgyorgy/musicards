#if DEBUG
import Foundation
import XCTest
@testable import MusiCards

final class HTTPRandomAccessByteSourceTests: XCTestCase {
    func testTransientFailuresRetryOneSharedChunkAndReturnItsBytes() async throws {
        let loader = RangeLoaderStub(length: 1_024, outcomes: [.networkError(.networkConnectionLost), .status(503)])
        let backoff = RangeBackoffProbe()
        let source = try makeSource(loader: loader, retrySleeper: { await backoff.record($0) })

        async let first = detachedRead(source, offset: 0, count: 16)
        async let second = detachedRead(source, offset: 40, count: 16)
        let (firstBytes, secondBytes) = try await (first, second)

        XCTAssertEqual(firstBytes, expectedData(offset: 0, count: 16))
        XCTAssertEqual(secondBytes, expectedData(offset: 40, count: 16))
        let requestCount = await loader.requestCount()
        XCTAssertEqual(requestCount, 3)
        let delays = await backoff.delays
        XCTAssertEqual(delays, [.milliseconds(250), .milliseconds(750)])
        XCTAssertEqual(source.statistics.rangeRequestCount, 3)
        let diagnostics = source.takeQualityDiagnostics()
        XCTAssertEqual(diagnostics.completedCount, 1)
        XCTAssertEqual(diagnostics.failureCount, 0)
    }

    func testPersistentTransientFailureStopsAfterThreeAttemptsWithPlaybackMessage() async throws {
        let loader = RangeLoaderStub(length: 1_024, outcomes: [
            .networkError(.timedOut), .status(502), .status(504)
        ])
        let source = try makeSource(loader: loader, retrySleeper: { _ in })

        do {
            _ = try await detachedRead(source, offset: 0, count: 16)
            XCTFail("Expected retries to be exhausted")
        } catch {
            XCTAssertEqual(error as? HTTPRandomAccessByteSourceError, .connectionRetriesExhausted)
            XCTAssertTrue(PlaybackFailure(error).message.contains("Check your connection"))
        }
        let requestCount = await loader.requestCount()
        XCTAssertEqual(requestCount, 3)
        XCTAssertEqual(source.takeQualityDiagnostics().failureCount, 1)
    }

    func testUnauthorizedRangeIsNotRetried() async throws {
        let loader = RangeLoaderStub(length: 1_024, outcomes: [.status(401)])
        let source = try makeSource(loader: loader, retrySleeper: { _ in })
        do {
            _ = try await detachedRead(source, offset: 0, count: 16)
            XCTFail("Expected authorization error")
        } catch {
            XCTAssertEqual(error as? HTTPRandomAccessByteSourceError, .unexpectedStatus(401))
        }
        let requestCount = await loader.requestCount()
        XCTAssertEqual(requestCount, 1)
    }

    func testCancellationDuringRetryBackoffStopsTheRetryAndWakesTheReader() async throws {
        let loader = RangeLoaderStub(length: 1_024, outcomes: [.status(503)])
        let backoff = RangeBackoffProbe()
        let source = try makeSource(loader: loader, retrySleeper: { duration in
            await backoff.record(duration)
            do {
                try await Task.sleep(for: .seconds(20))
            } catch is CancellationError {
                await backoff.recordCancellation()
                throw CancellationError()
            }
        })
        let reader = Task { try await detachedRead(source, offset: 0, count: 16) }
        await waitUntil { await backoff.delays.count == 1 }
        source.cancel()

        do {
            _ = try await reader.value
            XCTFail("Expected the reader to be cancelled")
        } catch {
            XCTAssertEqual(error as? HTTPRandomAccessByteSourceError, .cancelled)
        }
        await waitUntil { await backoff.wasCancelled }
        let requestCount = await loader.requestCount()
        XCTAssertEqual(requestCount, 1)
    }

    func testRetryCannotExceedTemporarySeekBudget() async throws {
        let loader = RangeLoaderStub(length: 1_024, outcomes: [.networkError(.networkConnectionLost)])
        let source = try makeSource(loader: loader, retrySleeper: { _ in })
        source.beginTemporaryNetworkBudget(additionalBytes: 256)

        do {
            _ = try await detachedRead(source, offset: 0, count: 16)
            XCTFail("Expected the retry to respect the seek budget")
        } catch {
            XCTAssertEqual(error as? HTTPRandomAccessByteSourceError, .networkLimitExceeded)
        }
        let requestCount = await loader.requestCount()
        XCTAssertEqual(requestCount, 1)

        source.endTemporaryNetworkBudget()
        let bytes = try await detachedRead(source, offset: 0, count: 16)
        XCTAssertEqual(bytes, expectedData(offset: 0, count: 16))
    }

    func testNearbyReadsReuseCachedChunks() async throws {
        let loader = RangeLoaderStub(length: 1_024)
        let source = try makeSource(loader: loader)

        let first = try await detachedRead(source, offset: 10, count: 20)
        let nearby = try await detachedRead(source, offset: 20, count: 20)
        let crossing = try await detachedRead(source, offset: 250, count: 20)

        XCTAssertEqual(first, expectedData(offset: 10, count: 20))
        XCTAssertEqual(nearby, expectedData(offset: 20, count: 20))
        XCTAssertEqual(crossing, expectedData(offset: 250, count: 20))
        let requestCount = await loader.requestCount()
        XCTAssertEqual(requestCount, 2)
        XCTAssertEqual(source.statistics.rangeRequestCount, 2)
        XCTAssertEqual(source.statistics.networkByteCount, 512)
        #if DEBUG
        XCTAssertEqual(source.rangeTrace, [
            HTTPRangeAccessTrace(start: 0, end: 255, statusCode: 206, byteCount: 256),
            HTTPRangeAccessTrace(start: 256, end: 511, statusCode: 206, byteCount: 256)
        ])
        #endif
        let quality = source.takeQualityDiagnostics()
        XCTAssertEqual(quality.completedCount, 2)
        XCTAssertEqual(quality.failureCount, 0)
        XCTAssertGreaterThanOrEqual(quality.maximumMilliseconds, 0)
        XCTAssertEqual(source.takeQualityDiagnostics().completedCount, 0)
    }

    func testConcurrentReadsCoalesceTheSameChunkLoad() async throws {
        let loader = RangeLoaderStub(
            length: 1_024,
            delayNanoseconds: 100_000_000
        )
        let source = try makeSource(loader: loader)

        async let first = detachedRead(source, offset: 40, count: 16)
        async let second = detachedRead(source, offset: 80, count: 16)
        let values = try await (first, second)

        XCTAssertEqual(values.0, expectedData(offset: 40, count: 16))
        XCTAssertEqual(values.1, expectedData(offset: 80, count: 16))
        let requestCount = await loader.requestCount()
        XCTAssertEqual(requestCount, 1)
        XCTAssertEqual(source.statistics.rangeRequestCount, 1)
        XCTAssertGreaterThanOrEqual(
            source.takeQualityDiagnostics().maximumMilliseconds,
            50
        )
    }

    func testSlowRangeIsCountedOnceAndIntervalResets() async throws {
        let loader = RangeLoaderStub(
            length: 1_024,
            delayNanoseconds: 550_000_000
        )
        let source = try makeSource(loader: loader)

        _ = try await detachedRead(source, offset: 0, count: 16)

        let quality = source.takeQualityDiagnostics()
        XCTAssertEqual(quality.completedCount, 1)
        XCTAssertEqual(quality.slowCount, 1)
        XCTAssertGreaterThanOrEqual(quality.minimumMilliseconds, 500)
        XCTAssertEqual(source.takeQualityDiagnostics().slowCount, 0)
    }

    func testCancellationWakesBlockedSynchronousReader() async throws {
        let loader = RangeLoaderStub(
            length: 1_024,
            delayNanoseconds: 5_000_000_000
        )
        let source = try makeSource(loader: loader)
        let readTask = Task.detached {
            try source.read(offset: 0, count: 16)
        }

        await waitUntil { await loader.requestCount() == 1 }
        source.cancel()

        do {
            _ = try await readTask.value
            XCTFail("The cancelled source unexpectedly returned data")
        } catch {
            XCTAssertEqual(
                error as? HTTPRandomAccessByteSourceError,
                .cancelled
            )
        }
    }

    func testNetworkSafetyLimitPreventsWholeResourceFetch() async throws {
        let loader = RangeLoaderStub(length: 1_024)
        let source = try makeSource(
            loader: loader,
            maximumNetworkByteCount: 256
        )

        _ = try await detachedRead(source, offset: 0, count: 16)
        do {
            _ = try await detachedRead(source, offset: 300, count: 16)
            XCTFail("A second chunk should exceed the proof safety limit")
        } catch {
            XCTAssertEqual(
                error as? HTTPRandomAccessByteSourceError,
                .networkLimitExceeded
            )
        }
        let requestCount = await loader.requestCount()
        XCTAssertEqual(requestCount, 1)
    }

    func testTemporarySeekBudgetIsBoundedAndCanBeReleased() async throws {
        let loader = RangeLoaderStub(length: 1_024)
        let source = try makeSource(loader: loader)

        _ = try await detachedRead(source, offset: 0, count: 16)
        source.beginTemporaryNetworkBudget(additionalBytes: 256)
        _ = try await detachedRead(source, offset: 300, count: 16)

        do {
            _ = try await detachedRead(source, offset: 600, count: 16)
            XCTFail("A third chunk should exceed the temporary seek budget")
        } catch {
            XCTAssertEqual(
                error as? HTTPRandomAccessByteSourceError,
                .networkLimitExceeded
            )
        }

        source.endTemporaryNetworkBudget()
        let resumed = try await detachedRead(source, offset: 600, count: 16)
        XCTAssertEqual(resumed, expectedData(offset: 600, count: 16))
        let requestCount = await loader.requestCount()
        XCTAssertEqual(requestCount, 3)
    }

    func testMismatchedContentRangeIsRejected() async throws {
        let loader = RangeLoaderStub(
            length: 1_024,
            contentRangeOffset: 1
        )
        let source = try makeSource(loader: loader)

        do {
            _ = try await detachedRead(source, offset: 0, count: 16)
            XCTFail("A mismatched Content-Range should be rejected")
        } catch {
            guard case .invalidContentRange =
                    error as? HTTPRandomAccessByteSourceError else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        let quality = source.takeQualityDiagnostics()
        XCTAssertEqual(quality.completedCount, 1)
        XCTAssertEqual(quality.failureCount, 1)
        let requestCount = await loader.requestCount()
        XCTAssertEqual(requestCount, 1)
    }

    func testDistinguishesNavidromeAPIErrorsFromIgnoredRange() async throws {
        let json = Data(#"{"subsonic-response":{"status":"failed","error":{"code":70,"message":"server detail"}}}"#.utf8)
        try await assertRangeError(
            HTTPRangeLoadResult(statusCode: 200, contentRange: nil, data: json, exceededLimit: false),
            expected: .navidromeAPIError(code: 70)
        )
        try await assertRangeError(
            HTTPRangeLoadResult(statusCode: 200, contentRange: nil, data: Data(json.prefix(17)),
                                exceededLimit: true, mimeType: "application/json"),
            expected: .navidromeAPIError(code: nil)
        )
        try await assertRangeError(
            HTTPRangeLoadResult(statusCode: 200, contentRange: nil, data: Data(repeating: 0, count: 257),
                                exceededLimit: true, mimeType: "audio/flac"),
            expected: .rangeUnsupported
        )
    }

    func testDetectsChangedLengthFromPartialAndUnsatisfiedRanges() async throws {
        for (total, end) in [(2_048, 255), (128, 127)] {
            try await assertRangeError(
                HTTPRangeLoadResult(statusCode: 206, contentRange: "bytes 0-\(end)/\(total)",
                                    data: Data(repeating: 0, count: end + 1), exceededLimit: false),
                expected: .fileSizeMismatch(actual: Int64(total))
            )
        }
        try await assertRangeError(
            HTTPRangeLoadResult(statusCode: 416, contentRange: "bytes */128", data: Data(), exceededLimit: false),
            offset: 256, expected: .fileSizeMismatch(actual: 128)
        )
        try await assertRangeError(
            HTTPRangeLoadResult(statusCode: 416, contentRange: "bytes */1024", data: Data(), exceededLimit: false),
            offset: 256, expected: .unexpectedStatus(416)
        )
    }

    private func assertRangeError(
        _ result: HTTPRangeLoadResult, offset: Int64 = 0, expected: HTTPRandomAccessByteSourceError
    ) async throws {
        let source = try HTTPRandomAccessByteSource(
            baseRequest: URLRequest(url: URL(string: "https://example.invalid/rest/stream")!),
            length: 1_024, loader: FixedRangeResult(result), chunkSize: 256
        )
        do {
            _ = try await detachedRead(source, offset: offset, count: 1)
            XCTFail("Expected \(expected)")
        } catch {
            XCTAssertEqual(error as? HTTPRandomAccessByteSourceError, expected)
        }
        XCTAssertEqual(source.statistics.rangeRequestCount, 1)
    }

    private func makeSource(
        loader: RangeLoaderStub,
        maximumNetworkByteCount: Int64 = .max,
        retrySleeper: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) throws -> HTTPRandomAccessByteSource {
        try HTTPRandomAccessByteSource(
            baseRequest: URLRequest(
                url: URL(string: "https://example.invalid/rest/stream")!
            ),
            length: 1_024,
            loader: loader,
            chunkSize: 256,
            maximumCachedChunkCount: 2,
            maximumNetworkByteCount: maximumNetworkByteCount,
            retrySleeper: retrySleeper
        )
    }

    private func expectedData(offset: Int, count: Int) -> Data {
        Data((offset..<(offset + count)).map { UInt8($0 % 251) })
    }

    private func waitUntil(
        _ predicate: @escaping @Sendable () async -> Bool
    ) async {
        for _ in 0..<200 {
            if await predicate() { return }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("The expected asynchronous state did not arrive")
    }
}

private nonisolated struct FixedRangeResult: HTTPRangeLoading {
    let result: HTTPRangeLoadResult

    init(_ result: HTTPRangeLoadResult) { self.result = result }

    func load(request: URLRequest, start: Int64, end: Int64) async throws -> HTTPRangeLoadResult { result }
}

private func detachedRead(
    _ source: HTTPRandomAccessByteSource,
    offset: Int64,
    count: Int
) async throws -> Data {
    try await Task.detached {
        try source.read(offset: offset, count: count)
    }.value
}

private actor RangeLoaderStub: HTTPRangeLoading {
    enum Outcome: Sendable {
        case networkError(URLError.Code)
        case status(Int)
    }

    private let length: Int64
    private let delayNanoseconds: UInt64
    private let contentRangeOffset: Int64
    private var outcomes: [Outcome]
    private var requests = [(Int64, Int64)]()

    init(
        length: Int64,
        delayNanoseconds: UInt64 = 0,
        contentRangeOffset: Int64 = 0,
        outcomes: [Outcome] = []
    ) {
        self.length = length
        self.delayNanoseconds = delayNanoseconds
        self.contentRangeOffset = contentRangeOffset
        self.outcomes = outcomes
    }

    func load(
        request: URLRequest,
        start: Int64,
        end: Int64
    ) async throws -> HTTPRangeLoadResult {
        requests.append((start, end))
        if delayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: delayNanoseconds)
        }
        if !outcomes.isEmpty {
            switch outcomes.removeFirst() {
            case .networkError(let code):
                throw URLError(code)
            case .status(let status):
                return HTTPRangeLoadResult(statusCode: status, contentRange: nil, data: Data(), exceededLimit: false)
            }
        }
        let data = Data(
            (start...end).map { UInt8(Int($0) % 251) }
        )
        return HTTPRangeLoadResult(
            statusCode: 206,
            contentRange: "bytes \(start + contentRangeOffset)-\(end + contentRangeOffset)/\(length)",
            data: data,
            exceededLimit: false
        )
    }

    func requestCount() -> Int {
        requests.count
    }
}

private actor RangeBackoffProbe {
    private(set) var delays: [Duration] = []
    private(set) var wasCancelled = false

    func record(_ delay: Duration) { delays.append(delay) }
    func recordCancellation() { wasCancelled = true }
}
#endif
