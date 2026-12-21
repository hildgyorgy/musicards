import XCTest
@testable import MusiCards

final class RendererVolumeUpdatesTests: XCTestCase {
    @MainActor
    func testSecondDragSendsLiveUpdateAfterFirstRelease() async {
        let updates = RendererVolumeUpdates()
        defer { updates.cancel() }

        let firstLive = expectation(description: "First drag sends a live update")
        var firstLiveLevels: [Double] = []
        updates.scheduleLiveUpdate(0.25) { level in
            firstLiveLevels.append(level)
            firstLive.fulfill()
        }
        let firstLiveResult = await XCTWaiter.fulfillment(of: [firstLive], timeout: 2)
        XCTAssertEqual(firstLiveResult, .completed)
        XCTAssertEqual(firstLiveLevels, [0.25])

        let released = expectation(description: "Release sends the final level")
        var finalLevels: [Double] = []
        updates.sendFinalUpdate(0.4) { level in
            finalLevels.append(level)
            released.fulfill()
        }
        let releaseResult = await XCTWaiter.fulfillment(of: [released], timeout: 2)
        XCTAssertEqual(releaseResult, .completed)
        XCTAssertEqual(finalLevels, [0.4])

        let secondLive = expectation(description: "Second drag sends a live update before release")
        var secondLiveLevels: [Double] = []
        updates.scheduleLiveUpdate(0.6) { level in
            secondLiveLevels.append(level)
            secondLive.fulfill()
        }
        let secondLiveResult = await XCTWaiter.fulfillment(of: [secondLive], timeout: 2)
        XCTAssertEqual(secondLiveResult, .completed)
        XCTAssertEqual(secondLiveLevels, [0.6])
    }
}
