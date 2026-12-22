#if os(macOS)
import Foundation

nonisolated struct MetadataWorkerClient: Sendable {
    let executableURL: URL?
    let timeout: Duration

    init(
        executableURL: URL? = Bundle.main.url(forAuxiliaryExecutable: "MusiCardsMetadataWorker")
            ?? Bundle.main.url(forAuxiliaryExecutable: "MusiCardsSyncMetadataWorker"),
        timeout: Duration = .seconds(45)
    ) {
        self.executableURL = executableURL
        self.timeout = timeout
    }

    enum Failure: LocalizedError {
        case timedOut
        case unreadable
        case cannotStart

        var errorDescription: String? {
            switch self {
            case .timedOut: "Audio metadata reading timed out."
            case .unreadable: "Could not read audio metadata."
            case .cannotStart: "Could not start the app's audio metadata reader."
            }
        }
    }

    func read(_ request: MetadataWorkerRequest) async throws -> ScannedAudioFile {
        try Task.checkCancellation()
        guard let executableURL else {
            throw Failure.cannotStart
        }
        // Files avoid pipe backpressure for long tags. The child receives only
        // open descriptors, and the request never appears on its command line.
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        let inputURL = directory.appendingPathComponent("request")
        let outputURL = directory.appendingPathComponent("result")
        try JSONEncoder().encode(request).write(to: inputURL)
        try Data().write(to: outputURL)
        let input = try FileHandle(forReadingFrom: inputURL)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: outputURL)
        defer { try? output.close() }

        let process = Process()
        process.executableURL = executableURL
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let operation = MetadataWorkerOperation()
        process.terminationHandler = { process in
            if process.terminationReason == .exit, process.terminationStatus == 0 {
                operation.finish(.success(()))
            } else {
                operation.finish(.failure(Failure.unreadable))
            }
        }
        let timer = Task {
            do {
                try await Task.sleep(for: timeout)
                operation.finish(.failure(Failure.timedOut), terminating: true)
            } catch is CancellationError {
                // The worker has already finished.
            }
        }
        defer { timer.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                operation.start(process, continuation: continuation)
            }
        } onCancel: {
            operation.finish(.failure(CancellationError()), terminating: true)
        }
        try Task.checkCancellation()
        return try JSONDecoder().decode(ScannedAudioFile.self, from: Data(contentsOf: outputURL))
    }
}

private nonisolated final class MetadataWorkerOperation: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var result: Result<Void, Error>?
    private var continuation: CheckedContinuation<Void, Error>?

    func start(_ process: Process, continuation: CheckedContinuation<Void, Error>) {
        let earlyResult = lock.withLock { () -> Result<Void, Error>? in
            if let result { return result }
            do {
                try process.run()
                self.process = process
                self.continuation = continuation
                return nil
            } catch {
                result = .failure(MetadataWorkerClient.Failure.cannotStart)
                return result
            }
        }
        if let earlyResult { continuation.resume(with: earlyResult) }
    }

    func finish(_ result: Result<Void, Error>, terminating: Bool = false) {
        let waiting = lock.withLock { () -> CheckedContinuation<Void, Error>? in
            guard self.result == nil else { return nil }
            self.result = result
            if terminating, let process, process.isRunning { process.terminate() }
            process = nil
            let waiting = continuation
            continuation = nil
            return waiting
        }
        // A filesystem stall must not make the indexer wait for process reap.
        waiting?.resume(with: result)
    }
}
#endif
