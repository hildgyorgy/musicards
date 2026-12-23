import Foundation
import Observation

enum SyncOperationPhase: Equatable {
    case idle
    case preparing
    case generatingIndex
    case invalidatingIndex
    case synchronizing
    case publishingIndex
    case verifying
    case completed
    case completedWithRemainingChanges
    case synchronizationStopped
    case verificationStopped
    case synchronizationFailed
    case verificationFailed
}

@MainActor
@Observable
final class SyncViewModel {
    var configuration: SyncConfiguration
    var remoteDestinations: [DestinationProfile]
    var preview = SyncPreview()
    var onlineOnlyModifiedFileCount = 0
    var isChecking = false
    var errorMessage: String?
    private(set) var destinationSelectionError: String?
    var hasChecked = false
    var showSyncConfirmation = false
    var showLargeDeletionConfirmation = false
    private var pendingLargeDeletion: (configuration: SyncConfiguration, preview: SyncPreview)?
    var largeDeletionFileCount: Int { pendingLargeDeletion?.preview.deletedFiles.count ?? 0 }
    var isSyncing = false
    var isIndexingSource = false
    var sourceIndexSummary: LocalLibraryManifestGenerationSummary?

    var syncPhase = SyncOperationPhase.idle
    let rsyncStatus = RsyncStatusModel()
    let progress = SyncProgressModel()
    private var localVolumeRevision = 0

    @ObservationIgnored private let configurationStore: SyncConfigurationStore
    @ObservationIgnored private let remoteDestinationStore: RemoteDestinationStore
    @ObservationIgnored private let configurationValidator =
        SyncConfigurationValidator()
    @ObservationIgnored private let remoteLocationSetupService: any RemoteLocationSettingUp
    @ObservationIgnored private let probeRemoteForPairing: (SyncEngine) async throws -> Void
    @ObservationIgnored private let rsyncExecutableURL: URL?
    @ObservationIgnored private var activeEngine: SyncEngine?
    @ObservationIgnored private var activeMirrorTask: Task<Void, Never>?
    @ObservationIgnored private var activeSourceIndexTask: Task<Void, Never>?
    @ObservationIgnored private var pairingTask: Task<Void, Error>?
    @ObservationIgnored private var pairingEngine: SyncEngine?
    private var isQuitting = false
    private let metadataWorker: MetadataWorkerClient
    @ObservationIgnored private var sleepActivity: NSObjectProtocol?

    init(
        configurationStore: SyncConfigurationStore = SyncConfigurationStore(),
        remoteDestinationStore: RemoteDestinationStore = RemoteDestinationStore(),
        metadataWorker: MetadataWorkerClient = MetadataWorkerClient(),
        rsyncExecutableURL: URL? = BundledRsync.executableURL(),
        remoteLocationSetupService: any RemoteLocationSettingUp = RemoteLocationSetupService(),
        probeRemoteForPairing: @escaping (SyncEngine) async throws -> Void = {
            _ = try await $0.validateRemoteRsync(forPairing: true)
        }
    ) {
        self.configurationStore = configurationStore
        self.remoteDestinationStore = remoteDestinationStore
        self.metadataWorker = metadataWorker
        self.rsyncExecutableURL = rsyncExecutableURL
        self.remoteLocationSetupService = remoteLocationSetupService
        self.probeRemoteForPairing = probeRemoteForPairing
        configuration = configurationStore.load()
        remoteDestinations = remoteDestinationStore.load()
        migrateSelectedRemoteDestinationIfNeeded()
        rsyncStatus.selectDestination(configuration.destination)
        localVolumesDidChange()
    }

    var isBusy: Bool {
        isQuitting || isChecking || isSyncing || isIndexingSource
    }

    var hasWorkToFinish: Bool {
        isBusy || pairingTask != nil || rsyncStatus.hasWorkToFinish
    }

