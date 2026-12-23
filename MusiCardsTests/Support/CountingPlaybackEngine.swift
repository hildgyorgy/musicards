import Foundation
@testable import MusiCards

@MainActor
class CountingPlaybackEngine: PlaybackEngine {
    var eventHandler: ((PlaybackEngineEvent) -> Void)?
    let canSeek: Bool
    private(set) var playCount = 0

    init(canSeek: Bool) {
        self.canSeek = canSeek
    }

    func prepare(_ item: PlaybackQueueItem) async throws {}
    func play() async throws { playCount += 1 }
    func pause() async {}
    func stop() async {}
    func seek(to position: TimeInterval) async throws {}

    func setSignalMeteringEnabled(_ enabled: Bool) {}
}
