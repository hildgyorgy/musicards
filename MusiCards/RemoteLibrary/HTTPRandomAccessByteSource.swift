import Foundation
import os

nonisolated struct NavidromeHTTPContentRange: Equatable, Sendable {
    let start: Int64
    let end: Int64
    let total: Int64?

    static func parse(_ value: String?) -> Self? {
        guard let value else { return nil }
        let pieces = value.split(separator: " ", maxSplits: 1)
        guard pieces.count == 2,
              pieces[0].lowercased() == "bytes" else {
            return nil
        }
        let rangeAndTotal = pieces[1].split(
            separator: "/",
            maxSplits: 1,
            omittingEmptySubsequences: false
        )
        guard rangeAndTotal.count == 2 else { return nil }
        let bounds = rangeAndTotal[0].split(separator: "-", maxSplits: 1)
        guard bounds.count == 2,
              let start = Int64(bounds[0]),
              let end = Int64(bounds[1]),
              start >= 0,
              end >= start else {
            return nil
        }
        let total = rangeAndTotal[1] == "*"
            ? nil : Int64(rangeAndTotal[1])
        if let total, total <= end { return nil }
        return Self(start: start, end: end, total: total)
    }

    static func unsatisfiedLength(_ value: String?) -> Int64? {
        guard let value,
              value.lowercased().hasPrefix("bytes */"),
              let length = Int64(value.dropFirst("bytes */".count)),
              length >= 0 else { return nil }
        return length
    }
}

nonisolated struct HTTPRangeLoadResult: Sendable {
    let statusCode: Int
    let contentRange: String?
    let data: Data
    let exceededLimit: Bool
    var mimeType: String? = nil
}

nonisolated protocol HTTPRangeLoading: Sendable {
    func load(
        request: URLRequest,
        start: Int64,
        end: Int64
    ) async throws -> HTTPRangeLoadResult
}

nonisolated final class URLSessionHTTPRangeLoader: HTTPRangeLoading {
    static let shared = URLSessionHTTPRangeLoader()

    private let delegate = RangeSessionDelegate()
    private let session: URLSession

    private init() {
        let configuration = URLSessionConfiguration.ephemeral
        // Share connections without carrying authentication or cached data
        // from one song or Navidrome profile into another request.
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    func load(
        request baseRequest: URLRequest,
        start: Int64,
        end: Int64
    ) async throws -> HTTPRangeLoadResult {
        try Task.checkCancellation()
        var request = baseRequest
        request.setValue(
            "bytes=\(start)-\(end)",
            forHTTPHeaderField: "Range"
        )
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = min(request.timeoutInterval, 5)

        let task = session.dataTask(with: request)
        let captureLimit = Int(end - start + 1) + 1
        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.register(task, captureLimit: captureLimit, continuation: continuation)
                // Cancellation can arrive before the suspended task is registered.
                if Task.isCancelled {
                    task.cancel()
                } else {
                    task.resume()
                }
            }
        } onCancel: { [delegate] in
            delegate.cancelIfRegistered(task)
        }
        try Task.checkCancellation()
        return result
    }
}