    func stopAndWaitForQuit() async {
        let mirror = activeMirrorTask
        let index = activeSourceIndexTask
        let pairing = pairingTask
        stopCurrentOperation()
        isQuitting = true
        pairing?.cancel()
        pairingEngine?.cancel()
        async let versionChecksFinished: Void = rsyncStatus.stopAndWait()
        await mirror?.value
        await index?.value
        _ = await pairing?.result
        await versionChecksFinished
    }

    var canCreateSourceIndex: Bool {
        !isBusy && !configuration.sourcePath.isEmpty
    }

    var sourceIndexStatusText: String {
        if isIndexingSource {
            return progress.title
        }

        guard let summary = sourceIndexSummary else {
            return "Creates or updates library.json in the source folder"
        }

        var parts = [
            "\(summary.indexedAlbumCount) releases",
            "\(summary.indexedTrackCount) tracks"
        ]
        if summary.skippedFolderCount > 0 {
            parts.append("\(summary.skippedFolderCount) folders skipped")
        }
        if let warning = summary.unreadableFileWarning { parts.append(warning) }
        if let warning = summary.unreadableDirectoryWarning { parts.append(warning) }
        if let warning = summary.missingReleaseMBIDFileWarning { parts.append(warning) }
        return parts.joined(separator: " · ")
    }

    var canCheck: Bool {
        !isBusy &&
            rsyncStatus.isLocalRsyncReady &&
            !configuration.sourcePath.isEmpty &&
            configuration.destination != .unconfigured
    }

    var canSync: Bool {
        !isBusy &&
            rsyncStatus.isLocalRsyncReady &&
            hasChecked &&
            syncPhase == .idle
    }

    var syncStatusText: String? {
        switch syncPhase {
        case .idle:
            return nil
        case .preparing:
            return "Checking rsync requirements"
        case .generatingIndex:
            return "Scanning music library and generating index"
        case .invalidatingIndex:
            return "Invalidating previous library index"
        case .synchronizing:
            return "Synchronization in progress"
        case .publishingIndex:
            return "Publishing library index"
        case .verifying:
            return "Synchronization complete — verifying"
        case .completed:
            return "Synchronization completed and verified"
        case .completedWithRemainingChanges:
            return "Verification found remaining changes"
        case .synchronizationStopped:
            return "Synchronization stopped"
        case .verificationStopped:
            return "Synchronization completed — verification stopped"
        case .synchronizationFailed:
            return "Synchronization failed"
        case .verificationFailed:
            return "Synchronization completed — verification failed"
        }
    }

    var displayedSyncSummary: SyncSummary? {
        switch syncPhase {
        case .completed,
             .completedWithRemainingChanges,
             .synchronizationStopped,
             .verificationStopped,
             .synchronizationFailed,
             .verificationFailed:
            return progress.completedSummary
        case .idle, .preparing, .generatingIndex, .invalidatingIndex, .synchronizing, .publishingIndex, .verifying:
            return nil
        }
    }

    var displayedLibraryIndexSyncSummary: LibraryIndexSyncSummary? {
        guard displayedSyncSummary != nil else { return nil }
        return progress.indexSummary
    }

    var destinationOptions: [DestinationProfile] {
        _ = localVolumeRevision
        var options = remoteDestinations

        if configuration.destination.kind == .local,
           !configuration.destination.path.isEmpty,
           configurationValidator.isLocalDestinationAvailable(
               configuration.destination
           ),
           (try? configurationValidator.validateLocalDestinationSafety(configuration.destination.path)) != nil,
           !options.contains(configuration.destination) {
            options.append(configuration.destination)
        }

        return options
    }

