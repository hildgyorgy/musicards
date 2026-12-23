import Combine
import Foundation
import OSLog

nonisolated enum NavidromeEndpointState: Equatable, Sendable {
    case notConfigured, checking, local, remote
    case unavailable(NavidromeConnectionStoreError)

    var failure: NavidromeConnectionStoreError? {
        guard case .unavailable(let error) = self else { return nil }
        return error
    }
}

enum NavidromeConnectionStatus: String {
    case profileSaved = "Connection profile saved."
    case verified = "Navidrome connection verified and saved."
    case partiallyVerified = "Navidrome connection saved. The other address could not be verified from this network."
    case removed = "Navidrome server removed."
}

@MainActor
final class NavidromeConnectionStore: ObservableObject {
    nonisolated private static let logger = Logger(
        subsystem: "hu.hildgyorgy.musicards",
        category: "NavidromeConnection"
    )

    @Published var serverName = ""
    @Published var homeServerURL = ""
    @Published var remoteServerURL = ""
    @Published var username = ""
    @Published var password = ""

    @Published private(set) var connectionProfiles: [NavidromeConnectionProfile] = []
    @Published private(set) var selectedConnectionProfileID: UUID?

    @Published private(set) var savedProfile: NavidromeServerProfile?
    @Published private(set) var identity: NavidromeServerIdentity?
    @Published private(set) var homeBaseURL: URL?
    @Published private(set) var remoteBaseURL: URL?
    @Published private(set) var isConnecting = false
    @Published private(set) var connectionStatus: NavidromeConnectionStatus?
    var statusMessage: String? { connectionStatus?.rawValue }
    @Published private(set) var errorMessage: String?
    @Published private(set) var hasStoredPassword = false
    @Published private(set) var endpointState: NavidromeEndpointState = .notConfigured
    /// Changes only after the profile, credentials and endpoint form a complete
    /// snapshot (or have all been removed), never during partial @Published updates.
    @Published private(set) var catalogConnectionRevision = 0
    /// Explicit activation or removal, independent of HOME/REMOTE failover.
    @Published private(set) var connectionActivationRevision = 0

    var canUseRenderer: Bool { endpointState == .local && homeBaseURL != nil }

    var activeEndpointURL: URL? {
        switch endpointState {
        case .local, .remote: savedProfile?.baseURL
        default: nil
        }
    }

    private struct PersistedConnection: Codable {
        let profile: NavidromeServerProfile
        let identity: NavidromeServerIdentity
        let homeBaseURL: URL?
        let remoteBaseURL: URL?
        let connectionProfileID: UUID?

        init(
            profile: NavidromeServerProfile,
            identity: NavidromeServerIdentity,
            homeBaseURL: URL?,
            remoteBaseURL: URL?,
            connectionProfileID: UUID? = nil
        ) {
            self.connectionProfileID = connectionProfileID
            self.profile = profile
            self.identity = identity
            self.homeBaseURL = homeBaseURL
            self.remoteBaseURL = remoteBaseURL
        }

        private enum CodingKeys: String, CodingKey {
            case profile
            case identity
            case homeBaseURL
            case remoteBaseURL
            case connectionProfileID
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            profile = try container.decode(
                NavidromeServerProfile.self,
                forKey: .profile
            )
            identity = try container.decode(
                NavidromeServerIdentity.self,
                forKey: .identity
            )
            homeBaseURL = try container.decodeIfPresent(
                URL.self,
                forKey: .homeBaseURL
            )
            remoteBaseURL = try container.decodeIfPresent(
                URL.self,
                forKey: .remoteBaseURL
            )
            connectionProfileID = try container.decodeIfPresent(UUID.self, forKey: .connectionProfileID)
        }
    }

    /// Kept only so existing installations can migrate the old OUTPUT setting.
    private struct PersistedRendererConnection: Codable {
        let profileID: UUID
        let baseURL: URL
    }

