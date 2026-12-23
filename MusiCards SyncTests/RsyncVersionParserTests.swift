import XCTest
@testable import MusiCards_Sync

final class RsyncVersionParserTests: XCTestCase {
    private let parser = RsyncVersionParser()

    func testPairingDistinguishesNetworkAuthenticationAndHostKeyFailures() {
        typealias Failure = SSHInvocation.PairingFailure
        XCTAssertEqual(Failure.diagnose("ssh: Could not resolve hostname server.test: nodename nor servname provided"), .network)
        XCTAssertEqual(Failure.diagnose("ssh: connect to host server.test port 22: Connection refused"), .network)
        XCTAssertEqual(Failure.diagnose("music@server.test: Permission denied (publickey,password)."), .authenticationRequired)
        XCTAssertEqual(Failure.diagnose("debug1: no mutual signature algorithm"), .connectionFailed)
        XCTAssertEqual(Failure.diagnose("WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!\nHost key verification failed."), .hostKeyRejected)
    }

    func testUnknownHostRequiresFingerprintFromSSHDiagnostics() {
        typealias Failure = SSHInvocation.PairingFailure
        let fingerprint = "SHA256:" + String(repeating: "A", count: 43)
        let rejection = "No ED25519 host key is known for server.test and you have requested strict checking.\nHost key verification failed."
        XCTAssertEqual(Failure.diagnose(rejection), .hostKeyRejected)
        XCTAssertEqual(
            Failure.diagnose("debug1: Server host key: ssh-ed25519 \(fingerprint)\n\(rejection)"),
            .unknownHost(fingerprint: fingerprint)
        )
    }

    func testParsesVersionAndIconvCapability() throws {
        let info = try XCTUnwrap(parser.parse(
            """
            rsync  version 3.4.4  protocol version 32
            Capabilities:
                64-bit files, optional secluded-args, iconv, no prealloc
            Optimizations:
                openssl-crypto
            """
        ))

        XCTAssertEqual(
            info.version,
            RsyncVersion(major: 3, minor: 4, patch: 4)
        )
        XCTAssertTrue(info.supportsIconv)
        XCTAssertEqual(
            info.displayLine,
            "rsync  version 3.4.4  protocol version 32"
        )
    }

    func testRejectsMissingVersionLine() {
        XCTAssertNil(parser.parse("command not found"))
    }

    func testReportsMissingIconvCapability() throws {
        let info = try XCTUnwrap(parser.parse(
            """
            rsync  version 3.2.7  protocol version 31
            Capabilities:
                64-bit files, no iconv, no prealloc
            """
        ))

        XCTAssertFalse(info.supportsIconv)
    }

    func testVersionComparisonUsesNumericComponents() {
        XCTAssertGreaterThan(
            RsyncVersion(major: 3, minor: 2, patch: 10),
            RsyncVersion(major: 3, minor: 2, patch: 6)
        )
        XCTAssertLessThan(
            RsyncVersion(major: 3, minor: 1, patch: 9),
            RsyncVersion(major: 3, minor: 2, patch: 0)
        )
    }
}