    func localVolumesDidChange() {
        localVolumeRevision += 1

        guard !isBusy, configuration.destination.kind == .local,
              !configuration.destination.path.isEmpty else {
            return
        }

        invalidatePreview(resetProgress: true)

        do {
            try configurationValidator.validateLocalDestinationSafety(configuration.destination.path)
            destinationSelectionError = nil
        } catch {
            destinationSelectionError = error.localizedDescription
            return
        }

        guard !configurationValidator.isLocalDestinationAvailable(
            configuration.destination
        ) else {
            return
        }

        errorMessage = SyncConfigurationValidator.ValidationError
            .localDestinationUnavailable(configuration.destination.path)
            .localizedDescription
    }

    var syncConfirmationMessage: String {
        var lines = [
            "The destination will be updated to match the source."
        ]

        if !preview.deletedFiles.isEmpty || !preview.deletedFolders.isEmpty {
            lines.append(
                "\(preview.deletedFiles.count) file(s) and " +
                "\(preview.deletedFolders.count) folder(s) will be deleted from the destination."
            )
        }

        if !preview.systemCleanup.isEmpty {
            lines.append(
                "\(preview.systemCleanup.count) system file(s) will be cleaned up."
            )
        }
        if !preview.typeChanges.isEmpty {
            lines.append("\(preview.typeChanges.count) destination item(s) will be replaced with a different file type.")
        }

        return lines.joined(separator: "\n\n")
    }

    func checkSync() {
        guard canCheck else { return }
        guard validateSelectedPaths() else { return }

        cancelLargeDeletion()
        isChecking = true
        errorMessage = nil
        hasChecked = false
        progress.clearCheckLog()
        preview = SyncPreview()
        onlineOnlyModifiedFileCount = 0
        progress.resetFileProgress()
        syncPhase = .idle
        progress.start(title: "Checking rsync requirements…")

        let engine = SyncEngine(configuration: configuration, rsyncExecutableURL: rsyncExecutableURL)
        activeEngine = engine
        let lineBuffer = RsyncLineBuffer()
        let drainTask = startProgressDrain(
            lineBuffer,
            tracksFileProgress: false
        )

        activeMirrorTask = Task { [weak self] in
            guard let self else { return }

            defer {
                drainTask.cancel()
                consumeProgressLines(
                    lineBuffer.drain(),
                    tracksFileProgress: false
                )
                progress.saveCheckLog()
                isChecking = false
                activeEngine = nil
                activeMirrorTask = nil
            }

            do {
                let result = try await makeSyncCoordinator(using: engine).check { lines in
                    lineBuffer.append(lines)
                } onPreviewStarted: {
                    progress.title = "Checking for changes…"
                }
                guard configuration == engine.configuration else {
                    throw MusicLibraryIndexError("The source or destination selection changed. Run Check again.")
                }

                consumeProgressLines(lineBuffer.drain(), tracksFileProgress: false)
                preview = result.preview
                onlineOnlyModifiedFileCount = result.onlineOnlyModifiedFileCount
                hasChecked = true
                progress.title = "Check completed"
            } catch SyncEngine.SyncEngineError.cancelled, is CancellationError {
                consumeProgressLines(
                    lineBuffer.drain(),
                    tracksFileProgress: false
                )
                errorMessage = nil
                progress.appendLog("Check was stopped by the user.")
                progress.title = "Check stopped"
            } catch {
                consumeProgressLines(
                    lineBuffer.drain(),
                    tracksFileProgress: false
                )
                let message = error.localizedDescription
                errorMessage = message
                progress.appendLog(message)
                progress.title = "Check failed"
            }
        }
    }