    private let defaults: UserDefaults
    private let credentialStore: any NavidromeCredentialStoring
    private let verificationClient: any NavidromeIdentifying
    private let reachabilityClient: any NavidromeIdentifying
    private let storageKey = "NavidromeServerConnection.v1"
    private let profilesStorageKey = "NavidromeConnectionProfiles.v1"
    private var activeConnectionProfileID: UUID?
    private var draftCredentialReference: UUID?
    private struct EditorCredentialComparison: Equatable {
        var differsFromSelected = false
        var matchesActive = false
    }
    @Published private var editorCredentials = EditorCredentialComparison()
    private var profileStorageIsReadable = true
    private let rendererStorageKey = "NavidromeRendererConnection.v1"
    private var pendingVerificationID: UUID?
    private var pendingVerificationTask: Task<Void, Never>?
    private var reachabilityTask: Task<Void, Never>?
    private var reachabilityGeneration: UInt64 = 0
    private var lastReachabilityCheck: Date?

    init(
        defaults: UserDefaults = .standard,
        credentialStore: any NavidromeCredentialStoring = NavidromeCredentialStore(),
        client: (any NavidromeIdentifying)? = nil,
        reachabilityClient: (any NavidromeIdentifying)? = nil
    ) {
        self.defaults = defaults
        self.credentialStore = credentialStore

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 2.5
        configuration.timeoutIntervalForResource = 4
        let probeClient = OpenSubsonicClient(
            session: URLSession(configuration: configuration)
        )
        self.verificationClient = client ?? probeClient
        self.reachabilityClient = reachabilityClient ?? probeClient
        loadSavedConnection()
        loadConnectionProfiles()
        refreshEditorCredentialComparison()
    }

    // MARK: - Saved connection profiles (editor only, never playback routing)

    var canSaveConnectionProfile: Bool {
        guard profileStorageIsReadable, !isConnecting,
              !serverName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard let selected = connectionProfiles.first(where: { $0.id == selectedConnectionProfileID }) else { return true }
        if serverName.trimmingCharacters(in: .whitespacesAndNewlines) != selected.name
            || homeServerURL.trimmingCharacters(in: .whitespacesAndNewlines) != (selected.homeURL?.absoluteString ?? "")
            || remoteServerURL.trimmingCharacters(in: .whitespacesAndNewlines) != (selected.remoteURL?.absoluteString ?? "")
            || username.trimmingCharacters(in: .whitespacesAndNewlines) != selected.username
            || !password.isEmpty { return true }
        return editorCredentials.differsFromSelected
    }

    var isDraftConnectionCurrent: Bool {
        guard isConfigured, let active = savedProfile, password.isEmpty,
              username.trimmingCharacters(in: .whitespacesAndNewlines) == active.username,
              homeServerURL.trimmingCharacters(in: .whitespacesAndNewlines) == (homeBaseURL?.absoluteString ?? ""),
              remoteServerURL.trimmingCharacters(in: .whitespacesAndNewlines) == (remoteBaseURL?.absoluteString ?? ""),
              let reference = draftCredentialReference else { return false }
        if reference == active.id { return hasStoredPassword }
        return editorCredentials.matchesActive
    }

    /// Keep only comparison results in editor state. Connect and playback still
    /// obtain credentials directly from the store when they need them.
    private func refreshEditorCredentialComparison() {
        var comparison = EditorCredentialComparison()
        if let reference = draftCredentialReference {
            let selectedID = selectedConnectionProfileID.flatMap { id in
                connectionProfiles.contains(where: { $0.id == id }) && id != reference ? id : nil
            }
            let activeID = savedProfile.flatMap { $0.id != reference ? $0.id : nil }
            if selectedID != nil || activeID != nil {
                let draftPassword = try? credentialStore.password(for: reference)
                if let selectedID {
                    comparison.differsFromSelected = draftPassword != (try? credentialStore.password(for: selectedID))
                }
                if let activeID, let draftPassword {
                    comparison.matchesActive = draftPassword == (try? credentialStore.password(for: activeID))
                }
            }
        }
        if editorCredentials != comparison { editorCredentials = comparison }
    }

