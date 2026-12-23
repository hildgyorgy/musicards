import Foundation

/// The deliberately small, shared boundary between Sync configuration and
/// the command representations consumed by rsync and OpenSSH.
nonisolated enum SSHInvocation {
    static let executablePath = "/usr/bin/ssh"

    static let options: [String] = [
        "-o", "BatchMode=yes",
        "-o", "ConnectTimeout=5",
        "-o", "ConnectionAttempts=1",
        "-o", "ControlMaster=no",
        "-o", "ControlPersist=no",
        "-o", "ControlPath=none"
    ]

    static let pairingHostCheckOptions = [
        "-o", "StrictHostKeyChecking=yes",
        "-o", "VerifyHostKeyDNS=no",
        "-o", "FingerprintHash=sha256",
        "-o", "LogLevel=DEBUG1"
    ]

    enum PairingFailure: LocalizedError, Equatable {
        case authenticationRequired
        case unknownHost(fingerprint: String)
        case hostKeyRejected
        case network
        case connectionFailed

        var errorDescription: String? {
            switch self {
            case .authenticationRequired:
                return "The server did not accept the SSH key."
            case .unknownHost:
                return "Approve the server’s SSH host key to continue."
            case .hostKeyRejected:
                return "The SSH host key could not be verified. Check the server’s fingerprint before trying again."
            case .network:
                return "Could not reach the SSH server. Check the hostname, port, and network connection."
            case .connectionFailed:
                return "The SSH connection failed. Check the server’s SSH configuration."
            }
        }

        static func diagnose(_ output: String) -> Self {
            let lines = output.split(whereSeparator: \.isNewline)
            if output.contains("REMOTE HOST IDENTIFICATION HAS CHANGED") ||
                output.contains("REVOKED HOST KEY") {
                return .hostKeyRejected
            }
            if lines.contains(where: {
                $0.hasPrefix("No ") && $0.contains("host key is known for ") &&
                    $0.contains("requested strict checking")
            }), let keyLine = lines.first(where: { $0.hasPrefix("debug1: Server host key: ") }),
                let fingerprint = keyLine.split(separator: " ").last,
                fingerprint.range(of: #"^SHA256:[A-Za-z0-9+/]{43}$"#, options: .regularExpression) != nil {
                return .unknownHost(fingerprint: String(fingerprint))
            }
            if output.contains("Host key verification failed") {
                return .hostKeyRejected
            }
            if networkFailure(in: output) {
                return .network
            }
            if lines.contains(where: { $0.contains(": Permission denied (") && $0.hasSuffix(").") }) {
                return .authenticationRequired
            }
            return .connectionFailed
        }

        private static func networkFailure(in output: String) -> Bool {
            let networkMessages = [
                "Could not resolve hostname", "Connection refused", "Connection timed out",
                "Operation timed out", "No route to host", "Network is unreachable",
                "Connection reset", "Connection closed", "Operation not permitted"
            ]
            return networkMessages.contains(where: { output.localizedCaseInsensitiveContains($0) })
        }
    }

    enum ValidationError: Error, Equatable {
        case invalidUsername
        case invalidHostname
        case invalidKeyPath
    }

    static func validate(username: String, hostname: String) throws {
        guard isValidUsername(username) else {
            throw ValidationError.invalidUsername
        }
        guard isValidHostname(hostname) else {
            throw ValidationError.invalidHostname
        }
    }

    static func isValidUsername(_ value: String) -> Bool {
        guard !value.isEmpty,
              !value.hasPrefix("-"),
              value.unicodeScalars.allSatisfy({ $0.value < 128 }) else {
            return false
        }

        return value.allSatisfy { character in
            character.isLetter || character.isNumber || character == "_" || character == "-"
        }
    }

    static func isValidHostname(_ value: String) -> Bool {
        guard !value.isEmpty,
              !value.hasPrefix("-"),
              value.unicodeScalars.allSatisfy({ $0.value < 128 }) else {
            return false
        }

        let labels = value.split(separator: ".", omittingEmptySubsequences: false)
        guard !labels.isEmpty,
              labels.allSatisfy({ label in
                  !label.isEmpty &&
                  !label.hasPrefix("-") &&
                  !label.hasSuffix("-") &&
                  label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
              }) else {
            return false
        }

        // A conservative IPv4 check is useful here because IPv6 is
        // intentionally outside this patch's supported input space.
        if labels.count == 4, labels.allSatisfy({ $0.allSatisfy(\.isNumber) }) {
            return labels.allSatisfy { Int($0).map { (0...255).contains($0) } ?? false }
        }

        return true
    }

    static func remoteDestination(username: String, hostname: String, path: String) throws -> String {
        try validate(username: username, hostname: hostname)
        return "\(username)@\(hostname):\(path)"
    }

    static func validateKeyPath(_ keyPath: String) throws {
        guard !keyPath.isEmpty,
              keyPath.unicodeScalars.allSatisfy({
                  $0.value >= 0x20 && $0.value != 0x7F
              }) else {
            throw ValidationError.invalidKeyPath
        }
    }

    static func connectionArguments(
        keyPath: String,
        port: Int,
        encodeKeyPath: (String) -> String = { $0 }
    ) throws -> [String] {
        try validateKeyPath(keyPath)
        return ["-i", encodeKeyPath(keyPath), "-p", String(port)] + options
    }

    /// Serializes the command passed to rsync's `-e` option using its argument grammar.
    static func rsyncRemoteShell(keyPath: String, port: Int) throws -> String {
        let arguments = try connectionArguments(keyPath: keyPath, port: port, encodeKeyPath: rsyncRemoteShellArgument)
        return ([executablePath] + arguments).joined(separator: " ")
    }

    /// Encodes one argument for rsync's own remote-shell parser. Rsync accepts
    /// single-quoted arguments and represents a literal apostrophe by doubling
    /// it; POSIX shell ` '\'' ` escaping is not valid here.
    static func rsyncRemoteShellArgument(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
    }
}