    func createSourceLibraryIndex() {
        guard canCreateSourceIndex else { return }

        let sourceURL = URL(
            fileURLWithPath: configuration.sourcePath,
            isDirectory: true
        )
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(
            atPath: sourceURL.path,
            isDirectory: &isDirectory
        ), isDirectory.boolValue else {
            errorMessage =
                "The source music folder is not available. " +
                "Choose it again before creating the index."
            return
        }

        isIndexingSource = true
        errorMessage = nil
        progress.start(title: "Finding audio files…", lines: ["— Scanning source music library —"])

        let task = Task { [weak self] in
            guard let self else { return }

            defer {
                isIndexingSource = false
                activeSourceIndexTask = nil
            }

            do {
                let summary = try await updateSourceLibraryIndex()
                try Task.checkCancellation()
                sourceIndexSummary = summary

                let result = summary.indexWasUpdated
                    ? "Library index created"
                    : "Library index is already up to date"
                progress.appendLog(
                    "\(result) · " +
                    "\(summary.indexedAlbumCount) releases · " +
                    "\(summary.indexedTrackCount) tracks"
                )
                progress.appendIndexWarnings(summary)
                progress.title = result
            } catch is CancellationError {
                progress.appendLog("Index creation was stopped by the user.")
                progress.title = "Index creation stopped"
            } catch {
                let message = error.localizedDescription
                errorMessage = message
                progress.appendLog(message)
                progress.title = "Index creation failed"
            }
        }
        activeSourceIndexTask = task
    }

    func performSync() {
        guard canSync else { return }
        guard validateSelectedPaths() else { return }

        if preview.deletedFiles.count > 100 {
            pendingLargeDeletion = (configuration, preview)
            showLargeDeletionConfirmation = true
            return
        }
        cancelLargeDeletion()
        startApprovedSync()
    }

    func confirmLargeDeletion() {
        let pending = pendingLargeDeletion
        cancelLargeDeletion()
        guard let pending, canSync, configuration == pending.configuration,
              !preview.hasNewDestructiveChanges(comparedTo: pending.preview),
              !pending.preview.hasNewDestructiveChanges(comparedTo: preview),
              validateSelectedPaths() else { return }
        startApprovedSync()
    }

    func cancelLargeDeletion() {
        showLargeDeletionConfirmation = false
        pendingLargeDeletion = nil
    }

    private func startApprovedSync() {
        let approvedPreview = preview
        isSyncing = true
        progress.resetFileProgress()
        syncPhase = .preparing
        errorMessage = nil
        beginSleepPrevention()
        progress.start(title: "Checking rsync requirements…")

        let engine = SyncEngine(configuration: configuration, rsyncExecutableURL: rsyncExecutableURL)
        activeEngine = engine
        let lineBuffer = RsyncLineBuffer()
        let drainTask = startProgressDrain(
            lineBuffer,
            tracksFileProgress: true
        )

        activeMirrorTask = Task { [weak self] in
            guard let self else { return }

            defer {
                drainTask.cancel()
                consumeProgressLines(
                    lineBuffer.drain(),
                    tracksFileProgress: true
                )
                isSyncing = false
                activeEngine = nil
                activeMirrorTask = nil
                endSleepPrevention()
            }

            do {
                let coordinator = makeSyncCoordinator(using: engine)
                try await coordinator.run(approvedPreview: approvedPreview) { lines in
                    lineBuffer.append(lines)
                } onEvent: { event in
                    self.handleSyncEvent(event, lineBuffer: lineBuffer)
                }
            } catch SyncEngine.SyncEngineError.cancelled, is CancellationError {
                consumeProgressLines(
                    lineBuffer.drain(),
                    tracksFileProgress: true
                )
                errorMessage = nil
                if progress.indexSummary.newIndexPublished {
                    syncPhase = .verificationStopped
                    progress.appendLog(
                        "Synchronization completed, but verification was stopped by the user."
                    )
                    progress.title = "Verification stopped"
                } else {
                    syncPhase = .synchronizationStopped
                    progress.appendLog(
                        "Synchronization was stopped by the user."
                    )
                    progress.title = "Synchronization stopped"
                }
            } catch {
                consumeProgressLines(
                    lineBuffer.drain(),
                    tracksFileProgress: true
                )
                if case .deletionLimitReached? = error as? SyncEngine.SyncEngineError {
                    invalidatePreview(resetProgress: false)
                }
                let message = error.localizedDescription
                if progress.indexSummary.newIndexPublished {
                    syncPhase = .verificationFailed
                    errorMessage =
                        "Synchronization completed, but verification failed. " +
                        message
                    progress.appendLog(errorMessage ?? message)
                    progress.title = "Verification failed"
                } else {
                    syncPhase = .synchronizationFailed
                    errorMessage = message
                    progress.appendLog(message)
                    progress.title = "Synchronization failed"
                }
            }
        }
    }

