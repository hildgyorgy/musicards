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
        case deletionLimitReached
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
            case .deletionLimitReached:
                return "The destination needed more deletions than the last preview allowed. Some changes may already have been applied. Run Check again before syncing."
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

    private static func requireExecutable(_ url: URL?) throws -> URL {
        guard let url, FileManager.default.isExecutableFile(atPath: url.path) else {
            throw SyncEngineError.rsyncNotFound
        }
        return url
    }

    func rsyncVersionInfo() throws -> RsyncVersionInfo {
        let executable = try Self.requireExecutable(rsyncExecutableURL)

        let process = Process()
        let pipe = Pipe()

        process.executableURL = executable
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

    func validateRemoteRsync(forPairing: Bool = false) async throws -> RsyncVersionInfo? {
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
                        processState: processState,
                        forPairing: forPairing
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
        maximumDeletions: Int? = nil,
        onOutput: @escaping @Sendable ([String]) -> Void = { _ in }
    ) async throws {
        _ = try await runRsync(
            dryRun: false,
            maximumDeletions: maximumDeletions,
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
        maximumDeletions: Int? = nil,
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
                        maximumDeletions: maximumDeletions,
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
        maximumDeletions: Int?,
        invalidatesLibraryIndex: Bool,
        publishesLibraryIndex: Bool,
        processState: RsyncProcessState,
        onOutput: @escaping @Sendable ([String]) -> Void
    ) throws -> String {

        try validateRemoteConfiguration(configuration)
        try SyncConfigurationValidator().validate(configuration)

        let rsyncExecutableURL = try requireExecutable(rsyncExecutableURL)

        let process = Process()
        let pipe = Pipe()

        process.executableURL = rsyncExecutableURL

        var invalidationDirectoryURL: URL?
        defer {
            if let invalidationDirectoryURL {
                try? FileManager.default.removeItem(at: invalidationDirectoryURL)
            }
        }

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
            if configuration.destination.kind == .local {
                process.executableURL = URL(fileURLWithPath: "/bin/sh")
                process.arguments = [
                    "-c", preserveIndexDirectoryTimes, "musicards-index",
                    configuration.destination.path, rsyncExecutableURL.path
                ] + (process.arguments ?? [])
            }
        } else if publishesLibraryIndex {
            process.arguments = try libraryIndexPublishArguments(
                configuration: configuration
            )
        } else {
            process.arguments = try rsyncArguments(
                configuration: configuration,
                dryRun: dryRun,
                probesTypeChanges: probesTypeChanges,
                maximumDeletions: maximumDeletions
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

        // rsync exit 25 means it skipped deletions after reaching --max-delete.
        if maximumDeletions != nil, process.terminationStatus == 25 {
            throw SyncEngineError.deletionLimitReached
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
        processState: RsyncProcessState,
        forPairing: Bool
    ) throws -> RsyncVersionInfo {
        guard let user = configuration.destination.user,
              let host = configuration.destination.host else {
            throw SyncEngineError.remoteRsyncUnavailable(details: "")
        }

        try validateRemoteConfiguration(configuration)

        let process = Process()
        let pipe = Pipe()

        process.executableURL = URL(fileURLWithPath: SSHInvocation.executablePath)
        process.arguments = try SSHInvocation.connectionArguments(
            keyPath: configuration.sshKeyPath,
            port: configuration.destination.sshPort
        ) + (forPairing ? SSHInvocation.pairingHostCheckOptions : []) + [
            "\(user)@\(host)",
            "rsync --version"
        ]
        process.standardOutput = pipe
        process.standardError = pipe
        if forPairing {
            var environment = ProcessInfo.processInfo.environment
            environment["LC_ALL"] = "C"
            process.environment = environment
        }

        try processState.start(process)
        defer { processState.finish(process) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        if processState.wasCancelled() {
            throw SyncEngineError.cancelled
        }

        let output = String(decoding: data, as: UTF8.self)

        guard process.terminationStatus == 0 else {
            if forPairing, process.terminationStatus == 255,
               !output.split(whereSeparator: \.isNewline).contains(where: { $0.hasPrefix("Authenticated to ") }) {
                throw SSHInvocation.PairingFailure.diagnose(output)
            }
            if forPairing {
                throw SyncEngineError.invalidRsyncVersion(location: "remote")
            }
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
        probesTypeChanges: Bool = false,
        maximumDeletions: Int? = nil
    ) throws -> [String] {

        var options = [
            "-av",
            "--exclude=.DS_Store",
            "--exclude=._*",
            "--exclude=.Spotlight-V100",
            "--exclude=.Trashes",
            // Hide and protect Syncthing's root entries even with --delete-excluded.
            "--filter=-sr /.stfolder",
            "--filter=-sr /.stignore",
            "--filter=-sr /.stversions",
            "--filter=P /\(LocalLibraryManifestLoader.fileName)",
            "--exclude=/\(LocalLibraryManifestLoader.fileName)",
        ]
        if probesTypeChanges {
            options.append(contentsOf: ["--ignore-existing", "--info=skip2"])
        } else {
            options.append(contentsOf: ["--delete", "--delete-excluded"])
            if !dryRun, let maximumDeletions {
                options.append("--max-delete=\(maximumDeletions)")
            }
        }

        if dryRun {
            options.append(contentsOf: ["--dry-run", "--out-format=%i|%n"])
        } else {
            // %b emits the itemized line after the transfer of that file finishes.
            options.append("--no-inc-recursive")
            options.append(contentsOf: completedOutputOptions)
        }

        return try transferArguments(configuration, sourcePath: configuration.sourcePath, options: options)
    }

    // Removing a directory entry changes its parent's mtime even when rsync
    // does not preserve times. Snapshot and restore the receiver's timestamps.
    private static let preserveIndexDirectoryTimes = #"""
    destination=$1
    shift
    manifest="$destination/library.json"
    if [ ! -e "$manifest" ] && [ ! -L "$manifest" ]; then
        exec "$@"
    fi
    if [ -d "$manifest" ] && [ ! -L "$manifest" ]; then
        echo "The destination library.json is a directory." >&2
        exit 1
    fi
    reference=$(mktemp) || exit 1
    if ! touch -r "$destination" "$reference" || ! touch -r "$reference" "$destination"; then
        rm -f "$reference"
        echo "Could not preserve the destination folder timestamps." >&2
        exit 1
    fi
    restore_times() {
        result=$?
        trap - EXIT
        if ! touch -r "$reference" "$destination"; then
            echo "Could not restore the destination folder timestamps." >&2
            if [ "$result" -eq 0 ]; then result=1; fi
        fi
        rm -f "$reference"
        exit "$result"
    }
    trap restore_times EXIT
    trap 'exit 1' HUP INT TERM
    "$@"
    """#

    static func libraryIndexInvalidationArguments(
        configuration: SyncConfiguration,
        emptySourcePath: String
    ) throws -> [String] {
        let options = [
            "--recursive", "--delete",
            "--include=/\(LocalLibraryManifestLoader.fileName)", "--exclude=/*"
        ] + completedOutputOptions
        var remoteOptions: [String] = []
        if configuration.destination.kind == .remote {
            // rsync appends its server arguments to this remote shell command.
            let script = quoteRemoteShellArgument(preserveIndexDirectoryTimes)
            let destination = quoteRemoteShellArgument(try remoteIndexDestinationPath(configuration.destination.path))
            remoteOptions.append("--rsync-path=sh -c \(script) musicards-index \(destination) rsync")
        }

        let sourcePath = emptySourcePath.hasSuffix("/") ? emptySourcePath : emptySourcePath + "/"
        return try transferArguments(configuration, sourcePath: sourcePath, options: options, remoteOptions: remoteOptions)
    }

    private static func quoteRemoteShellArgument(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func remoteIndexDestinationPath(_ path: String) throws -> String {
        guard !path.utf8.allSatisfy({ $0 < 128 }) else { return path }

        // rsync converts its protected destination argument with iconv. The
        // shell argument must identify the same directory on the receiver.
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c", #"printf '%s' "$1" | /usr/bin/iconv -f UTF-8-MAC -t UTF-8"#,
            "musicards-index-path", path
        ]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let converted = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let result = String(data: converted, encoding: .utf8) else {
            throw SyncEngineError.invalidRemoteConfiguration("The destination path cannot be converted to the receiver’s UTF-8 encoding.")
        }
        return result
    }

    static func libraryIndexPublishArguments(
        configuration: SyncConfiguration
    ) throws -> [String] {
        let sourceURL = URL(fileURLWithPath: configuration.sourcePath, isDirectory: true)
            .appendingPathComponent(LocalLibraryManifestLoader.fileName)
        return try transferArguments(configuration, sourcePath: sourceURL.path, options: ["-a"] + completedOutputOptions)
    }

    private static let completedOutputOptions = ["--out-format=%i|%n|%b", "--outbuf=L"]

    private static func transferArguments(
        _ configuration: SyncConfiguration,
        sourcePath: String,
        options: [String],
        remoteOptions: [String] = []
    ) throws -> [String] {
        var arguments = ["--itemize-changes", "--8-bit-output", "--iconv=UTF-8-MAC,UTF-8", "--secluded-args"]
        arguments.append(contentsOf: options)
        if configuration.destination.kind == .remote {
            let remoteShell = try SSHInvocation.rsyncRemoteShell(
                keyPath: configuration.sshKeyPath, port: configuration.destination.sshPort
            )
            arguments.append("--timeout=30")
            arguments.append(contentsOf: remoteOptions)
            arguments.append(contentsOf: ["-e", remoteShell])
        }

        arguments.append(contentsOf: ["--", sourcePath, try configuration.destination.validatedRemoteDestination()])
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
            try SSHInvocation.validateKeyPath(configuration.sshKeyPath)
        } catch SSHInvocation.ValidationError.invalidUsername {
            throw SyncEngineError.invalidRemoteConfiguration("Username is invalid.")
        } catch SSHInvocation.ValidationError.invalidHostname {
            throw SyncEngineError.invalidRemoteConfiguration("Hostname is invalid.")
        } catch SSHInvocation.ValidationError.invalidKeyPath {
            throw SyncEngineError.invalidRemoteConfiguration("SSH private-key path is invalid.")
        }
    }
}
