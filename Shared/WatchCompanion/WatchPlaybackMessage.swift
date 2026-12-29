import Foundation

nonisolated struct WatchPlaybackRequest: Codable, Sendable {
    enum Action: String, Codable, Sendable {
        case refresh, play, pause, previous, next, seek, details
    }

    let action: Action
    let itemID: UUID?
    let position: TimeInterval?
}

nonisolated struct WatchPlaybackSnapshot: Codable, Equatable, Sendable {
    static let contextKey = "playback"

    struct Track: Codable, Equatable, Sendable {
        let id: UUID
        let title: String
        let artist: String
        let album: String
        let hasRecordingID: Bool
        let artworkThumbnail: Data?
    }

    struct Progress: Codable, Equatable, Sendable {
        let duration: TimeInterval
        let position: TimeInterval
        let sampledAt: Date
        let isAdvancing: Bool
        let canSeek: Bool

        func position(at date: Date) -> TimeInterval {
            let elapsed = isAdvancing ? max(date.timeIntervalSince(sampledAt), 0) : 0
            return min(position + elapsed, duration)
        }
    }

    struct Credits: Codable, Equatable, Sendable {
        struct Group: Codable, Equatable, Sendable {
            let role: String
            let names: [String]
        }

        let creators: [Group]
        let workHierarchy: [String]
        let performers: [Group]
        let technical: [Group]
        let notes: [String]
    }

    enum DetailStatus: String, Codable, Sendable {
        case unavailable, pending, loading, loaded, failed
    }

    let track: Track?
    let isPlaying: Bool
    let isLoading: Bool
    let hasPrevious: Bool
    let hasNext: Bool
    let progress: Progress?
    let detailStatus: DetailStatus
    let credits: Credits?
}

nonisolated struct WatchPlaybackUpdate: Codable, Sendable {
    let date: Date
    let snapshot: WatchPlaybackSnapshot
}
