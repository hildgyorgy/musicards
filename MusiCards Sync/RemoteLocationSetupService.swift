import Foundation

@MainActor
protocol RemoteLocationSettingUp: Sendable {
    func ensureKeyPair(at privateKeyPath: String) async throws
    func approveHostKey(for profile: DestinationProfile, fingerprint: String) async throws
    func installPublicKey(
        for profile: DestinationProfile, password: String, privateKeyPath: String, fingerprint: String?
    ) async throws
}

nonisolated final class RemoteLocationSetupService: RemoteLocationSettingUp {
    enum SetupError: LocalizedError {
        case passwordRequired
        case keyPairIsIncomplete
        case commandFailed(String)
        case pairingTimedOut

        var errorDescription: String? {
            switch self {
            case .passwordRequired:
                return "This remote location does not accept the MusiCards Sync key yet. Enter the SSH password once to pair it."
            case .keyPairIsIncomplete:
                return "The MusiCards Sync SSH key pair is incomplete. Remove the incomplete key files or choose another key location."
            case .commandFailed(let details):
                return details.isEmpty
                    ? "The remote location could not be paired."
                    : details
            case .pairingTimedOut:
                return "Pairing timed out. Check the hostname, port, and network connection."
            }
        }
    }

    func ensureKeyPair(at privateKeyPath: String) async throws {
        try await Task.detached(priority: .utility) {
            try Self.ensureKeyPairBlocking(at: privateKeyPath)
        }.value
    }

    func approveHostKey(for profile: DestinationProfile, fingerprint: String) async throws {
        try await Task.detached(priority: .userInitiated) {
            try Self.runPairingCommand(for: profile, fingerprint: fingerprint)
        }.value
    }

    func installPublicKey(
        for profile: DestinationProfile,
        password: String,
        privateKeyPath: String,
        fingerprint: String?
    ) async throws {
        guard !password.isEmpty else { throw SetupError.passwordRequired }
        try await Task.detached(priority: .userInitiated) {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let pinnedHosts = fingerprint.map { _ in directory.appendingPathComponent("known_hosts") }
            if pinnedHosts != nil {
                try FileManager.default.createDirectory(
                    at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
                )
            }
            defer {
                if pinnedHosts != nil { try? FileManager.default.removeItem(at: directory) }
            }
            if let pinnedHosts {
                try Self.runPairingCommand(for: profile, fingerprint: fingerprint, pinnedHosts: pinnedHosts)
                guard FileManager.default.fileExists(atPath: pinnedHosts.path) else {
                    throw SSHInvocation.PairingFailure.hostKeyRejected
                }
            }
            try Self.runPairingCommand(
                for: profile, fingerprint: fingerprint, password: password,
                publicKeyPath: privateKeyPath + ".pub", pinnedHosts: pinnedHosts
            )
        }.value
    }

    private static func ensureKeyPairBlocking(at privateKeyPath: String) throws {
        let fileManager = FileManager.default
        let privateURL = URL(fileURLWithPath: privateKeyPath)
        let publicURL = URL(fileURLWithPath: privateKeyPath + ".pub")
        let privateExists = fileManager.fileExists(atPath: privateURL.path)
        let publicExists = fileManager.fileExists(atPath: publicURL.path)

        if privateExists && publicExists { return }
        if !privateExists && publicExists { throw SetupError.keyPairIsIncomplete }

        try fileManager.createDirectory(
            at: privateURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        if privateExists {
            let output = try runCommand(
                executable: "/usr/bin/ssh-keygen",
                arguments: ["-y", "-f", privateKeyPath]
            )
            try Data((output.trimmingCharacters(in: .whitespacesAndNewlines) + "\n").utf8)
                .write(to: publicURL, options: .atomic)
            try fileManager.setAttributes(
                [.posixPermissions: 0o644],
                ofItemAtPath: publicURL.path
            )
            return
        }

        _ = try runCommand(
            executable: "/usr/bin/ssh-keygen",
            arguments: [
                "-q",
                "-t", "ed25519",
                "-N", "",
                "-C", "MusiCards Sync",
                "-f", privateKeyPath
            ]
        )
        try fileManager.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: privateURL.path
        )
    }

    private static func runPairingCommand(
        for profile: DestinationProfile,
        fingerprint: String?,
        password: String? = nil,
        publicKeyPath: String? = nil,
        pinnedHosts: URL? = nil
    ) throws {
        guard let user = profile.user, let host = profile.host else {
            throw SetupError.commandFailed("Remote hostname and username are required.")
        }

        let process = Process()
        let input = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/expect")
        process.arguments = ["-f", "-"]
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = "C"
        environment["MUSICARDS_SYNC_FINGERPRINT"] = fingerprint ?? ""
        environment["MUSICARDS_SYNC_PASSWORD"] = password ?? ""
        environment["MUSICARDS_SYNC_PUBLIC_KEY"] = publicKeyPath
        environment["MUSICARDS_SYNC_PINNED_HOSTS"] = pinnedHosts?.path ?? ""
        environment["MUSICARDS_SYNC_ENDPOINT"] = "\(user)@\(host)"
        environment["MUSICARDS_SYNC_PORT"] = String(profile.sshPort)
        process.environment = environment

        let script = #"""
        set timeout 30
        log_user 0
        set password $env(MUSICARDS_SYNC_PASSWORD)
        unset env(MUSICARDS_SYNC_PASSWORD)
        set fingerprint $env(MUSICARDS_SYNC_FINGERPRINT)
        set common {-o ConnectTimeout=5 -o ConnectionAttempts=1 -o ControlMaster=no -o ControlPersist=no -o ControlPath=none -o VerifyHostKeyDNS=no -o FingerprintHash=sha256}
        if {$env(MUSICARDS_SYNC_PINNED_HOSTS) ne ""} {
            lappend common -o "UserKnownHostsFile=$env(MUSICARDS_SYNC_PINNED_HOSTS)" -o GlobalKnownHostsFile=none -o KnownHostsCommand=none -o UpdateHostKeys=no
        }
        set endpoint $env(MUSICARDS_SYNC_ENDPOINT)
        set port $env(MUSICARDS_SYNC_PORT)

        if {$password eq ""} {
            spawn /usr/bin/ssh {*}$common -o BatchMode=no -o StrictHostKeyChecking=ask -o PreferredAuthentications=none -p $port $endpoint true
            set answered 0
            expect {
                -re {Are you sure you want to continue connecting \(yes/no/\[fingerprint\]\)\?} {
                    if {$answered || $fingerprint eq ""} { exit 125 }
                    set answered 1
                    send -- "$fingerprint\r"
                    exp_continue -continue_timer
                }
                -re {Host key verification failed|Please type 'yes', 'no' or the fingerprint} { exit 125 }
                -re {Could not resolve hostname|Connection refused|Connection timed out|Operation timed out|No route to host|Network is unreachable|Connection reset|Connection closed} { exit 126 }
                timeout { exit 124 }
                eof { catch wait; exit 0 }
            }
        }

        spawn /usr/bin/ssh-copy-id -i $env(MUSICARDS_SYNC_PUBLIC_KEY) -p $port {*}$common -o BatchMode=no -o NumberOfPasswordPrompts=1 -o StrictHostKeyChecking=yes $endpoint
        expect {
            -re {(?i)password:[ ]*$} {
                send -- "$password\r"
                exp_continue -continue_timer
            }
            -re {Host key verification failed|REMOTE HOST IDENTIFICATION HAS CHANGED} { exit 125 }
            -re {Could not resolve hostname|Connection refused|Connection timed out|Operation timed out|No route to host|Network is unreachable|Connection reset|Connection closed} { exit 126 }
            timeout { exit 124 }
            eof {
                set result [wait]
                exit [lindex $result 3]
            }
        }
        """#

        try process.run()
        try input.fileHandleForWriting.write(contentsOf: Data(script.utf8))
        try input.fileHandleForWriting.close()
        process.waitUntilExit()

        switch process.terminationStatus {
        case 0:
            return
        case 124:
            throw SetupError.pairingTimedOut
        case 125:
            throw SSHInvocation.PairingFailure.hostKeyRejected
        case 126:
            throw SSHInvocation.PairingFailure.network
        default:
            throw SetupError.commandFailed("The public key could not be installed. Check the SSH password and server permissions.")
        }
    }

    @discardableResult
    private static func runCommand(
        executable: String,
        arguments: [String]
    ) throws -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let output = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw SetupError.commandFailed(
                output.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        return output
    }
}
