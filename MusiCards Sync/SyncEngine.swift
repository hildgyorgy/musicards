import Darwin
import Foundation

nonisolated final class RsyncOutputState: @unchecked Sendable {
    private let lock = NSLock()
    private let capturesCompleteOutput: Bool

    private var completeOutput = ""
    private var recentOutput = ""
    private var pendingText = ""
    private var pendingBytes = Data()
    private var ignoresLeadingLineFeed = false

    init(capturesCompleteOutput: Bool = true) {
        self.capturesCompleteOutput = capturesCompleteOutput
    }

    func append(_ chunk: String) -> [String] {
        append(Data(chunk.utf8))
    }

    func append(_ data: Data) -> [String] {
        lock.lock()
        defer { lock.unlock() }

        // CR/LF bytes cannot occur inside a UTF-8 scalar. Keep any unfinished
        // line as bytes so a pipe read splitting ő/ű (or emoji) remains lossless.
        pendingBytes.append(data)
        guard let separator = pendingBytes.lastIndex(where: { $0 == 10 || $0 == 13 }) else {
            return []
        }
        let end = pendingBytes.index(after: separator)
        let chunk = String(decoding: pendingBytes[..<end], as: UTF8.self)
        pendingBytes.removeSubrange(..<end)
        return appendDecoded(chunk)
    }

    // Called only while holding lock.
    private func appendDecoded(_ chunk: String) -> [String] {
        if capturesCompleteOutput {
            completeOutput += chunk
        }

        recentOutput += chunk
        if recentOutput.count > 4_096 {
            recentOutput = String(recentOutput.suffix(4_096))
        }

        pendingText += chunk

        var lines: [String] = []

        while !pendingText.isEmpty {
            if ignoresLeadingLineFeed {
                if pendingText.unicodeScalars.first == "\n" {
                    pendingText.unicodeScalars.removeFirst()
                }

                ignoresLeadingLineFeed = false
            }

            guard let separator = pendingText.unicodeScalars.firstIndex(
                where: { $0 == "\n" || $0 == "\r" }
            ) else {
                break
            }

            let separatorValue = pendingText.unicodeScalars[separator]
            let line = String(pendingText.unicodeScalars[..<separator])
            let nextIndex = pendingText.unicodeScalars.index(after: separator)

            pendingText = String(pendingText.unicodeScalars[nextIndex...])
            ignoresLeadingLineFeed = separatorValue == "\r"

            if !line.isEmpty {
                lines.append(line)
            }
        }

        return lines
    }

    func finish() -> (
        output: String,
        recentOutput: String,
        finalLine: String?
    ) {
        lock.lock()
        defer { lock.unlock() }

        if !pendingBytes.isEmpty {
            _ = appendDecoded(String(decoding: pendingBytes, as: UTF8.self))
            pendingBytes.removeAll()
        }

        let finalLine = pendingText.isEmpty
            ? nil
            : pendingText

        pendingText = ""

        return (
            output: completeOutput,
            recentOutput: recentOutput,
            finalLine: finalLine
        )
    }
}
nonisolated private final class RsyncProcessState: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancellationRequested = false

    func start(_ process: Process) throws {
        lock.lock()
        defer { lock.unlock() }

        guard !cancellationRequested else {
            throw SyncEngine.SyncEngineError.cancelled
        }

        self.process = process

        do {
            try process.run()
        } catch {
            self.process = nil
            throw error
        }
    }

    func clearProcess() {
        lock.lock(); defer { lock.unlock() }
        process = nil
    }

    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        guard !cancellationRequested else { return }
        cancellationRequested = true
        guard let process else { return }
        signalGroup(of: process, with: SIGTERM)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .seconds(1)) {
            self.lock.lock()
            defer { self.lock.unlock() }
            guard self.process === process else { return }
            self.signalGroup(of: process, with: SIGKILL)
        }
    }

    func finish(_ process: Process) {
        lock.lock()
        if !cancellationRequested {
            self.process = nil
            lock.unlock()
            return
        }
        lock.unlock()

        // Foundation launches Process in its own group. rsync's local SSH
        // child can outlive the rsync leader, so wait for the group as well.
        while kill(-process.processIdentifier, 0) == 0 || errno == EPERM {
            Thread.sleep(forTimeInterval: 0.01)
        }
        clearProcess()
    }

    private func signalGroup(of process: Process, with signal: Int32) {
        let pid = process.processIdentifier
        if getpgid(pid) == pid || !process.isRunning {
            _ = kill(-pid, signal)
        } else if process.isRunning {
            _ = kill(pid, signal)
        }
    }

    func wasCancelled() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return cancellationRequested
    }
}

