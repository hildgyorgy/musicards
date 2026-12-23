import Foundation
import Observation

enum LocalRsyncStatus: Equatable {
    case checking
    case available(RsyncVersionInfo)
    case unavailable
    case tooOld(RsyncVersionInfo)
    case missingIconv(RsyncVersionInfo)
}

enum RemoteRsyncStatus: Equatable {
    case notApplicable
    case checking(destinationName: String)
    case available(destinationName: String, info: RsyncVersionInfo)
    case failed(destinationName: String, message: String)
}

@MainActor
@Observable
final class RsyncStatusModel {
    var localRsyncStatus = LocalRsyncStatus.checking
    var remoteRsyncStatus = RemoteRsyncStatus.notApplicable

    private let readLocal: @Sendable (SyncEngine) throws -> RsyncVersionInfo
    private let readRemote: (SyncEngine) async throws -> RsyncVersionInfo?
    @ObservationIgnored private var remoteDestinationID: UUID?
    @ObservationIgnored private var remoteRequestID = UUID()
    @ObservationIgnored private var backgroundChecks: [UUID: (SyncEngine, Task<Void, Never>)] = [:]

    init(
        readLocal: @escaping @Sendable (SyncEngine) throws -> RsyncVersionInfo = { try $0.rsyncVersionInfo() },
        readRemote: @escaping (SyncEngine) async throws -> RsyncVersionInfo? = { try await $0.validateRemoteRsync() }
    ) {
        self.readLocal = readLocal
        self.readRemote = readRemote
    }

    var hasWorkToFinish: Bool { !backgroundChecks.isEmpty }

    func stopAndWait() async {
        let checks = Array(backgroundChecks.values)
        for (engine, task) in checks {
            task.cancel()
            engine.cancel()
        }
        for (_, task) in checks {
            await task.value
        }
    }

    func selectDestination(_ destination: DestinationProfile) {
        remoteRequestID = UUID()
        remoteDestinationID = destination.kind == .remote ? destination.id : nil
        remoteRsyncStatus = destination.kind == .remote
            ? .checking(destinationName: destination.name)
            : .notApplicable
    }

    func loadLocal(configuration: SyncConfiguration) async {
        let engine = SyncEngine(configuration: configuration)
        await runBackgroundCheck(using: engine) {
            _ = try? await self.validateLocal(using: engine)
        }
    }

    func loadRemote(configuration: SyncConfiguration) async {
        guard configuration.destination.kind == .remote else {
            selectDestination(configuration.destination)
            return
        }
        let engine = SyncEngine(configuration: configuration)
        let requestID = beginRemoteCheck(for: configuration.destination)
        await runBackgroundCheck(using: engine) {
            _ = try? await self.readRemoteStatus(using: engine, requestID: requestID, background: true)
        }
    }

    private func runBackgroundCheck(
        using engine: SyncEngine,
        operation: @escaping @MainActor () async -> Void
    ) async {
        let id = UUID()
        let task = Task { await operation() }
        backgroundChecks[id] = (engine, task)
        defer { backgroundChecks.removeValue(forKey: id) }
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
            engine.cancel()
        }
    }

    func validateRemote(using engine: SyncEngine) async throws -> RsyncVersionInfo? {
        let destination = engine.configuration.destination
        guard destination.kind == .remote else { return nil }
        let requestID = beginRemoteCheck(for: destination)
        return try await readRemoteStatus(using: engine, requestID: requestID, background: false)
    }

    private func beginRemoteCheck(for destination: DestinationProfile) -> UUID {
        let requestID = UUID()
        if remoteDestinationID == destination.id {
            remoteRequestID = requestID
            remoteRsyncStatus = .checking(destinationName: destination.name)
        }
        return requestID
    }

    private func readRemoteStatus(
        using engine: SyncEngine,
        requestID: UUID,
        background: Bool
    ) async throws -> RsyncVersionInfo? {
        let name = engine.configuration.destination.name
        do {
            let info = try await readRemote(engine)
            if let info, remoteRequestID == requestID, !background || !Task.isCancelled {
                remoteRsyncStatus = .available(destinationName: name, info: info)
            }
            return info
        } catch {
            if background {
                if case SyncEngine.SyncEngineError.cancelled = error { throw error }
                if Task.isCancelled { throw error }
            }
            if remoteRequestID == requestID {
                remoteRsyncStatus = .failed(destinationName: name, message: error.localizedDescription)
            }
            throw error
        }
    }

    func validateLocal(
        using engine: SyncEngine
    ) async throws -> RsyncVersionInfo {
        let info: RsyncVersionInfo

        let readLocal = self.readLocal
        do {
            info = try await Task.detached(priority: .utility) {
                try readLocal(engine)
            }.value
        } catch {
            localRsyncStatus = .unavailable
            throw error
        }

        if info.version < RsyncRequirements.localMinimum {
            localRsyncStatus = .tooOld(info)
        } else if !info.supportsIconv {
            localRsyncStatus = .missingIconv(info)
        } else {
            localRsyncStatus = .available(info)
        }

        try SyncEngine.validate(
            info,
            location: "local",
            minimum: RsyncRequirements.localMinimum
        )

        return info
    }

    var isLocalRsyncReady: Bool {
        if case .available = localRsyncStatus {
            return true
        }

        return false
    }

    var localRsyncVersionText: String {
        switch localRsyncStatus {
        case .checking:
            return "Local   detecting external rsync…"
        case .available(let info):
            return "Local   \(info.displayLine)"
        case .unavailable:
            return "Local   rsync not available"
        case .tooOld(let info):
            return "Local   rsync \(info.version.displayString) — requires \(RsyncRequirements.localMinimum.displayString) or newer"
        case .missingIconv(let info):
            return "Local   rsync \(info.version.displayString) — iconv support required"
        }
    }

    var localRsyncStatusIsError: Bool {
        switch localRsyncStatus {
        case .checking, .available:
            return false
        case .unavailable, .tooOld, .missingIconv:
            return true
        }
    }

    var remoteRsyncVersionText: String? {
        switch remoteRsyncStatus {
        case .notApplicable:
            return nil
        case .checking(let destinationName):
            return "Remote  detecting rsync… · \(destinationName)"
        case .available(let destinationName, let info):
            return "Remote  \(info.displayLine) · \(destinationName)"
        case .failed(let destinationName, _):
            return "Remote  rsync unavailable · \(destinationName)"
        }
    }

    var remoteRsyncStatusIsError: Bool {
        if case .failed = remoteRsyncStatus {
            return true
        }

        return false
    }

    var remoteRsyncHelpText: String {
        switch remoteRsyncStatus {
        case .failed(_, let message):
            return message
        default:
            return "The selected remote destination uses this rsync executable."
        }
    }

}