private nonisolated final class RangeSessionDelegate: NSObject, URLSessionDataDelegate, Sendable {
    private struct Read: Sendable {
        let captureLimit: Int
        let continuation: CheckedContinuation<HTTPRangeLoadResult, any Error>
        var response: HTTPURLResponse?
        var data = Data()

        mutating func append(_ block: Data) -> Bool {
            data.append(block.prefix(captureLimit - data.count))
            return data.count == captureLimit
        }

        func complete(error: (any Error)? = nil) {
            if let error {
                continuation.resume(throwing: error)
            } else if let response {
                continuation.resume(returning: HTTPRangeLoadResult(
                    statusCode: response.statusCode,
                    contentRange: response.value(forHTTPHeaderField: "Content-Range"),
                    data: data,
                    exceededLimit: data.count == captureLimit,
                    mimeType: response.mimeType
                ))
            } else {
                continuation.resume(throwing: HTTPRandomAccessByteSourceError.invalidHTTPResponse)
            }
        }
    }

    private let reads = OSAllocatedUnfairLock(initialState: [Int: Read]())

    func register(
        _ task: URLSessionDataTask,
        captureLimit: Int,
        continuation: CheckedContinuation<HTTPRangeLoadResult, any Error>
    ) {
        reads.withLock { $0[task.taskIdentifier] = Read(captureLimit: captureLimit, continuation: continuation) }
    }

    func cancelIfRegistered(_ task: URLSessionDataTask) {
        if reads.withLock({ $0[task.taskIdentifier] != nil }) {
            task.cancel()
        }
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        let id = dataTask.taskIdentifier
        guard let response = response as? HTTPURLResponse else {
            reads.withLock { $0.removeValue(forKey: id) }?.complete(
                error: HTTPRandomAccessByteSourceError.invalidHTTPResponse
            )
            completionHandler(.cancel)
            return
        }
        reads.withLock { $0[id]?.response = response }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let id = dataTask.taskIdentifier
        let oversizedRead = reads.withLock { reads -> Read? in
            // Keep one extra byte to distinguish oversized and exact-size responses.
            guard reads[id]?.append(data) == true else { return nil }
            return reads.removeValue(forKey: id)
        }
        if let oversizedRead {
            dataTask.cancel()
            oversizedRead.complete()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        reads.withLock { $0.removeValue(forKey: task.taskIdentifier) }?.complete(error: error)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(NavidromeRedirectPolicy.allowsRedirect(
            from: task.originalRequest?.url, to: request.url
        ) ? request : nil)
    }
}

#if DEBUG
nonisolated struct HTTPRangeAccessTrace: Equatable, Sendable {
    let start: Int64
    let end: Int64
    let statusCode: Int
    let byteCount: Int

    var summary: String {
        "bytes=\(start)-\(end) status=\(statusCode) bytes=\(byteCount)"
    }
}
#endif

nonisolated struct HTTPRandomAccessStatistics: Equatable, Sendable {
    let rangeRequestCount: Int
    let networkByteCount: Int64
    let cachedByteCount: Int64
}

/// Interval measurements for audio diagnostics. Duration includes the whole
/// range transfer (and task scheduling), not just network round-trip time.
nonisolated struct HTTPRangeQualityDiagnostics: Equatable, Sendable {
    let completedCount: Int
    let failureCount: Int
    let minimumMilliseconds: Double
    let averageMilliseconds: Double
    let maximumMilliseconds: Double
    let slowCount: Int
    let inFlightCount: Int
}

nonisolated enum HTTPRandomAccessByteSourceError:
    LocalizedError, Equatable, Sendable
{
    case invalidLength
    case invalidRead
    case invalidHTTPResponse
    case unexpectedStatus(Int)
    case navidromeAPIError(code: Int?)
    case rangeUnsupported
    case fileSizeMismatch(actual: Int64)
    case invalidContentRange(String?)
    case unexpectedByteCount(expected: Int, actual: Int)
    case connectionRetriesExhausted
    case networkLimitExceeded
    case cancelled

    var errorDescription: String? {
        switch self {
        case .invalidLength:
            "The remote media length is unavailable."
        case .invalidRead:
            "Core Audio requested an invalid remote byte range."
        case .invalidHTTPResponse:
            "The remote media request did not return an HTTP response."
        case .unexpectedStatus(let status):
            "The remote server returned HTTP status \(status) for a byte range."
        case .navidromeAPIError(let code):
            switch code {
            case 40:
                "The Navidrome API rejected the account credentials. Check the connection in Source."
            case 41, 42:
                "The Navidrome API does not accept this connection’s authentication method."
            case 50:
                "The Navidrome API denied access to this track."
            case 70:
                "The Navidrome API could not find this track."
            case .some(let code):
                "The Navidrome API refused to stream this track (error \(code))."
            case nil:
                "The Navidrome API returned an error instead of audio."
            }
        case .rangeUnsupported:
            "The Navidrome server or its proxy did not honor the HTTP Range request required for playback."
        case .fileSizeMismatch:
            "The audio file size on Navidrome differs from the song’s catalog entry. Press Play to retry. If the problem persists, rescan the track in Navidrome."
        case .invalidContentRange:
            "The remote server returned a mismatched Content-Range."
        case .unexpectedByteCount(let expected, let actual):
            "The remote byte range returned \(actual) bytes instead of \(expected)."
        case .connectionRetriesExhausted:
            "Could not read audio from Navidrome after several attempts. Check your connection and press Play to try again."
        case .networkLimitExceeded:
            "Remote seeking exceeded its bounded network-read limit."
        case .cancelled:
            "The remote byte source was cancelled."
        }
    }
}

/// A bounded, in-memory, random-access view of one authenticated HTTP media
/// resource. AudioFile and libFLAC callbacks use synchronous reads on dispatch
/// queues. Coalesced chunk loads perform the network work asynchronously.
nonisolated final class HTTPRandomAccessByteSource: @unchecked Sendable {
    static let seekNetworkByteBudget: Int64 = 4 * 1_024 * 1_024

    private static let retryDelays: [Duration] = [.milliseconds(250), .milliseconds(750)]
    let length: Int64

    private let baseRequest: URLRequest
    private let loader: any HTTPRangeLoading
    private let retrySleeper: @Sendable (Duration) async throws -> Void
    private let chunkSize: Int64
    private let maximumCachedChunkCount: Int
    private let maximumNetworkByteCount: Int64
    private let condition = NSCondition()
    private var cachedChunks = [Int64: Data]()
    private var cacheRecency = [Int64]()
    private var inFlightLoads = [Int64: ChunkLoad]()
    private var isCancelled = false
    private var rangeRequestCount = 0
    private var networkByteCount: Int64 = 0
    private var networkBudgetBytesUsed: Int64 = 0
    private var reservedNetworkByteCount: Int64 = 0
    private var temporaryNetworkByteLimit: Int64?
    #if DEBUG
    private var trace = [HTTPRangeAccessTrace]()
    #endif
    private var qualityCompletedCount = 0
    private var qualityFailureCount = 0
    private var qualityTotalMilliseconds = 0.0
    private var qualityMinimumMilliseconds = Double.infinity
    private var qualityMaximumMilliseconds = 0.0
    private var qualitySlowCount = 0

    init(
        baseRequest: URLRequest,
        length: Int64,
        loader: any HTTPRangeLoading = URLSessionHTTPRangeLoader.shared,
        chunkSize: Int64 = 256 * 1_024,
        maximumCachedChunkCount: Int = 32,
        maximumNetworkByteCount: Int64 = .max,
        retrySleeper: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) throws {
        guard length > 0,
              chunkSize > 0,
              maximumCachedChunkCount > 0,
              maximumNetworkByteCount > 0 else {
            throw HTTPRandomAccessByteSourceError.invalidLength
        }
        self.baseRequest = baseRequest
        self.length = length
        self.loader = loader
        self.retrySleeper = retrySleeper
        self.chunkSize = chunkSize
        self.maximumCachedChunkCount = maximumCachedChunkCount
        self.maximumNetworkByteCount = maximumNetworkByteCount
    }

    func read(offset: Int64, count: Int) throws -> Data {
        guard offset >= 0, count >= 0 else {
            throw HTTPRandomAccessByteSourceError.invalidRead
        }
        guard count > 0, offset < length else { return Data() }

        let endExclusive = min(
            length,
            offset + Int64(count)
        )
        var position = offset
        var result = Data()
        result.reserveCapacity(Int(endExclusive - offset))

        while position < endExclusive {
            try throwIfCancelled()
            let chunkStart = (position / chunkSize) * chunkSize
            let chunk = try loadChunk(start: chunkStart)
            let offsetInChunk = Int(position - chunkStart)
            let available = chunk.count - offsetInChunk
            guard available > 0 else {
                throw HTTPRandomAccessByteSourceError.invalidRead
            }
            let requested = Int(endExclusive - position)
            let copyCount = min(available, requested)
            result.append(
                chunk.subdata(
                    in: offsetInChunk..<(offsetInChunk + copyCount)
                )
            )
            position += Int64(copyCount)
        }
        return result
    }

    func cancel() {
        condition.lock()
        guard !isCancelled else {
            condition.unlock()
            return
        }
        isCancelled = true
        let loads = Array(inFlightLoads.values)
        condition.broadcast()
        condition.unlock()
        loads.forEach { $0.cancel() }
    }

    var statistics: HTTPRandomAccessStatistics {
        condition.withLock {
            HTTPRandomAccessStatistics(
                rangeRequestCount: rangeRequestCount,
                networkByteCount: networkByteCount,
                cachedByteCount: Int64(
                    cachedChunks.values.reduce(0) { $0 + $1.count }
                )
            )
        }
    }

    #if DEBUG
    var rangeTrace: [HTTPRangeAccessTrace] {
        condition.withLock { trace }
    }
    #endif

    func takeQualityDiagnostics() -> HTTPRangeQualityDiagnostics {
        condition.withLock {
            let sample = HTTPRangeQualityDiagnostics(
                completedCount: qualityCompletedCount,
                failureCount: qualityFailureCount,
                minimumMilliseconds: qualityCompletedCount > 0
                    ? qualityMinimumMilliseconds : 0,
                averageMilliseconds: qualityCompletedCount > 0
                    ? qualityTotalMilliseconds / Double(qualityCompletedCount)
                    : 0,
                maximumMilliseconds: qualityMaximumMilliseconds,
                slowCount: qualitySlowCount,
                inFlightCount: inFlightLoads.count
            )
            qualityCompletedCount = 0
            qualityFailureCount = 0
            qualityTotalMilliseconds = 0
            qualityMinimumMilliseconds = .infinity
            qualityMaximumMilliseconds = 0
            qualitySlowCount = 0
            return sample
        }
    }

    func beginTemporaryNetworkBudget(additionalBytes: Int64) {
        condition.withLock {
            temporaryNetworkByteLimit = networkBudgetBytesUsed
                + reservedNetworkByteCount
                + max(additionalBytes, 0)
        }
    }

    func endTemporaryNetworkBudget() {
        condition.withLock { temporaryNetworkByteLimit = nil }
    }

    private func loadChunk(start: Int64) throws -> Data {
        condition.lock()
        if isCancelled {
            condition.unlock()
            throw HTTPRandomAccessByteSourceError.cancelled
        }
        if let cached = cachedChunks[start] {
            touchCache(start)
            condition.unlock()
            return cached
        }
        if let existing = inFlightLoads[start] {
            condition.unlock()
            return try existing.wait()
        }

        let end = min(start + chunkSize, length) - 1
        let load = ChunkLoad()
        let startedAt = DispatchTime.now().uptimeNanoseconds
        inFlightLoads[start] = load
        condition.unlock()

        load.start { [weak self] in
            guard let self else {
                throw HTTPRandomAccessByteSourceError.cancelled
            }
            return try await self.loadWithRetries(start: start, end: end)
        } completion: { [weak self, weak load] dataResult in
            guard let self, let load else { return }
            self.completeLoad(
                start: start,
                load: load,
                dataResult: dataResult,
                durationMilliseconds: Double(
                    DispatchTime.now().uptimeNanoseconds - startedAt
                ) / 1_000_000
            )
        }
        return try load.wait()
    }

    private func loadWithRetries(start: Int64, end: Int64) async throws -> Data {
        var delays = Self.retryDelays.makeIterator()
        while true {
            try Task.checkCancellation()
            do {
                return try await loadAttempt(start: start, end: end)
            } catch {
                try Task.checkCancellation()
                guard Self.isRetryable(error) else { throw error }
                guard let delay = delays.next() else {
                    throw HTTPRandomAccessByteSourceError.connectionRetriesExhausted
                }
                try await retrySleeper(delay)
            }
        }
    }

    private func loadAttempt(start: Int64, end: Int64) async throws -> Data {
        let requestedBytes = end - start + 1
        try condition.withLock {
            guard !isCancelled else { throw HTTPRandomAccessByteSourceError.cancelled }
            let limit = min(maximumNetworkByteCount, temporaryNetworkByteLimit ?? .max)
            let remaining = limit - networkBudgetBytesUsed
            guard reservedNetworkByteCount <= remaining,
                  requestedBytes <= remaining - reservedNetworkByteCount else {
                throw HTTPRandomAccessByteSourceError.networkLimitExceeded
            }
            reservedNetworkByteCount += requestedBytes
        }

        var response: HTTPRangeLoadResult?
        defer { accountForAttempt(start: start, end: end, response: response) }
        let result = try await loader.load(request: baseRequest, start: start, end: end)
        response = result
        try Task.checkCancellation()
        return try validatedData(result, requestedStart: start, requestedEnd: end)
    }

    private static func isRetryable(_ error: Error) -> Bool {
        if case .unexpectedStatus(let status) = error as? HTTPRandomAccessByteSourceError {
            return status == 502 || status == 503 || status == 504
        }
        switch (error as? URLError)?.code {
        case .timedOut, .networkConnectionLost, .notConnectedToInternet,
             .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return true
        default:
            return false
        }
    }

    private func accountForAttempt(start: Int64, end: Int64, response: HTTPRangeLoadResult?) {
        condition.withLock {
            let requestedBytes = end - start + 1
            reservedNetworkByteCount -= requestedBytes
            rangeRequestCount += 1
            // A thrown transfer can have received partial data. Charge its
            // reservation to the budget so retries cannot evade seek limits.
            guard let response else {
                networkBudgetBytesUsed += requestedBytes
                return
            }
            let byteCount = response.data.count
            networkBudgetBytesUsed += Int64(byteCount)
            networkByteCount += Int64(byteCount)
            #if DEBUG
            if trace.count < 40 {
                trace.append(HTTPRangeAccessTrace(
                    start: start, end: end, statusCode: response.statusCode, byteCount: byteCount
                ))
            }
            #endif
        }
    }

    private func validatedData(
        _ result: HTTPRangeLoadResult,
        requestedStart: Int64,
        requestedEnd: Int64
    ) throws -> Data {
        if result.statusCode == 200 || (400..<500).contains(result.statusCode),
           let envelope = try? JSONDecoder().decode(OpenSubsonicSongEnvelope.self, from: result.data),
           envelope.response.status == .failed {
            throw HTTPRandomAccessByteSourceError.navidromeAPIError(code: envelope.response.error?.code)
        }
        switch result.statusCode {
        case 200:
            if result.exceededLimit, result.mimeType?.lowercased() == "application/json" {
                throw HTTPRandomAccessByteSourceError.navidromeAPIError(code: nil)
            }
            throw HTTPRandomAccessByteSourceError.rangeUnsupported
        case 416:
            if let total = NavidromeHTTPContentRange.unsatisfiedLength(result.contentRange),
               total <= requestedStart, total != length {
                throw HTTPRandomAccessByteSourceError.fileSizeMismatch(actual: total)
            }
            throw HTTPRandomAccessByteSourceError.unexpectedStatus(416)
        case 206:
            break
        default:
            throw HTTPRandomAccessByteSourceError.unexpectedStatus(result.statusCode)
        }
        guard let contentRange = NavidromeHTTPContentRange.parse(result.contentRange),
              let total = contentRange.total,
              contentRange.start == requestedStart,
              contentRange.end == min(requestedEnd, total - 1) else {
            throw HTTPRandomAccessByteSourceError.invalidContentRange(
                result.contentRange
            )
        }
        let expectedCount = Int(contentRange.end - requestedStart + 1)
        guard !result.exceededLimit,
              result.data.count == expectedCount else {
            throw HTTPRandomAccessByteSourceError.unexpectedByteCount(
                expected: expectedCount,
                actual: result.data.count
            )
        }
        guard total == length else {
            throw HTTPRandomAccessByteSourceError.fileSizeMismatch(actual: total)
        }
        return result.data
    }

    private func completeLoad(
        start: Int64,
        load: ChunkLoad,
        dataResult: Result<Data, Error>,
        durationMilliseconds: Double
    ) {
        condition.lock()
        qualityCompletedCount += 1
        qualityTotalMilliseconds += durationMilliseconds
        qualityMinimumMilliseconds = min(
            qualityMinimumMilliseconds,
            durationMilliseconds
        )
        qualityMaximumMilliseconds = max(
            qualityMaximumMilliseconds,
            durationMilliseconds
        )
        if durationMilliseconds >= 500 {
            qualitySlowCount += 1
        }
        if case .failure = dataResult {
            qualityFailureCount += 1
        }
        inFlightLoads.removeValue(forKey: start)
        if case .success(let data) = dataResult, !isCancelled {
            cachedChunks[start] = data
            touchCache(start)
            evictCacheIfNeeded()
        }
        condition.broadcast()
        condition.unlock()
        load.complete(dataResult)
    }

    private func throwIfCancelled() throws {
        condition.lock()
        let cancelled = isCancelled
        condition.unlock()
        if cancelled {
            throw HTTPRandomAccessByteSourceError.cancelled
        }
    }

    private func touchCache(_ start: Int64) {
        cacheRecency.removeAll { $0 == start }
        cacheRecency.append(start)
    }

    private func evictCacheIfNeeded() {
        while cachedChunks.count > maximumCachedChunkCount,
              let oldest = cacheRecency.first {
            cacheRecency.removeFirst()
            cachedChunks.removeValue(forKey: oldest)
        }
    }
}

private nonisolated final class ChunkLoad: @unchecked Sendable {
    typealias Completion = @Sendable (
        Result<Data, Error>
    ) -> Void

    private let condition = NSCondition()
    private var result: Result<Data, Error>?
    private var task: Task<Void, Never>?

    func start(
        operation: @escaping @Sendable () async throws -> Data,
        completion: @escaping Completion
    ) {
        condition.lock()
        guard task == nil, result == nil else {
            condition.unlock()
            return
        }
        let task = Task.detached(priority: .userInitiated) {
            do {
                completion(.success(try await operation()))
            } catch {
                completion(.failure(error))
            }
        }
        self.task = task
        condition.unlock()
    }

    func wait() throws -> Data {
        condition.lock()
        while result == nil {
            condition.wait()
        }
        let result = result!
        condition.unlock()
        return try result.get()
    }

    func complete(_ result: Result<Data, Error>) {
        condition.lock()
        guard self.result == nil else {
            condition.unlock()
            return
        }
        self.result = result
        condition.broadcast()
        condition.unlock()
    }

    func cancel() {
        condition.lock()
        let task = task
        if result == nil {
            result = .failure(HTTPRandomAccessByteSourceError.cancelled)
            condition.broadcast()
        }
        condition.unlock()
        task?.cancel()
    }
}

private extension NSCondition {
    nonisolated func withLock<T>(_ operation: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try operation()
    }
}