nonisolated final class SyncEngine: Sendable {

    let configuration: SyncConfiguration
    private let rsyncExecutableURL: URL?
    private let processState = RsyncProcessState()

    enum SyncEngineError: LocalizedError {
        case rsyncNotFound
        case invalidRsyncVersion(location: String)
        case rsyncTooOld(
            location: String,
            found: RsyncVersion,
            required: RsyncVersion
        )
        case rsyncMissingIconv(location: String)
        case remoteRsyncUnavailable(details: String)
        case invalidRemoteConfiguration(String)
        case rsyncFailed(exitCode: Int32, details: String)
        case cancelled

        var errorDescription: String? {
            switch self {
            case .rsyncNotFound:
                return "The required rsync executable was not found."
            case .invalidRsyncVersion(let location):
                return "The \(location) rsync version could not be determined."
            case .rsyncTooOld(let location, let found, let required):
                return "The \(location) rsync version is \(found.displayString). Version \(required.displayString) or newer is required."
            case .rsyncMissingIconv(let location):
                return "The \(location) rsync does not include the required iconv support."
            case .remoteRsyncUnavailable(let details):
                return details.isEmpty
                    ? "The remote rsync installation could not be verified."
                    : "The remote rsync installation could not be verified. \(details)"
            case .invalidRemoteConfiguration(let details):
                return "The remote destination configuration is invalid. \(details)"
            case .rsyncFailed(let exitCode, let details):
                return details.isEmpty
                    ? "rsync failed with exit code \(exitCode)."
                    : "rsync failed with exit code \(exitCode). \(details)"
            case .cancelled:
                return "Synchronization stopped."
            }
        }
    }

    init(
        configuration: SyncConfiguration = .defaultConfiguration,
        rsyncExecutableURL: URL? = BundledRsync.executableURL()
    ) {
        self.configuration = configuration
        self.rsyncExecutableURL = rsyncExecutableURL
    }

    func cancel() {
        processState.cancel()
    }

    func checkRsync() throws {
        guard
            let rsyncExecutableURL,
            FileManager.default.isExecutableFile(
                atPath: rsyncExecutableURL.path
            )
        else {
            throw SyncEngineError.rsyncNotFound
        }
    }

    func rsyncVersionInfo() throws -> RsyncVersionInfo {
        try checkRsync()

        let process = Process()
        let pipe = Pipe()

        process.executableURL = rsyncExecutableURL
        process.arguments = ["--version"]
        process.standardOutput = pipe
        process.standardError = pipe

        try processState.start(process)
        defer { processState.finish(process) }
        process.waitUntilExit()

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(decoding: data, as: UTF8.self)
        if processState.wasCancelled() { throw SyncEngineError.cancelled }
        guard process.terminationStatus == 0 else {
            throw SyncEngineError.rsyncNotFound
        }

        guard let info = RsyncVersionParser().parse(output) else {
            throw SyncEngineError.invalidRsyncVersion(location: "local")
        }

        return info
    }

    func validateRemoteRsync() async throws -> RsyncVersionInfo? {
        guard configuration.destination.kind == .remote else {
            return nil
        }

        let configuration = self.configuration
        let processState = self.processState

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let info = try Self.remoteRsyncVersionBlocking(
                        configuration: configuration,
                        processState: processState
                    )

                    continuation.resume(returning: info)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func preview(
        onOutput: @escaping @Sendable ([String]) -> Void = { _ in }
    ) async throws -> SyncPreview {
        let output = try await runRsync(
            dryRun: true,
            onOutput: onOutput
        )
        let parser = RsyncPreviewParser()
        let preview = parser.parse(output)
        guard !preview.newFiles.isEmpty || !preview.newFolders.isEmpty || !preview.newLinks.isEmpty else {
            return preview
        }

        // Itemized output uses the same "+" code for new items and type
        // replacements. Ask the receiver which existing paths differ in type.
        let probe = try await runRsync(dryRun: true, probesTypeChanges: true, onOutput: { _ in })
        return parser.parse(output, replacingTypesAt: parser.typeReplacementPaths(in: probe))
    }

    func sync(
        onOutput: @escaping @Sendable ([String]) -> Void = { _ in }
    ) async throws {
        _ = try await runRsync(
            dryRun: false,
            invalidatesLibraryIndex: false,
            publishesLibraryIndex: false,
            onOutput: onOutput
        )
    }

    func invalidateLibraryIndex(
        onOutput: @escaping @Sendable ([String]) -> Void = { _ in }
    ) async throws {
        _ = try await runRsync(
            dryRun: false,
            invalidatesLibraryIndex: true,
            publishesLibraryIndex: false,
            onOutput: onOutput
        )
    }

    func publishLibraryIndex(
        onOutput: @escaping @Sendable ([String]) -> Void = { _ in }
    ) async throws {
        _ = try await runRsync(
            dryRun: false,
            invalidatesLibraryIndex: false,
            publishesLibraryIndex: true,
            onOutput: onOutput
        )
    }

    private func runRsync(
        dryRun: Bool,
        probesTypeChanges: Bool = false,
        invalidatesLibraryIndex: Bool = false,
        publishesLibraryIndex: Bool = false,
        onOutput: @escaping @Sendable ([String]) -> Void
    ) async throws -> String {

        let configuration = self.configuration
        let rsyncExecutableURL = self.rsyncExecutableURL
        let processState = self.processState

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let output = try Self.runRsyncBlocking(
                        configuration: configuration,
                        rsyncExecutableURL: rsyncExecutableURL,
                        dryRun: dryRun,
                        probesTypeChanges: probesTypeChanges,
                        invalidatesLibraryIndex: invalidatesLibraryIndex,
                        publishesLibraryIndex: publishesLibraryIndex,
                        processState: processState,
                        onOutput: onOutput
                    )

                    continuation.resume(returning: output)

                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func runRsyncBlocking(
        configuration: SyncConfiguration,
        rsyncExecutableURL: URL?,
        dryRun: Bool,
        probesTypeChanges: Bool,
        invalidatesLibraryIndex: Bool,
        publishesLibraryIndex: Bool,
        processState: RsyncProcessState,
        onOutput: @escaping @Sendable ([String]) -> Void
    ) throws -> String {

        try validateRemoteConfiguration(configuration)
        try SyncConfigurationValidator().validate(configuration)

        guard
            let rsyncExecutableURL,
            FileManager.default.isExecutableFile(
                atPath: rsyncExecutableURL.path
            )
        else {
            throw SyncEngineError.rsyncNotFound
        }

        let process = Process()
        let pipe = Pipe()

        process.executableURL = rsyncExecutableURL

        var invalidationDirectoryURL: URL?

        if invalidatesLibraryIndex {
            let directoryURL = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true
            )
            invalidationDirectoryURL = directoryURL
            process.arguments = try libraryIndexInvalidationArguments(
                configuration: configuration,
                emptySourcePath: directoryURL.path
            )
        } else if publishesLibraryIndex {
            process.arguments = try libraryIndexPublishArguments(
                configuration: configuration
            )
        } else {
            process.arguments = try rsyncArguments(
                configuration: configuration,
                dryRun: dryRun,
                probesTypeChanges: probesTypeChanges
            )
        }

        process.standardOutput = pipe
        process.standardError = pipe

        let finished = DispatchSemaphore(value: 0)
        let outputState = RsyncOutputState(
            capturesCompleteOutput: dryRun
        )
        let pipeReadLock = NSLock()

        pipe.fileHandleForReading.readabilityHandler = { handle in
            pipeReadLock.lock()
            defer { pipeReadLock.unlock() }

            let data = handle.availableData

            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }

            let lines = outputState.append(data)

            if !lines.isEmpty {
                onOutput(lines)
            }
        }

        process.terminationHandler = { _ in
            finished.signal()
        }

        defer {
            if let invalidationDirectoryURL {
                try? FileManager.default.removeItem(at: invalidationDirectoryURL)
            }
        }

        try processState.start(process)
        defer { processState.finish(process) }
        finished.wait()

        pipe.fileHandleForReading.readabilityHandler = nil

        let wasCancelled = processState.wasCancelled()

        if !wasCancelled {
            pipeReadLock.lock()
            let remainingData = pipe.fileHandleForReading.readDataToEndOfFile()
            pipeReadLock.unlock()

            if !remainingData.isEmpty {
                let remainingLines = outputState.append(remainingData)
                if !remainingLines.isEmpty {
                    onOutput(remainingLines)
                }
            }
        }

        let finalOutput = outputState.finish()

        if !wasCancelled,
           let finalLine = finalOutput.finalLine,
           !finalLine.isEmpty {
            onOutput([finalLine])
        }

        if wasCancelled {
            throw SyncEngineError.cancelled
        }

        guard process.terminationStatus == 0 else {
            throw SyncEngineError.rsyncFailed(
                exitCode: process.terminationStatus,
                details: finalOutput.recentOutput
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }

        return finalOutput.output
    }

    private static func remoteRsyncVersionBlocking(
        configuration: SyncConfiguration,
        processState: RsyncProcessState
    ) throws -> RsyncVersionInfo {
        guard let user = configuration.destination.user,
              let host = configuration.destination.host else {
            throw SyncEngineError.remoteRsyncUnavailable(details: "")
        }

        try validateRemoteConfiguration(configuration)

        let process = Process()
        let pipe = Pipe()

        process.executableURL = URL(fileURLWithPath: SSHInvocation.executablePath)
        process.arguments = [
            "-i", configuration.sshKeyPath,
            "-p", String(configuration.destination.sshPort)
        ] + SSHInvocation.options + [
            "\(user)@\(host)",
            "rsync --version"
        ]
        process.standardOutput = pipe
        process.standardError = pipe

        try processState.start(process)
        defer { processState.finish(process) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        if processState.wasCancelled() {
            throw SyncEngineError.cancelled
        }

        let output = String(decoding: data, as: UTF8.self)

        guard process.terminationStatus == 0 else {
            throw SyncEngineError.remoteRsyncUnavailable(
                details: output.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }

        guard let info = RsyncVersionParser().parse(output) else {
            throw SyncEngineError.invalidRsyncVersion(location: "remote")
        }

        try validate(
            info,
            location: "remote",
            minimum: RsyncRequirements.remoteMinimum
        )

        return info
    }

    static func validate(
        _ info: RsyncVersionInfo,
        location: String,
        minimum: RsyncVersion
    ) throws {
        guard info.version >= minimum else {
            throw SyncEngineError.rsyncTooOld(
                location: location,
                found: info.version,
                required: minimum
            )
        }

        guard info.supportsIconv else {
            throw SyncEngineError.rsyncMissingIconv(location: location)
        }
    }

    static func rsyncArguments(
        configuration: SyncConfiguration,
        dryRun: Bool,
        probesTypeChanges: Bool = false
    ) throws -> [String] {

        var arguments: [String] = [
            "-av",
            "--itemize-changes",
            "--8-bit-output",
            "--iconv=UTF-8-MAC,UTF-8",
            "--secluded-args",

            "--exclude=.DS_Store",
            "--exclude=._*",
            "--exclude=.Spotlight-V100",
            "--exclude=.Trashes",
            "--filter=P /\(LocalLibraryManifestLoader.fileName)",
            "--exclude=/\(LocalLibraryManifestLoader.fileName)",

        ]
        if probesTypeChanges {
            arguments.append(contentsOf: ["--ignore-existing", "--info=skip2"])
        } else {
            arguments.append(contentsOf: ["--delete", "--delete-excluded"])
        }
        switch configuration.destination.kind {

        case .remote:
            arguments.append("--timeout=30")
            let remoteShell = try SSHInvocation.rsyncRemoteShell(
                keyPath: configuration.sshKeyPath,
                port: configuration.destination.sshPort
            )
            arguments.append(contentsOf: ["-e", remoteShell])

        case .local:
            break
        }

        if dryRun {
            arguments.append("--dry-run")
            arguments.append("--out-format=%i|%n")
        } else {
            // %b is a transfer-statistic escape, so rsync emits each itemized
            // file line after that file has finished instead of before it starts.
            arguments.append("--out-format=%i|%n|%b")
            arguments.append("--no-inc-recursive")
            arguments.append("--outbuf=L")
        }

        arguments.append("--")
        arguments.append(configuration.sourcePath)
        arguments.append(
            try configuration.destination.validatedRemoteDestination()
        )

        return arguments
    }

    static func libraryIndexInvalidationArguments(
        configuration: SyncConfiguration,
        emptySourcePath: String
    ) throws -> [String] {
        var arguments: [String] = [
            "-a",
            "--delete",
            "--itemize-changes",
            "--8-bit-output",
            "--iconv=UTF-8-MAC,UTF-8",
            "--secluded-args",
            "--include=/\(LocalLibraryManifestLoader.fileName)",
            "--exclude=/*",
            "--out-format=%i|%n|%b",
            "--outbuf=L"
        ]

        if configuration.destination.kind == .remote {
            arguments.append("--timeout=30")
            arguments.append(contentsOf: [
                "-e",
                try SSHInvocation.rsyncRemoteShell(
                    keyPath: configuration.sshKeyPath,
                    port: configuration.destination.sshPort
                )
            ])
        }

        let sourcePath = emptySourcePath.hasSuffix("/")
            ? emptySourcePath
            : emptySourcePath + "/"
        arguments.append("--")
        arguments.append(sourcePath)
        arguments.append(try configuration.destination.validatedRemoteDestination())
        return arguments
    }

    static func libraryIndexPublishArguments(
        configuration: SyncConfiguration
    ) throws -> [String] {
        var arguments: [String] = [
            "-a",
            "--itemize-changes",
            "--8-bit-output",
            "--iconv=UTF-8-MAC,UTF-8",
            "--secluded-args",
            "--out-format=%i|%n|%b",
            "--outbuf=L"
        ]

        if configuration.destination.kind == .remote {
            arguments.append("--timeout=30")
            arguments.append(contentsOf: [
                "-e",
                try SSHInvocation.rsyncRemoteShell(
                    keyPath: configuration.sshKeyPath,
                    port: configuration.destination.sshPort
                )
            ])
        }

        let sourceURL = URL(
            fileURLWithPath: configuration.sourcePath,
            isDirectory: true
        ).appendingPathComponent(LocalLibraryManifestLoader.fileName)
        arguments.append("--")
        arguments.append(sourceURL.path)
        arguments.append(try configuration.destination.validatedRemoteDestination())
        return arguments
    }

    private static func validateRemoteConfiguration(
        _ configuration: SyncConfiguration
    ) throws {
        guard configuration.destination.kind == .remote else { return }
        guard let user = configuration.destination.user,
              let host = configuration.destination.host else {
            throw SyncEngineError.invalidRemoteConfiguration("Username and hostname are required.")
        }
        do {
            try SSHInvocation.validate(username: user, hostname: host)
            _ = try SSHInvocation.rsyncRemoteShell(
                keyPath: configuration.sshKeyPath,
                port: configuration.destination.sshPort
            )
        } catch SSHInvocation.ValidationError.invalidUsername {
            throw SyncEngineError.invalidRemoteConfiguration("Username is invalid.")
        } catch SSHInvocation.ValidationError.invalidHostname {
            throw SyncEngineError.invalidRemoteConfiguration("Hostname is invalid.")
        } catch SSHInvocation.ValidationError.invalidKeyPath {
            throw SyncEngineError.invalidRemoteConfiguration("SSH private-key path is invalid.")
        }
    }
}