    private func makeSyncCoordinator(using engine: SyncEngine) -> SyncCoordinator {
        SyncCoordinator(
            transfer: engine,
            sourceDirectory: engine.configuration.sourcePath,
            requireSourceAudio: { try await self.requireSourceAudio(in: engine.configuration.sourcePath) },
            validateRsync: {
                let local = try await self.rsyncStatus.validateLocal(using: engine)
                self.progress.appendLog("Local \(local.displayLine)")
                if let remote = try await self.rsyncStatus.validateRemote(using: engine) {
                    self.progress.appendLog("Remote \(remote.displayLine)")
                }
            },
            generateIndex: { try await self.updateSourceLibraryIndex() },
            approvalIsCurrent: { self.configuration == engine.configuration && self.hasChecked }
        )
    }

    private func handleSyncEvent(
        _ event: SyncCoordinator.Event,
        lineBuffer: RsyncLineBuffer
    ) {
        switch event {
        case .generatingIndex:
            syncPhase = .generatingIndex
            progress.appendLog("— Scanning music library —")
        case .indexGenerated(let summary):
            progress.indexSummary.indexGenerated = true
            progress.indexSummary.musicBrainzReadyAlbumCount = summary.indexedAlbumCount
            progress.indexSummary.totalAlbumCount = summary.totalAlbumCount
            progress.appendLog(
                "Library index generated · \(summary.indexedAlbumCount) releases · \(summary.indexedTrackCount) tracks"
            )
            progress.appendIndexWarnings(summary)
        case .recheckingPreview:
            progress.startPreviewRecheck()
        case .previewRechecked(let freshPreview):
            consumeProgressLines(lineBuffer.drain(), tracksFileProgress: false)
            progress.prepareFileProgress(preview: freshPreview)
        case .approvalRequired(let result):
            consumeProgressLines(lineBuffer.drain(), tracksFileProgress: false)
            preview = result.preview
            onlineOnlyModifiedFileCount = result.onlineOnlyModifiedFileCount
            syncPhase = .idle
            let message = "The preview has new deletions or replacements. Review the updated preview and confirm Sync again."
            errorMessage = message
            progress.title = "Review the updated preview"
            progress.appendLog(message)
            progress.saveCheckLog(recheck: true)
        case .invalidatingIndex:
            syncPhase = .invalidatingIndex
            progress.title = "Invalidating previous library index…"
            progress.appendLog("— Invalidating previous library index —")
        case .indexInvalidated:
            consumeProgressLines(lineBuffer.drain(), tracksFileProgress: false)
            progress.indexSummary.previousIndexRemoved = true
            progress.appendLog("Previous destination index removed")
        case .transferring:
            syncPhase = .synchronizing
            progress.title = "Synchronizing…"
        case .transferFinished:
            consumeProgressLines(lineBuffer.drain(), tracksFileProgress: true)
        case .publishingIndex:
            syncPhase = .publishingIndex
            progress.title = "Publishing library index…"
            progress.appendLog("— Publishing library index —")
        case .verifying:
            consumeProgressLines(lineBuffer.drain(), tracksFileProgress: false)
            progress.indexSummary.newIndexPublished = true
            progress.appendLog("New destination index published")
            progress.completeFileProgress()
            syncPhase = .verifying
            progress.title = "Verifying…"
            progress.appendLog("— Verification —")
        case .verified(let verification):
            consumeProgressLines(lineBuffer.drain(), tracksFileProgress: false)
            hasChecked = true
            if verification.hasChanges {
                syncPhase = .completedWithRemainingChanges
                progress.title = "Verification found remaining changes"
                progress.appendLog("Verification found items that still differ from the source.")
            } else {
                syncPhase = .completed
                progress.title = "Synchronization completed"
            }
        }
    }