    func newConnectionProfile() {
        cancelPendingVerification()
        selectedConnectionProfileID = nil
        draftCredentialReference = nil
        serverName = ""
        homeServerURL = ""
        remoteServerURL = ""
        username = ""
        password = ""
        hasStoredPassword = false
        refreshEditorCredentialComparison()
        errorMessage = nil
        connectionStatus = nil
    }

    func selectConnectionProfile(_ id: UUID) {
        guard let profile = connectionProfiles.first(where: { $0.id == id }) else { return }
        cancelPendingVerification()
        selectedConnectionProfileID = id
        draftCredentialReference = id
        serverName = profile.name
        homeServerURL = profile.homeURL?.absoluteString ?? ""
        remoteServerURL = profile.remoteURL?.absoluteString ?? ""
        username = profile.username
        password = ""
        connectionStatus = nil
        errorMessage = nil
        do { hasStoredPassword = try credentialStore.password(for: id) != nil }
        catch { hasStoredPassword = false; errorMessage = error.localizedDescription }
        refreshEditorCredentialComparison()
    }

    func saveConnectionProfile() {
        refreshEditorCredentialComparison()
        guard canSaveConnectionProfile else { return }
        defer { refreshEditorCredentialComparison() }
        do {
            let home = try validatedHomeAddress(homeServerURL)
            let remote = try validatedRemoteAddress(remoteServerURL)
            guard home != nil || remote != nil else { throw NavidromeConnectionStoreError.addressRequired }
            let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !user.isEmpty else { throw NavidromeProfileValidationError.usernameRequired }
            let id = selectedConnectionProfileID ?? UUID()
            let profile = NavidromeConnectionProfile(
                id: id, name: serverName.trimmingCharacters(in: .whitespacesAndNewlines),
                homeURL: home, remoteURL: remote, username: user
            )
            var profiles = connectionProfiles
            if let index = profiles.firstIndex(where: { $0.id == id }) { profiles[index] = profile }
            else { profiles.append(profile) }
            let encoded = try JSONEncoder().encode(profiles)
            let matchesActive = isDraftConnectionCurrent
            let storedPassword = try draftCredentialReference.flatMap { try credentialStore.password(for: $0) }
            let profilePassword = password.isEmpty ? storedPassword : password
            if let profilePassword { try credentialStore.save(password: profilePassword, for: id) }
            defaults.set(encoded, forKey: profilesStorageKey)
            connectionProfiles = profiles
            selectedConnectionProfileID = id
            draftCredentialReference = id
            serverName = profile.name
            homeServerURL = home?.absoluteString ?? ""
            remoteServerURL = remote?.absoluteString ?? ""
            username = user
            password = ""
            hasStoredPassword = profilePassword != nil
            if matchesActive, let active = savedProfile, let identity {
                activeConnectionProfileID = id
                try persist(profile: active, identity: identity, homeBaseURL: homeBaseURL, remoteBaseURL: remoteBaseURL)
            }
            errorMessage = nil
            connectionStatus = .profileSaved
        } catch { errorMessage = error.localizedDescription }
    }

