import Foundation
import Observation
import WatchConnectivity

@Observable @MainActor
final class WatchPlaybackModel: NSObject, WCSessionDelegate {
    private let session = WCSession.default
    private var lastUpdate: WatchPlaybackUpdate?
    private var isRefreshing = false
    private(set) var isReachable = false
    private(set) var isSendingCommand = false
    private(set) var connectionMessage: String?

    var snapshot: WatchPlaybackSnapshot? { lastUpdate?.snapshot }

    override init() {
        super.init()
        session.delegate = self
        session.activate()
    }

    func refresh() async {
        updateReachability()
        guard isReachable, !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        await send(.refresh)
    }

    func loadDetails(for itemID: UUID) async {
        guard isReachable, snapshot?.track?.id == itemID else { return }
        await send(.details, itemID: itemID)
    }

    func control(_ action: WatchPlaybackRequest.Action, for itemID: UUID, position: TimeInterval? = nil) async {
        guard isReachable, !isSendingCommand, snapshot?.track?.id == itemID else { return }
        if action == .seek {
            guard snapshot?.progress?.canSeek == true else { return }
        }
        isSendingCommand = true
        defer { isSendingCommand = false }
        await send(action, itemID: itemID, position: position)
    }

    private func send(
        _ action: WatchPlaybackRequest.Action, itemID: UUID? = nil, position: TimeInterval? = nil
    ) async {
        let request = WatchPlaybackRequest(action: action, itemID: itemID, position: position)
        guard let data = try? JSONEncoder().encode(request) else {
            return
        }
        let response: Data? = await withCheckedContinuation { continuation in
            session.sendMessageData(data) { @Sendable reply in
                continuation.resume(returning: reply)
            } errorHandler: { @Sendable _ in
                continuation.resume(returning: nil)
            }
        }
        if let response, receive(response) {
            connectionMessage = nil
        } else {
            updateReachability()
            connectionMessage = "Couldn’t reach MusiCards on iPhone."
        }
    }

    @discardableResult
    private func receive(_ data: Data) -> Bool {
        guard let update = try? JSONDecoder().decode(WatchPlaybackUpdate.self, from: data) else { return false }
        // A live reply can arrive ahead of an older background context.
        if let lastUpdate, update.date < lastUpdate.date { return true }
        lastUpdate = update
        return true
    }

    private func updateReachability() {
        isReachable = session.activationState == .activated && session.isReachable
    }

    nonisolated func session(
        _ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?
    ) {
        let data = session.receivedApplicationContext[WatchPlaybackSnapshot.contextKey] as? Data
        Task { @MainActor in
            if let data { receive(data) }
            await refresh()
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in await refresh() }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard let data = applicationContext[WatchPlaybackSnapshot.contextKey] as? Data else { return }
        Task { @MainActor in receive(data) }
    }
}