    func stopCurrentOperation() {
        guard isBusy else { return }

        if isIndexingSource {
            progress.title = "Stopping library scan…"
            activeSourceIndexTask?.cancel()
            return
        }

        progress.title = isSyncing
            ? "Stopping synchronization…"
            : "Stopping check…"
        activeMirrorTask?.cancel()
        activeEngine?.cancel()
    }

    func selectSource(path: String) {
        configuration.sourcePath = path.withTrailingSlash
        sourceIndexSummary = nil
        saveAndInvalidatePreview()
    }

    func selectDestination(_ profile: DestinationProfile) {
        if profile.kind == .local {
            do {
                try configurationValidator.validateLocalDestinationSafety(profile.path)
            } catch {
                destinationSelectionError = error.localizedDescription
                return
            }
        }
        destinationSelectionError = nil
        guard configuration.destination != profile else { return }

        configuration.destination = profile
        rsyncStatus.selectDestination(configuration.destination)
        saveAndInvalidatePreview()
    }

    func selectLocalDestination(path: String) {
        selectDestination(DestinationProfile(
            name: "Local folder",
            kind: .local,
            path: path.withTrailingSlash
        ))
    }

    func addRemoteDestination(_ profile: DestinationProfile) {
        guard profile.kind == .remote else { return }

        if let index = remoteDestinations.firstIndex(where: { $0.id == profile.id }) {
            remoteDestinations[index] = profile
        } else {
            remoteDestinations.append(profile)
        }
        remoteDestinationStore.save(remoteDestinations)
        selectDestination(profile)
    }

    func pairAndAddRemoteDestination(
        _ profile: DestinationProfile,
        password: String,
        approvedHostFingerprint: String?
    ) async throws {
        guard !isQuitting, pairingTask == nil else { throw CancellationError() }
        var testConfiguration = configuration
        testConfiguration.destination = profile
        let engine = SyncEngine(configuration: testConfiguration)
        let task = Task {
            try await pairRemoteDestination(
                profile, password: password, approvedHostFingerprint: approvedHostFingerprint, using: engine
            )
        }
        pairingEngine = engine
        pairingTask = task
        defer {
            pairingTask = nil
            pairingEngine = nil
        }
        try await task.value
    }

    private func pairRemoteDestination(
        _ profile: DestinationProfile,
        password: String,
        approvedHostFingerprint: String?,
        using engine: SyncEngine
    ) async throws {
        let testConfiguration = engine.configuration

        // Reject malformed SSH configuration before creating keys or trying
        // either the direct SSH probe or ssh-copy-id pairing flow.
        try SyncConfigurationValidator().validate(testConfiguration)

        try await remoteLocationSetupService.ensureKeyPair(
            at: testConfiguration.sshKeyPath
        )
        try Task.checkCancellation()

        if let approvedHostFingerprint {
            try await remoteLocationSetupService.approveHostKey(for: profile, fingerprint: approvedHostFingerprint)
            try Task.checkCancellation()
        }
        do {
            try await probeRemoteForPairing(engine)
        } catch SSHInvocation.PairingFailure.authenticationRequired {
            try Task.checkCancellation()
            guard !password.isEmpty else {
                throw RemoteLocationSetupService.SetupError.passwordRequired
            }
            try await remoteLocationSetupService.installPublicKey(
                for: profile,
                password: password,
                privateKeyPath: testConfiguration.sshKeyPath,
                fingerprint: approvedHostFingerprint
            )
            try Task.checkCancellation()
            try await probeRemoteForPairing(engine)
        }

        try Task.checkCancellation()
        addRemoteDestination(profile)
    }

