import Foundation

/// Saved editor values, independent of the currently verified connection.
/// Passwords use this ID in Keychain, never the active connection's credential ID.
nonisolated struct NavidromeConnectionProfile: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var name: String
    var homeURL: URL?
    var remoteURL: URL?
    var username: String
}
