//
//  ClassicalMetadataStore.swift
//  MusiCards
//
//  Ported from MBViewer. Adapted to MusiCards' MusicBrainzService init pattern.
//

import Foundation
import Combine
import OSLog

@MainActor
final class ClassicalMetadataStore: ObservableObject {
    nonisolated private static let logger = Logger(
        subsystem: "hu.hildgyorgy.musicards",
        category: "ClassicalMetadata"
    )

    // MARK: - Published state

    /// Maps recordingID → composer name. Updates trigger view re-render.
    @Published private(set) var composerNames: [String: String] = [:]
    @Published private(set) var failedRecordingIDs: Set<String> = []

    // MARK: - Private

    private let service: any TrackDetailServing
    private struct WorkCredit: Sendable {
        let workID: String
        let composer: String?
    }

    private var recordingWorkRequests: [String: Task<WorkCredit?, Error>] = [:]
    private var completedRecordings: Set<String> = []

    // MARK: - Init

    init(service: any TrackDetailServing) {
        self.service = service
    }

    // MARK: - Public interface

    func composerName(for recordingID: String?) -> String? {
        guard let recordingID else { return nil }
        return composerNames[recordingID]
    }

    func preload(for tracks: [MBTrack]) async {
        var seenRecordings = Set<String>()
        var failedWorks = Set<String>()
        for track in tracks {
            guard !Task.isCancelled else { return }
            guard let recording = track.recording else { continue }
            let recordingID = recording.id
            if let name = Self.embeddedComposer(for: track) {
                if composerNames[recordingID] != name { composerNames[recordingID] = name }
                completedRecordings.insert(recordingID)
                failedRecordingIDs.remove(recordingID)
                continue
            }
            guard seenRecordings.insert(recordingID).inserted,
                  !completedRecordings.contains(recordingID) else { continue }
            failedRecordingIDs.remove(recordingID)

            var workID: String?
            do {
                let credit = try await recordingWorkRequest(for: recordingID).value
                try Task.checkCancellation()
                workID = credit?.workID
                if let composer = credit?.composer {
                    if composerNames[recordingID] == nil { composerNames[recordingID] = composer }
                } else if let workID {
                    // Movements linked to the same failed work can all retry
                    // on the next pass without each making its own request.
                    if failedWorks.contains(workID) {
                        if !completedRecordings.contains(recordingID) {
                            failedRecordingIDs.insert(recordingID)
                        }
                        continue
                    }
                    let work = try await service.fetchWork(id: workID)
                    try Task.checkCancellation()
                    if let name = Self.composerName(from: work.relations), composerNames[recordingID] == nil {
                        composerNames[recordingID] = name
                    }
                }
                completedRecordings.insert(recordingID)
                failedRecordingIDs.remove(recordingID)
            } catch {
                guard !Task.isCancelled else { return }
                guard !(error is CancellationError), !completedRecordings.contains(recordingID) else { continue }
                if let workID { failedWorks.insert(workID) }
                failedRecordingIDs.insert(recordingID)
                let nsError = error as NSError
                Self.logger.error(
                    "Classical metadata load failed domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public) detail=\(nsError.localizedDescription, privacy: .private)"
                )
            }
        }
    }

    private func recordingWorkRequest(for recordingID: String) -> Task<WorkCredit?, Error> {
        if let existing = recordingWorkRequests[recordingID] { return existing }

        let request = Task<WorkCredit?, Error> {
            do {
                let recording = try await service.fetchRecording(id: recordingID)
                guard let work = Self.firstWork(in: recording) else { return nil }
                return WorkCredit(workID: work.id.lowercased(), composer: Self.composerName(from: work.relations))
            } catch {
                recordingWorkRequests.removeValue(forKey: recordingID)
                throw error
            }
        }
        recordingWorkRequests[recordingID] = request
        return request
    }

    static func embeddedComposer(for track: MBTrack) -> String? {
        guard let recording = track.recording else { return nil }
        return composerName(from: firstWork(in: recording)?.relations)
    }

    private static func firstWork(in recording: MBRecording) -> MBWorkReference? {
        recording.relations?.first(where: { $0.work != nil })?.work
    }

    private static func composerName(from relations: [MBRelation]?) -> String? {
        relations?
            .first(where: { ($0.type ?? "").lowercased() == "composer" })?
            .artist?
            .name
    }
}
