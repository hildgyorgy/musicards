#if os(iOS)
import Foundation
import Observation
import OSLog

@MainActor
@Observable
final class DiscoveryModel {
    nonisolated private static let shazamLogger = Logger(
        subsystem: "hu.hildgyorgy.musicards",
        category: "Shazam"
    )
    private let shazamService = ShazamRecognitionService()
    private let appleMusicLookup: AppleMusicReleaseLookup
    private(set) var nowPlayingMatch: AppleMusicReleaseLookup.Match?
    private(set) var isShazamListening = false
    private(set) var shazamStatusMessage: String?

    var nowPlayingRelease: SearchReleaseRow? { nowPlayingMatch?.release }

    init(service: MusicBrainzService) {
        appleMusicLookup = AppleMusicReleaseLookup(service: service)
    }

    func start() {
        appleMusicLookup.start { [weak self] in self?.nowPlayingMatch = $0 }
    }

    func startShazamSearch(playbackController: PlaybackController, onMatch: @escaping (ShazamMatch) -> Void) {
        guard !isShazamListening else { return }

        isShazamListening = true
        shazamStatusMessage = nil

        Task {
            do {
                try await shazamService.requestMicrophonePermission()
                let match = try await playbackController.withSystemAudioPausedForMicrophone {
                    try await shazamService.recognize()
                }

                Self.shazamLogger.debug(
                    "Shazam match artist=\(match.artist, privacy: .private) title=\(match.title, privacy: .private)"
                )

                onMatch(match)

                isShazamListening = false
                shazamStatusMessage = nil

            } catch {
                let nsError = error as NSError
                Self.shazamLogger.error(
                    "Shazam recognition failed domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public) detail=\(nsError.localizedDescription, privacy: .private)"
                )

                shazamStatusMessage = shazamMessage(for: error)

                Task {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    shazamStatusMessage = nil
                }

                isShazamListening = false
            }
        }
    }

    private func shazamMessage(for error: Error) -> String {
        if let shazamError = error as? ShazamRecognitionError {
            switch shazamError {
            case .microphonePermissionDenied:
                return "Microphone access denied"
            case .microphoneUnavailable:
                return "Microphone unavailable"
            case .noMatch:
                return "No match"
            case .missingTitleOrArtist:
                return "Incomplete Shazam match"
            }
        }

        return "Shazam failed"
    }
}
#endif
