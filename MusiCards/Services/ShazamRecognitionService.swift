//
//  ShazamRecognitionService.swift
//  MusiCards
//

import Foundation

#if os(iOS)
import AVFAudio
import ShazamKit

struct ShazamMatch {
    let title: String
    let artist: String
    let album: String?
    let appleMusicID: String?
    let trackLengthMilliseconds: Int?
}

enum ShazamRecognitionError: Error {
    case microphonePermissionDenied
    case microphoneUnavailable
    case noMatch
    case missingTitleOrArtist
}

final class ShazamRecognitionService {
    private var activeSessionID: UUID?
    private var continuation: CheckedContinuation<ShazamMatch, Error>?

    func recognize() async throws -> ShazamMatch {
        try Task.checkCancellation()
        let session = SHSession()
        let sessionID = UUID()
        let audioEngine = AVAudioEngine()
        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(.record, mode: .default)
        defer { try? audioSession.setActive(false, options: .notifyOthersOnDeactivation) }
        try audioSession.setActive(true)

        let inputNode = audioEngine.inputNode
        let recordingFormat = inputNode.outputFormat(forBus: 0)
        guard recordingFormat.sampleRate > 0, recordingFormat.channelCount > 0 else {
            throw ShazamRecognitionError.microphoneUnavailable
        }

        let delegate = RecognitionDelegate(service: self, sessionID: sessionID)
        session.delegate = delegate
        activeSessionID = sessionID
        inputNode.installTap(
            onBus: 0,
            bufferSize: 2048,
            format: recordingFormat,
            block: Self.makeRealtimeTapHandler(for: session)
        )
        defer {
            activeSessionID = nil
            withExtendedLifetime(delegate) { session.delegate = nil }
            audioEngine.stop()
            inputNode.removeTap(onBus: 0)
        }
        audioEngine.prepare()

        let timeout = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(20))
            } catch {
                return
            }
            self?.finish(.failure(ShazamRecognitionError.noMatch), sessionID: sessionID)
        }
        defer { timeout.cancel() }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                do {
                    try audioEngine.start()
                } catch {
                    finish(.failure(error), sessionID: sessionID)
                }
            }
        } onCancel: { [weak self] in
            Task { @MainActor in
                self?.finish(.failure(CancellationError()), sessionID: sessionID)
            }
        }
    }

    private func finish(_ result: Result<ShazamMatch, Error>, sessionID: UUID) {
        guard activeSessionID == sessionID, let continuation else { return }
        self.continuation = nil
        continuation.resume(with: result)
    }

    func requestMicrophonePermission() async throws {
        let granted = await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
        try Task.checkCancellation()

        guard granted else {
            throw ShazamRecognitionError.microphonePermissionDenied
        }
    }

    // AVFAudio invokes this callback on its realtime audio queue.
    private nonisolated static func makeRealtimeTapHandler(
        for session: SHSession
    ) -> AVAudioNodeTapBlock {
        { buffer, audioTime in
            session.matchStreamingBuffer(buffer, at: audioTime)
        }
    }

    private func handleMatch(_ match: SHMatch, sessionID: UUID) {
        guard let item = match.mediaItems.first else {
            finish(.failure(ShazamRecognitionError.noMatch), sessionID: sessionID)
            return
        }

        guard let title = item.title,
              let artist = item.artist,
              !title.isEmpty,
              !artist.isEmpty
        else {
            finish(.failure(ShazamRecognitionError.missingTitleOrArtist), sessionID: sessionID)
            return
        }

        let result = ShazamMatch(
            title: title,
            artist: artist,
            album: item.subtitle,
            appleMusicID: item.appleMusicID,
            trackLengthMilliseconds: extractTrackLengthMilliseconds(from: item.webURL)
        )

        finish(.success(result), sessionID: sessionID)
    }

    private func extractTrackLengthMilliseconds(from url: URL?) -> Int? {
        guard let url,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let value = components.queryItems?.first(where: { $0.name == "trackLength" })?.value
        else {
            return nil
        }

        return Int(value)
    }

    private final class RecognitionDelegate: NSObject, SHSessionDelegate {
        private weak var service: ShazamRecognitionService?
        private let sessionID: UUID

        init(service: ShazamRecognitionService, sessionID: UUID) {
            self.service = service
            self.sessionID = sessionID
        }

        nonisolated func session(_ session: SHSession, didFind match: SHMatch) {
            Task { @MainActor [weak self] in
                guard let self else { return }
                service?.handleMatch(match, sessionID: sessionID)
            }
        }

        nonisolated func session(
            _ session: SHSession,
            didNotFindMatchFor signature: SHSignature,
            error: Error?
        ) {
            Task { @MainActor [weak self] in
                guard let self else { return }
                service?.finish(.failure(error ?? ShazamRecognitionError.noMatch), sessionID: sessionID)
            }
        }
    }
}
#endif
