import XCTest
@testable import MusiCards_Sync

@MainActor
final class RsyncStatusModelTests: XCTestCase {
    func testLateRemoteFailureDoesNotReplaceNewDestinationVersion() async throws {
        let old = remoteConfiguration(name: "Old")
        let current = remoteConfiguration(name: "Current")
        let currentVersion = RsyncVersionInfo(
            version: RsyncVersion(major: 3, minor: 2, patch: 7),
            displayLine: "rsync version 3.2.7",
            supportsIconv: true
        )
        let (started, signal) = AsyncStream<Void>.makeStream()
        var finishOld: CheckedContinuation<RsyncVersionInfo?, any Error>?
        let model = RsyncStatusModel(readRemote: { engine in
            if engine.configuration.destination.id == old.destination.id {
                return try await withCheckedThrowingContinuation { continuation in
                    finishOld = continuation
                    signal.yield(())
                }
            }
            return currentVersion
        })

        model.selectDestination(old.destination)
        let oldCheck = Task { await model.loadRemote(configuration: old) }
        for await _ in started { break }
        XCTAssertEqual(model.remoteRsyncStatus, .checking(destinationName: "Old"))

        model.selectDestination(current.destination)
        await model.loadRemote(configuration: current)
        let continuation = try XCTUnwrap(finishOld)
        continuation.resume(throwing: URLError(.timedOut))
        await oldCheck.value

        XCTAssertEqual(model.remoteRsyncStatus, .available(destinationName: "Current", info: currentVersion))
        XCTAssertFalse(model.hasWorkToFinish)
    }

    private func remoteConfiguration(name: String) -> SyncConfiguration {
        var config = SyncConfiguration.defaultConfiguration
        config.destination = DestinationProfile(
            name: name, kind: .remote, user: "music", host: "server.test", path: "/srv/music/"
        )
        return config
    }
}