    func removeCurrentRemoteDestination() {
        guard configuration.destination.kind == .remote else { return }

        remoteDestinations.removeAll { $0.id == configuration.destination.id }
        remoteDestinationStore.save(remoteDestinations)
        configuration.destination = .unconfigured
        rsyncStatus.selectDestination(configuration.destination)
        saveAndInvalidatePreview()
    }

    func loadRsyncVersion() async {
        guard !isQuitting else { return }
        await rsyncStatus.loadLocal(configuration: configuration)
    }

    func loadRemoteRsyncVersion() async {
        guard !isQuitting else { return }
        await rsyncStatus.loadRemote(configuration: configuration)
    }

    private func saveAndInvalidatePreview() {
        configurationStore.save(configuration)
        invalidatePreview(resetProgress: true)
    }

    private func migrateSelectedRemoteDestinationIfNeeded() {
        let selected = configuration.destination
        guard selected.kind == .remote,
              !remoteDestinations.contains(where: { $0.id == selected.id }) else {
            return
        }

        remoteDestinations.append(selected)
        remoteDestinationStore.save(remoteDestinations)
    }

    private func validateSelectedPaths() -> Bool {
        do {
            try configurationValidator.validate(configuration)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    private func startProgressDrain(
        _ lineBuffer: RsyncLineBuffer,
        tracksFileProgress: Bool
    ) -> Task<Void, Never> {
        Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(50))
                } catch {
                    break
                }

                guard let self else { return }
                consumeProgressLines(
                    lineBuffer.drain(),
                    tracksFileProgress: tracksFileProgress
                )
            }
        }
    }

    private func consumeProgressLines(_ lines: [String], tracksFileProgress: Bool) {
        progress.consume(lines, tracksFileProgress: tracksFileProgress && syncPhase == .synchronizing)
    }

    private func requireSourceAudio(in sourcePath: String) async throws {
        let sourceURL = URL(fileURLWithPath: sourcePath, isDirectory: true)
        let scanTask = Task.detached(priority: .utility) {
            try LocalLibraryScanner.enumerateAudioFiles(in: sourceURL, stopAfterFirst: true)
        }
        let candidates = try await withTaskCancellationHandler {
            try await scanTask.value
        } onCancel: {
            scanTask.cancel()
        }
        try Task.checkCancellation()
        guard !candidates.files.isEmpty else {
            throw MusicLibraryIndexError(
                "The source contains no supported audio files. Choose a music folder before synchronizing."
            )
        }
    }

    private func updateSourceLibraryIndex()
        async throws -> LocalLibraryManifestGenerationSummary {
        let sourceURL = URL(
            fileURLWithPath: configuration.sourcePath,
            isDirectory: true
        )
        progress.title = "Updating library index…"
        return try await LocalLibraryManifestGenerator.generate(
            in: sourceURL,
            metadataWorker: metadataWorker
        ) { [weak self] message in
            guard !Task.isCancelled else { return }
            self?.progress.title = message
        }
    }

    private func invalidatePreview(resetProgress: Bool) {
        preview = SyncPreview()
        onlineOnlyModifiedFileCount = 0
        hasChecked = false
        progress.clearCheckLog()
        showSyncConfirmation = false
        cancelLargeDeletion()
        errorMessage = nil

        if resetProgress {
            progress.resetFileProgress()
            syncPhase = .idle
        }
    }

    private func beginSleepPrevention() {
        guard sleepActivity == nil else { return }

        sleepActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "MusiCards Sync is synchronizing the music library."
        )
    }

    private func endSleepPrevention() {
        guard let sleepActivity else { return }

        ProcessInfo.processInfo.endActivity(sleepActivity)
        self.sleepActivity = nil
    }
}

private extension String {
    var withTrailingSlash: String {
        hasSuffix("/") ? self : self + "/"
    }
}