    func deleteConnectionProfile(_ id: UUID) {
        guard profileStorageIsReadable, !isConnecting,
              connectionProfiles.contains(where: { $0.id == id }) else { return }
        defer { refreshEditorCredentialComparison() }
        do {
            let profiles = connectionProfiles.filter { $0.id != id }
            let encoded = try JSONEncoder().encode(profiles)
            // Its credential slot is separate, even when this profile is active.
            try credentialStore.deletePassword(for: id)
            if activeConnectionProfileID == id {
                activeConnectionProfileID = nil
                if let active = savedProfile, let identity {
                    try persist(profile: active, identity: identity, homeBaseURL: homeBaseURL, remoteBaseURL: remoteBaseURL)
                }
            }
            defaults.set(encoded, forKey: profilesStorageKey)
            connectionProfiles = profiles
            if selectedConnectionProfileID == id { newConnectionProfile() }
            errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
    }

    private func loadConnectionProfiles() {
        do {
            if let data = defaults.data(forKey: profilesStorageKey) {
                let profiles = try JSONDecoder().decode([NavidromeConnectionProfile].self, from: data)
                guard Set(profiles.map(\.id)).count == profiles.count,
                      !profiles.contains(where: { $0.id == savedProfile?.id }) else {
                    throw NavidromeConnectionStoreError.invalidSavedProfiles
                }
                connectionProfiles = profiles
                selectedConnectionProfileID = profiles.first(where: { $0.id == activeConnectionProfileID })?.id
                if let selected = profiles.first(where: { $0.id == selectedConnectionProfileID }) {
                    serverName = selected.name
                }
            } else if let active = savedProfile, let identity {
                // One-time migration: keep the current connection and its original
                // Keychain slot intact; give its saved editor copy a separate ID.
                let id = UUID()
                let profile = NavidromeConnectionProfile(id: id, name: active.name,
                    homeURL: homeBaseURL, remoteURL: remoteBaseURL, username: active.username)
                if let password = try credentialStore.password(for: active.id) {
                    try credentialStore.save(password: password, for: id)
                }
                defaults.set(try JSONEncoder().encode([profile]), forKey: profilesStorageKey)
                connectionProfiles = [profile]
                selectedConnectionProfileID = id
                activeConnectionProfileID = id
                try persist(profile: active, identity: identity, homeBaseURL: homeBaseURL, remoteBaseURL: remoteBaseURL)
            }
        } catch {
            profileStorageIsReadable = false
            errorMessage = "Saved connection profiles could not be read. Your active connection has been preserved."
        }
    }

    var isConfigured: Bool {
        savedProfile != nil && identity != nil
    }

    @discardableResult
    func beginVerification() -> Task<Void, Never>? {
        guard pendingVerificationTask == nil, !isConnecting else { return nil }
        let task = Task { await verifyAndSave() }
        pendingVerificationTask = task
        return task
    }

    func cancelPendingVerification() {
        guard pendingVerificationID != nil || pendingVerificationTask != nil else { return }
        pendingVerificationID = nil
        pendingVerificationTask?.cancel()
        pendingVerificationTask = nil
        isConnecting = false
        connectionStatus = nil
        errorMessage = nil
    }

    func verifyAndSave() async {
        guard !isConnecting, !Task.isCancelled else { return }

        let verificationID = UUID()
        pendingVerificationID = verificationID
        isConnecting = true
        connectionStatus = nil
        errorMessage = nil
        defer {
            if pendingVerificationID == verificationID {
                pendingVerificationID = nil
                pendingVerificationTask = nil
                isConnecting = false
            }
        }

        do {
            let trimmedUsername = username.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
            guard !trimmedUsername.isEmpty else {
                throw NavidromeProfileValidationError.usernameRequired
            }

            let selectedProfileID = selectedConnectionProfileID
            let name = serverName.trimmingCharacters(in: .whitespacesAndNewlines)
            let verifiedHomeURL = try validatedHomeAddress(homeServerURL)
            let verifiedRemoteURL = try validatedRemoteAddress(remoteServerURL)
            guard verifiedHomeURL != nil || verifiedRemoteURL != nil else {
                throw NavidromeConnectionStoreError.addressRequired
            }

            // Saved profile credentials and active playback credentials never
            // share a Keychain slot. Save can therefore remain an offline edit.
            let previousProfileID = savedProfile?.id
            let profileID = savedProfile?.username == trimmedUsername
                && homeBaseURL == verifiedHomeURL && remoteBaseURL == verifiedRemoteURL
                ? (previousProfileID ?? UUID()) : UUID()
            let enteredPassword = password
            let connectionPassword: String
            if !enteredPassword.isEmpty {
                connectionPassword = enteredPassword
            } else if let reference = draftCredentialReference,
                      let storedPassword = try credentialStore.password(for: reference) {
                connectionPassword = storedPassword
            } else {
                throw NavidromeConnectionStoreError.passwordRequired
            }

            let candidates = [verifiedHomeURL, verifiedRemoteURL].compactMap { $0 }.map { address in
                makeProfile(id: profileID, name: name, baseURL: address, username: trimmedUsername)
            }
            let results = await Self.probeInParallel(candidates, password: connectionPassword, client: verificationClient)

            try Task.checkCancellation()
            guard pendingVerificationID == verificationID else { return }
            let verifiedEndpoints = zip(candidates, results).compactMap { profile, result in
                (try? result.get()).map { (profile, $0) }
            }
            guard let (profile, verifiedIdentity) = verifiedEndpoints.first else {
                if case .failure(let error)? = results.first { throw error }
                throw NavidromeConnectionStoreError.addressRequired
            }
            guard verifiedEndpoints.dropFirst().allSatisfy({ $0.1 == verifiedIdentity }) else {
                throw NavidromeConnectionStoreError.addressesDoNotMatch
            }

            let connection = PersistedConnection(
                profile: profile,
                identity: verifiedIdentity,
                homeBaseURL: verifiedHomeURL,
                remoteBaseURL: verifiedRemoteURL,
                connectionProfileID: selectedProfileID
            )

            try activateVerifiedConnection(
                connection,
                password: connectionPassword,
                allAddressesVerified: verifiedEndpoints.count == candidates.count
            )
        } catch {
            guard pendingVerificationID == verificationID,
                  !Task.isCancelled else { return }
            Self.logger.error("Navidrome connection could not be verified and saved")
            errorMessage = error.localizedDescription
        }
    }

    private nonisolated static func probe(
        _ profile: NavidromeServerProfile, password: String, client: any NavidromeIdentifying
    ) async -> Result<NavidromeServerIdentity, Error> {
        do {
            try Task.checkCancellation()
            return .success(try await client.identifyNavidrome(profile: profile, password: password))
        } catch {
            return .failure(error)
        }
    }

    private nonisolated static func probeInParallel(
        _ profiles: [NavidromeServerProfile], password: String, client: any NavidromeIdentifying
    ) async -> [Result<NavidromeServerIdentity, Error>] {
        await withTaskGroup(of: (Int, Result<NavidromeServerIdentity, Error>).self) { group in
            for (index, profile) in profiles.enumerated() {
                group.addTask { (index, await probe(profile, password: password, client: client)) }
            }
            // Return local then remote regardless of which request finishes first.
            var results: [(Int, Result<NavidromeServerIdentity, Error>)] = []
            for await result in group { results.append(result) }
            return results.sorted { $0.0 < $1.0 }.map { $0.1 }
        }
    }

    private func activateVerifiedConnection(
        _ connection: PersistedConnection,
        password connectionPassword: String,
        allAddressesVerified: Bool
    ) throws {
        let previousProfileID = savedProfile?.id
        let profile = connection.profile
        let activeURL = profile.baseURL
        let verifiedHomeURL = connection.homeBaseURL
        let verifiedRemoteURL = connection.remoteBaseURL
        try credentialStore.save(password: connectionPassword, for: profile.id)
        defaults.set(
            try JSONEncoder().encode(connection),
            forKey: storageKey
        )
        defaults.removeObject(forKey: rendererStorageKey)

        invalidateReachability()
        savedProfile = profile
        activeConnectionProfileID = connection.connectionProfileID
        draftCredentialReference = profile.id
        identity = connection.identity
        homeBaseURL = verifiedHomeURL
        remoteBaseURL = verifiedRemoteURL
        serverName = profile.name
        homeServerURL = verifiedHomeURL?.absoluteString ?? ""
        remoteServerURL = verifiedRemoteURL?.absoluteString ?? ""
        username = profile.username
        password = ""
        hasStoredPassword = true
        refreshEditorCredentialComparison()
        endpointState = activeURL == verifiedHomeURL ? .local : .remote
        lastReachabilityCheck = Date()
        connectionStatus = allAddressesVerified ? .verified : .partiallyVerified
        connectionActivationRevision &+= 1
        catalogConnectionRevision += 1
        if let previousProfileID, previousProfileID != profile.id {
            try? credentialStore.deletePassword(for: previousProfileID)
        }
    }

    func removeServer() {
        cancelPendingVerification()
        invalidateReachability()
        do {
            if let profileID = savedProfile?.id {
                try credentialStore.deletePassword(for: profileID)
            }
            defaults.removeObject(forKey: storageKey)
            defaults.removeObject(forKey: rendererStorageKey)
            resetFields()
            connectionStatus = .removed
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func catalogCredentials() throws -> NavidromeCatalogCredentials {
        guard let profile = savedProfile else {
            throw NavidromeConnectionStoreError.serverNotConfigured
        }
        if let failure = endpointState.failure { throw failure }
        guard let password = try credentialStore.password(for: profile.id) else {
            throw NavidromeConnectionStoreError.passwordRequired
        }
        return NavidromeCatalogCredentials(profile: profile, password: password)
    }

    /// Never substitute the app's remote/VPN address for a local renderer URL.
    func rendererCredentials() throws -> NavidromeCatalogCredentials {
        let credentials = try catalogCredentials()
        guard canUseRenderer, let homeBaseURL else {
            throw NavidromeConnectionStoreError.localConnectionRequired
        }
        return NavidromeCatalogCredentials(
            profile: makeProfile(
                id: credentials.profile.id,
                name: credentials.profile.name,
                baseURL: homeBaseURL,
                username: credentials.profile.username
            ),
            password: credentials.password
        )
    }

    /// Prefer HOME while it is reachable, otherwise use REMOTE. This is called
    /// when the app becomes active, so moving between home Wi-Fi and the road
    /// does not require changing the saved source.
    func refreshReachableEndpoint(force: Bool = true, inParallel: Bool = false) async {
        if let reachabilityTask {
            await reachabilityTask.value
            return
        }
        // Playback reuses the verified route until a network change or a
        // foreground/SOURCE refresh invalidates it. Probing a failed home
        // address before every remote track would introduce audible gaps.
        if !force, endpointState == .local || endpointState == .remote { return }
        if !force, let lastReachabilityCheck {
            let age = Date().timeIntervalSince(lastReachabilityCheck)
            if age >= 0 && age < 5 { return }
        }
        let generation = reachabilityGeneration
        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.checkReachableEndpoint(generation: generation, inParallel: inParallel)
        }
        reachabilityTask = task
        await task.value
        if generation == reachabilityGeneration { reachabilityTask = nil }
    }

    func networkDidChange() async {
        invalidateReachability()
        await refreshReachableEndpoint()
    }

    func requirePlaybackConnection() async throws {
        repeat {
            await refreshReachableEndpoint(force: false)
            try Task.checkCancellation()
        } while endpointState == .checking && reachabilityTask != nil
        guard endpointState == .local || endpointState == .remote else {
            throw endpointState.failure ?? NavidromeConnectionStoreError.serverUnavailable
        }
    }

    private func invalidateReachability() {
        reachabilityGeneration &+= 1
        reachabilityTask?.cancel()
        reachabilityTask = nil
        lastReachabilityCheck = nil
        endpointState = savedProfile == nil ? .notConfigured : .checking
    }

    private func checkReachableEndpoint(generation: UInt64, inParallel: Bool) async {
        guard !Task.isCancelled, generation == reachabilityGeneration else { return }
        guard let currentProfile = savedProfile, let identity else {
            endpointState = .notConfigured
            return
        }
        guard let connectionPassword = try? credentialStore.password(for: currentProfile.id) else {
            endpointState = .unavailable(.passwordRequired)
            lastReachabilityCheck = Date()
            return
        }

        // A routine recheck does not temporarily revoke a working renderer
        // session. Network changes explicitly invalidate the previous result.
        if endpointState != .local && endpointState != .remote {
            endpointState = .checking
        }

        let candidates = [homeBaseURL, remoteBaseURL].compactMap { $0 }.map { address in
            makeProfile(
                id: currentProfile.id,
                name: currentProfile.name,
                baseURL: address,
                username: currentProfile.username
            )
        }
        let results = inParallel
            ? await Self.probeInParallel(candidates, password: connectionPassword, client: reachabilityClient)
            : nil
        var failures: [NavidromeConnectionStoreError] = []
        for (index, candidate) in candidates.enumerated() {
            guard !Task.isCancelled, generation == reachabilityGeneration else { return }
            do {
                let result = if let results { results[index] } else {
                    await Self.probe(candidate, password: connectionPassword, client: reachabilityClient)
                }
                _ = try result.get()
                guard !Task.isCancelled, generation == reachabilityGeneration,
                      savedProfile?.id == currentProfile.id else { return }
                if candidate.baseURL != currentProfile.baseURL {
                    try persist(
                        profile: candidate,
                        identity: identity,
                        homeBaseURL: homeBaseURL,
                        remoteBaseURL: remoteBaseURL
                    )
                    savedProfile = candidate
                }
                endpointState = candidate.baseURL == homeBaseURL ? .local : .remote
                lastReachabilityCheck = Date()
                if candidate.baseURL != currentProfile.baseURL {
                    catalogConnectionRevision += 1
                }
                Self.logger.info("Selected reachable Navidrome endpoint")
                return
            } catch {
                guard !Task.isCancelled, generation == reachabilityGeneration,
                      savedProfile?.id == currentProfile.id else { return }
                let failure = Self.reachabilityFailure(for: error)
                failures.append(failure)
                Self.logger.debug(
                    "Navidrome reachability check failed: \(failure.localizedDescription, privacy: .public)"
                )
            }
        }
        guard !Task.isCancelled, generation == reachabilityGeneration else { return }
        // A responding endpoint gives a more useful diagnosis than an offline one.
        let failure = [NavidromeConnectionStoreError.invalidCredentials, .unsupportedServer, .verificationFailed]
            .first(where: failures.contains) ?? .serverUnavailable
        endpointState = .unavailable(failure)
        lastReachabilityCheck = Date()
    }

    private static func reachabilityFailure(for error: Error) -> NavidromeConnectionStoreError {
        if error is URLError { return .serverUnavailable }
        switch error as? NavidromeConnectionError {
        case .serverRejected(code: 40, message: _), .httpStatus(401):
            return .invalidCredentials
        case .notNavidrome, .openSubsonicRequired, .invalidResponse, .httpStatus(404),
             .serverRejected(code: 20, message: _), .serverRejected(code: 30, message: _):
            return .unsupportedServer
        default:
            return .verificationFailed
        }
    }

    private func validatedHomeAddress(_ value: String) throws -> URL? {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return try NavidromeRendererServerURL.validated(value)
    }

    private func validatedRemoteAddress(_ value: String) throws -> URL? {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return try NavidromeServerProfile.validated(
            id: savedProfile?.id ?? UUID(),
            name: serverName,
            serverURL: value,
            username: username.isEmpty ? "placeholder" : username
        ).baseURL
    }

    private func makeProfile(
        id: UUID,
        name: String,
        baseURL: URL,
        username: String
    ) -> NavidromeServerProfile {
        NavidromeServerProfile(
            id: id,
            name: name.isEmpty ? (baseURL.host ?? "Navidrome") : name,
            baseURL: baseURL,
            username: username
        )
    }

    private func persist(
        profile: NavidromeServerProfile,
        identity: NavidromeServerIdentity,
        homeBaseURL: URL?,
        remoteBaseURL: URL?
    ) throws {
        defaults.set(
            try JSONEncoder().encode(
                PersistedConnection(
                    profile: profile,
                    identity: identity,
                    homeBaseURL: homeBaseURL,
                    remoteBaseURL: remoteBaseURL,
                    connectionProfileID: activeConnectionProfileID
                )
            ),
            forKey: storageKey
        )
    }

    private func loadSavedConnection() {
        guard let data = defaults.data(forKey: storageKey) else { return }

        do {
            let connection = try JSONDecoder().decode(PersistedConnection.self, from: data)
            let legacyRendererURL = loadLegacyRendererConnection(
                for: connection.profile.id
            )
            let hasLegacySingleAddress = connection.homeBaseURL == nil
                && connection.remoteBaseURL == nil
            let migratedHomeURL = connection.homeBaseURL
                ?? legacyRendererURL
                ?? (hasLegacySingleAddress && connection.profile.baseURL.scheme?.lowercased() == "http"
                    ? connection.profile.baseURL : nil)
            let migratedRemoteURL = connection.remoteBaseURL
                ?? (hasLegacySingleAddress && connection.profile.baseURL.scheme?.lowercased() == "https"
                    ? connection.profile.baseURL : nil)

            let activeURL = migratedHomeURL
                ?? migratedRemoteURL
                ?? connection.profile.baseURL
            let activeProfile = makeProfile(
                id: connection.profile.id,
                name: connection.profile.name,
                baseURL: activeURL,
                username: connection.profile.username
            )

            savedProfile = activeProfile
            activeConnectionProfileID = connection.connectionProfileID
            draftCredentialReference = activeProfile.id
            identity = connection.identity
            homeBaseURL = migratedHomeURL
            remoteBaseURL = migratedRemoteURL
            serverName = activeProfile.name
            homeServerURL = migratedHomeURL?.absoluteString ?? ""
            remoteServerURL = migratedRemoteURL?.absoluteString ?? ""
            username = activeProfile.username
            hasStoredPassword = try credentialStore.password(
                for: activeProfile.id
            ) != nil
            endpointState = .checking

            if connection.homeBaseURL == nil
                || connection.remoteBaseURL == nil
                || legacyRendererURL != nil {
                try persist(
                    profile: activeProfile,
                    identity: connection.identity,
                    homeBaseURL: migratedHomeURL,
                    remoteBaseURL: migratedRemoteURL
                )
                defaults.removeObject(forKey: rendererStorageKey)
            }
        } catch {
            errorMessage = "The saved Navidrome connection could not be read."
        }
    }

    private func loadLegacyRendererConnection(for profileID: UUID) -> URL? {
        guard let data = defaults.data(forKey: rendererStorageKey),
              let connection = try? JSONDecoder().decode(
                  PersistedRendererConnection.self,
                  from: data
              ),
              connection.profileID == profileID else {
            return nil
        }
        return connection.baseURL
    }

    private func resetFields() {
        selectedConnectionProfileID = nil
        activeConnectionProfileID = nil
        draftCredentialReference = nil
        serverName = ""
        homeServerURL = ""
        remoteServerURL = ""
        username = ""
        password = ""
        savedProfile = nil
        identity = nil
        homeBaseURL = nil
        remoteBaseURL = nil
        isConnecting = false
        hasStoredPassword = false
        refreshEditorCredentialComparison()
        endpointState = .notConfigured
        errorMessage = nil
        connectionActivationRevision &+= 1
        catalogConnectionRevision += 1
    }
}

extension NavidromeConnectionStore: NavidromeCatalogConnectionProviding {}

nonisolated enum NavidromeConnectionStoreError: LocalizedError, Equatable, Sendable {
    case passwordRequired
    case serverNotConfigured
    case addressRequired
    case addressesDoNotMatch
    case localConnectionRequired
    case serverUnavailable
    case invalidCredentials
    case unsupportedServer
    case verificationFailed
    case invalidSavedProfiles

    var errorDescription: String? {
        switch self {
        case .invalidSavedProfiles:
            "The saved connection profiles could not be read."
        case .passwordRequired:
            "Enter your Navidrome password."
        case .serverNotConfigured:
            "Connect a Navidrome server before loading its library."
        case .addressRequired:
            "Enter at least one Navidrome address."
        case .addressesDoNotMatch:
            "The Home and Remote addresses do not identify the same Navidrome server."
        case .localConnectionRequired:
            "UPnP playback requires an active local Navidrome connection. Choose System audio for remote playback."
        case .serverUnavailable:
            "Could not reach Navidrome. Check your network or VPN connection and try again."
        case .invalidCredentials:
            "The saved Navidrome username or password was rejected. Update it in Source and reconnect."
        case .unsupportedServer:
            "This address did not identify a supported Navidrome server. Check the address and Navidrome version."
        case .verificationFailed:
            "Could not verify the Navidrome connection. Check the server address and your account’s access."
        }
    }
}
