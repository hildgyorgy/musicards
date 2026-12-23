import Combine
import Foundation
import Network
import os
import XCTest
@testable import MusiCards

final class NavidromeConnectionTests: XCTestCase {
    private let endpointIdentity = NavidromeServerIdentity(
        serverVersion: "0.58.0", protocolVersion: "1.16.1"
    )

    @MainActor
    func testVerifiedConnectionLoadsCatalogWithoutRestartAndReverificationReloadsIt() async throws {
        let suite = "NavidromeCatalogConnectionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let identifier = NavidromeIdentifierStub(resultsByHost: [
            "music.example.com": .success(endpointIdentity)
        ])
        let store = NavidromeConnectionStore(
            defaults: defaults, credentialStore: NavidromeCredentialStoreStub(),
            client: identifier, reachabilityClient: identifier
        )
        let client = ConnectionCatalogClientStub()
        let provider = NavidromeLibraryProvider(connectionStore: store, client: client)
        let manager = LibraryManager(provider: provider)

        // Selecting Navidrome before credentials exist used to leave this failed
        // snapshot in place until the app's next launch/foreground refresh.
        await provider.refreshCatalog()
        guard case .failed = provider.catalogState else {
            return XCTFail("Expected initial unconfigured catalog failure")
        }
        store.remoteServerURL = "https://music.example.com"
        store.username = "listener"
        store.password = "first-password"

        let firstLoad = expectation(description: "catalog loaded immediately after connect")
        var observation = provider.$catalogState.dropFirst().sink { state in
            if state == .ready { firstLoad.fulfill() }
        }
        await store.verifyAndSave()
        await fulfillment(of: [firstLoad], timeout: 2)
        observation.cancel()
        let firstProfile = store.savedProfile
        XCTAssertEqual(manager.catalogSummary.identifiedAlbumCount, 1)
        XCTAssertEqual(manager.catalogSummary.totalAlbumCount, 2)
        XCTAssertTrue(manager.containsRelease(ConnectionCatalogClientStub.releaseID))

        // A password-only verification keeps the same profile; a profile-only
        // observation cannot detect this successful connection update.
        let secondLoad = expectation(description: "catalog reloaded with updated credentials")
        observation = provider.$catalogState.dropFirst().sink { state in
            if state == .ready { secondLoad.fulfill() }
        }
        store.password = "second-password"
        await store.verifyAndSave()
        await fulfillment(of: [secondLoad], timeout: 2)
        observation.cancel()
        XCTAssertEqual(store.savedProfile, firstProfile)
        let passwords = await client.passwords
        XCTAssertEqual(passwords, ["first-password", "second-password"])

        store.removeServer()
        XCTAssertEqual(provider.catalogState, .unknown)
        XCTAssertNil(manager.catalogSummary.totalAlbumCount)
        XCTAssertFalse(manager.containsRelease(ConnectionCatalogClientStub.releaseID))
    }

    @MainActor
    func testProfilesSaveRenameAndSelectOfflineWithoutChangingActiveConnection() async throws {
        let suite = "NavidromeProfiles.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let credentials = NavidromeCredentialStoreStub()
        let identifier = NavidromeIdentifierStub(resultsByHost: ["office.example.com": .success(endpointIdentity)])
        let store = NavidromeConnectionStore(defaults: defaults, credentialStore: credentials, client: identifier)
        store.serverName = "Office"
        store.remoteServerURL = "https://office.example.com"
        store.username = "listener"
        store.password = "office-secret"
        store.saveConnectionProfile()
        let officeID = try XCTUnwrap(store.selectedConnectionProfileID)
        XCTAssertNil(store.savedProfile)
        let offlineCalls = await identifier.requestedHosts
        XCTAssertTrue(offlineCalls.isEmpty)
        XCTAssertFalse(store.canSaveConnectionProfile)
        await store.verifyAndSave()
        let active = try XCTUnwrap(store.savedProfile)
        let revision = store.catalogConnectionRevision
        XCTAssertNotEqual(active.id, officeID)
        XCTAssertTrue(store.isDraftConnectionCurrent)

        store.serverName = "Work"
        store.saveConnectionProfile()
        XCTAssertEqual(store.connectionProfiles.count, 1)
        XCTAssertEqual(store.connectionProfiles.first?.id, officeID)
        XCTAssertEqual(store.connectionProfiles.first?.name, "Work")
        XCTAssertEqual(store.catalogConnectionRevision, revision)

        store.newConnectionProfile()
        XCTAssertTrue(store.homeServerURL.isEmpty)
        XCTAssertTrue(store.remoteServerURL.isEmpty)
        XCTAssertTrue(store.username.isEmpty)
        XCTAssertTrue(store.password.isEmpty)
        XCTAssertFalse(store.hasStoredPassword)
        XCTAssertNil(store.selectedConnectionProfileID)
        XCTAssertEqual(store.savedProfile, active)
        store.serverName = "Home"
        store.remoteServerURL = "https://home.example.com"
        store.username = "home-user"
        store.password = "home-secret"
        store.saveConnectionProfile()
        let homeID = try XCTUnwrap(store.selectedConnectionProfileID)
        XCTAssertNotEqual(homeID, officeID)
        XCTAssertEqual(try store.catalogCredentials().password, "office-secret")
        XCTAssertEqual(store.catalogConnectionRevision, revision)

        store.selectConnectionProfile(officeID)
        XCTAssertEqual(store.serverName, "Work")
        XCTAssertTrue(store.hasStoredPassword)
        XCTAssertTrue(store.isDraftConnectionCurrent)
        store.password = "updated-secret"
        store.saveConnectionProfile()
        XCTAssertEqual(try credentials.password(for: officeID), "updated-secret")
        XCTAssertEqual(try store.catalogCredentials().password, "office-secret")
        XCTAssertFalse(store.isDraftConnectionCurrent)
        await store.verifyAndSave()
        XCTAssertEqual(try store.catalogCredentials().password, "updated-secret")
        XCTAssertTrue(store.isDraftConnectionCurrent)

        // Connecting before Save must still allow a password-only profile update.
        store.password = "third-secret"
        await store.verifyAndSave()
        XCTAssertTrue(store.canSaveConnectionProfile)
        store.saveConnectionProfile()
        XCTAssertFalse(store.canSaveConnectionProfile)
        XCTAssertEqual(try credentials.password(for: officeID), "third-secret")
        let reloaded = NavidromeConnectionStore(defaults: defaults, credentialStore: credentials, client: identifier)
        XCTAssertEqual(reloaded.connectionProfiles.count, 2)
        XCTAssertEqual(reloaded.selectedConnectionProfileID, officeID)
        XCTAssertEqual(try reloaded.catalogCredentials().password, "third-secret")
        let json = String(decoding: try XCTUnwrap(defaults.data(forKey: "NavidromeConnectionProfiles.v1")), as: UTF8.self)
        XCTAssertFalse(json.contains("secret"))
        XCTAssertFalse(json.contains("password"))

        // Deleting an active saved profile keeps the verified connection alive.
        store.deleteConnectionProfile(officeID)
        XCTAssertNil(try credentials.password(for: officeID))
        XCTAssertTrue(store.isConfigured)
        XCTAssertEqual(try store.catalogCredentials().password, "third-secret")
        store.removeServer()
        XCTAssertFalse(store.isConfigured)
        XCTAssertEqual(store.connectionProfiles.map(\.id), [homeID])
        store.selectConnectionProfile(homeID)
        XCTAssertTrue(store.hasStoredPassword)
        XCTAssertEqual(store.username, "home-user")
        XCTAssertEqual(try credentials.password(for: homeID), "home-secret")
    }

    @MainActor
    func testProfileEditorRepeatedReadsDoNotAccessCredentialStore() async throws {
        let suite = "NavidromeEditorReads.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let credentials = NavidromeCredentialStoreStub()
        let identifier = NavidromeIdentifierStub(resultsByHost: ["music.example.com": .success(endpointIdentity)])
        let store = NavidromeConnectionStore(defaults: defaults, credentialStore: credentials, client: identifier)
        store.serverName = "My music"
        store.remoteServerURL = "https://music.example.com"
        store.username = "listener"
        store.password = "fixture"
        store.saveConnectionProfile()
        let selected = try XCTUnwrap(store.selectedConnectionProfileID)
        await store.verifyAndSave()
        XCTAssertTrue(store.isConfigured)

        let before = credentials.readCount
        for _ in 0..<100 {
            XCTAssertTrue(store.isDraftConnectionCurrent)
            XCTAssertFalse(store.canSaveConnectionProfile)
        }
        let afterConnect = credentials.readCount - before
        store.selectConnectionProfile(selected)
        let beforeSelected = credentials.readCount
        for _ in 0..<100 {
            XCTAssertTrue(store.isDraftConnectionCurrent)
            XCTAssertFalse(store.canSaveConnectionProfile)
        }
        let afterSelect = credentials.readCount - beforeSelected
        XCTAssertEqual(afterConnect, 0)
        XCTAssertEqual(afterSelect, 0)

        try credentials.save(password: "updated-fixture", for: selected)
        store.selectConnectionProfile(selected)
        XCTAssertFalse(store.isDraftConnectionCurrent)
        XCTAssertFalse(store.canSaveConnectionProfile)
    }

    @MainActor
    func testConnectThenNameAndSaveNewProfile() async throws {
        let suite = "NavidromeConnectThenSave.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let credentials = NavidromeCredentialStoreStub()
        let identifier = NavidromeIdentifierStub(resultsByHost: [
            "music.example.com": .success(endpointIdentity)
        ])
        let store = NavidromeConnectionStore(
            defaults: defaults, credentialStore: credentials, client: identifier
        )
        store.remoteServerURL = "https://music.example.com"
        store.username = "listener"
        store.password = "secret"

        await store.verifyAndSave()
        XCTAssertTrue(store.isConfigured)
        let activeID = store.savedProfile?.id
        let activationRevision = store.connectionActivationRevision
        XCTAssertTrue(store.connectionProfiles.isEmpty)
        XCTAssertNil(store.selectedConnectionProfileID)

        store.serverName = "My music"
        XCTAssertTrue(store.canSaveConnectionProfile)
        store.saveConnectionProfile()
        let saved = try XCTUnwrap(store.connectionProfiles.first)
        XCTAssertEqual(saved.name, "My music")
        XCTAssertEqual(saved.remoteURL?.absoluteString, "https://music.example.com")
        XCTAssertEqual(saved.username, "listener")
        XCTAssertEqual(try credentials.password(for: saved.id), "secret")
        XCTAssertTrue(store.isConfigured)
        XCTAssertEqual(store.savedProfile?.id, activeID)
        XCTAssertEqual(store.connectionActivationRevision, activationRevision)
    }

    @MainActor
    func testSelectingSavedServerUsesItsOwnPasswordAndSwitchesOnlyOnConnect() async throws {
        let suite = "NavidromeProfileSwitch.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let identifier = NavidromeIdentifierStub(resultsByHost: [
            "office.example.com": .success(endpointIdentity), "home.example.com": .success(endpointIdentity)
        ])
        let credentials = NavidromeCredentialStoreStub()
        let store = NavidromeConnectionStore(defaults: defaults, credentialStore: credentials, client: identifier)
        store.serverName = "Office"
        store.remoteServerURL = "https://office.example.com"
        store.username = "office"
        store.password = "office-secret"
        store.saveConnectionProfile()
        let officeID = try XCTUnwrap(store.selectedConnectionProfileID)
        await store.verifyAndSave()
        let firstActiveID = store.savedProfile?.id
        let revision = store.catalogConnectionRevision
        store.newConnectionProfile()
        store.serverName = "Home"
        store.remoteServerURL = "https://home.example.com"
        store.username = "home"
        store.password = "home-secret"
        store.saveConnectionProfile()
        let homeID = try XCTUnwrap(store.selectedConnectionProfileID)
        store.selectConnectionProfile(officeID)
        store.selectConnectionProfile(homeID)
        XCTAssertEqual(store.savedProfile?.baseURL.host, "office.example.com")
        XCTAssertEqual(store.catalogConnectionRevision, revision)
        XCTAssertFalse(store.isDraftConnectionCurrent)
        await store.verifyAndSave()
        XCTAssertNil(store.errorMessage)
        XCTAssertEqual(store.savedProfile?.baseURL.host, "home.example.com")
        XCTAssertNotEqual(store.savedProfile?.id, firstActiveID)
        XCTAssertEqual(try store.catalogCredentials().password, "home-secret")
        XCTAssertEqual(store.catalogConnectionRevision, revision + 1)
        XCTAssertEqual(try credentials.password(for: officeID), "office-secret")
        XCTAssertTrue(store.isDraftConnectionCurrent)
        let restored = NavidromeConnectionStore(defaults: defaults, credentialStore: credentials, client: identifier)
        XCTAssertEqual(restored.selectedConnectionProfileID, homeID)
        XCTAssertEqual(restored.username, "home")
        XCTAssertEqual(try restored.catalogCredentials().password, "home-secret")
    }

    @MainActor
    func testLegacyConnectionMigratesOnceWithoutChangingPlaybackCredentials() async throws {
        let suite = "NavidromeProfileMigration.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let credentials = NavidromeCredentialStoreStub()
        let identifier = NavidromeIdentifierStub(resultsByHost: ["music.example.com": .success(endpointIdentity)])
        let original = NavidromeConnectionStore(defaults: defaults, credentialStore: credentials, client: identifier)
        original.serverName = "Existing server"
        original.remoteServerURL = "https://music.example.com"
        original.username = "listener"
        original.password = "legacy-secret"
        await original.verifyAndSave()
        let activeID = try XCTUnwrap(original.savedProfile?.id)
        // Recreate the pre-profiles persisted format (no association key).
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(defaults.data(forKey: "NavidromeServerConnection.v1"))) as? [String: Any])
        legacy.removeValue(forKey: "connectionProfileID")
        defaults.set(try JSONSerialization.data(withJSONObject: legacy), forKey: "NavidromeServerConnection.v1")
        let migrated = NavidromeConnectionStore(defaults: defaults, credentialStore: credentials, client: identifier)
        let profileID = try XCTUnwrap(migrated.connectionProfiles.first?.id)
        XCTAssertNotEqual(profileID, activeID)
        XCTAssertEqual(migrated.selectedConnectionProfileID, profileID)
        XCTAssertEqual(migrated.savedProfile?.id, activeID)
        XCTAssertEqual(try credentials.password(for: profileID), "legacy-secret")
        XCTAssertEqual(try migrated.catalogCredentials().password, "legacy-secret")
        let again = NavidromeConnectionStore(defaults: defaults, credentialStore: credentials, client: identifier)
        XCTAssertEqual(again.connectionProfiles.map(\.id), [profileID])
        migrated.deleteConnectionProfile(profileID)
        let deleted = NavidromeConnectionStore(defaults: defaults, credentialStore: credentials, client: identifier)
        XCTAssertTrue(deleted.connectionProfiles.isEmpty)
        XCTAssertTrue(deleted.isConfigured)
        XCTAssertEqual(try deleted.catalogCredentials().password, "legacy-secret")
    }

    @MainActor
    func testFailedProfileConnectionAndCorruptProfileListPreserveActiveConnection() async throws {
        let suite = "NavidromeProfileFailure.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let credentials = NavidromeCredentialStoreStub()
        let identifier = NavidromeIdentifierStub(resultsByHost: ["music.example.com": .success(endpointIdentity)])
        let store = NavidromeConnectionStore(defaults: defaults, credentialStore: credentials, client: identifier)
        store.remoteServerURL = "https://music.example.com"
        store.username = "listener"
        store.password = "active-secret"
        await store.verifyAndSave()
        let active = store.savedProfile
        let revision = store.catalogConnectionRevision
        store.newConnectionProfile()
        store.remoteServerURL = "https://unreachable.example.com"
        store.username = "other"
        store.password = "bad-secret"
        await store.verifyAndSave()
        XCTAssertNotNil(store.errorMessage)
        XCTAssertEqual(store.savedProfile, active)
        XCTAssertTrue(store.isConfigured)
        XCTAssertEqual(store.catalogConnectionRevision, revision)
        XCTAssertEqual(try store.catalogCredentials().password, "active-secret")
        let corrupt = Data("not JSON".utf8)
        defaults.set(corrupt, forKey: "NavidromeConnectionProfiles.v1")
        let restored = NavidromeConnectionStore(defaults: defaults, credentialStore: credentials, client: identifier)
        XCTAssertTrue(restored.isConfigured)
        XCTAssertEqual(try restored.catalogCredentials().password, "active-secret")
        restored.serverName = "Do not overwrite"
        restored.saveConnectionProfile()
        XCTAssertEqual(defaults.data(forKey: "NavidromeConnectionProfiles.v1"), corrupt)
    }

    @MainActor
    func testNewProfileCancelsPendingVerificationWithoutRestoringItsDraft() async throws {
        let suite = "NavidromeProfileCancellation.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let identifier = PausedNavidromeIdentifier()
        let store = NavidromeConnectionStore(defaults: defaults, credentialStore: NavidromeCredentialStoreStub(), client: identifier)
        store.remoteServerURL = "https://music.example.com"
        store.username = "listener"
        store.password = "secret"
        let task = try XCTUnwrap(store.beginVerification())
        await identifier.waitForRequest()
        store.newConnectionProfile()
        await identifier.complete(with: endpointIdentity)
        await task.value
        XCTAssertNil(store.savedProfile)
        XCTAssertTrue(store.remoteServerURL.isEmpty)
        XCTAssertTrue(store.username.isEmpty)
        XCTAssertFalse(store.isConnecting)
    }

    @MainActor
    private func savedStore(
        home: String = "", remote: String = "",
        identifier: NavidromeIdentifierStub,
        reachability: (any NavidromeIdentifying)? = nil
    ) async throws -> NavidromeConnectionStore {
        let suite = "NavidromeEndpointTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let store = NavidromeConnectionStore(
            defaults: defaults, credentialStore: NavidromeCredentialStoreStub(),
            client: identifier, reachabilityClient: reachability ?? identifier
        )
        store.homeServerURL = home
        store.remoteServerURL = remote
        store.username = "listener"
        store.password = "password"
        await store.verifyAndSave()
        XCTAssertNil(store.errorMessage)
        return store
    }

    @MainActor
    func testOnlyLocalConnectionBecomesUnavailableInsteadOfUsingStaleEndpoint() async throws {
        let identifier = NavidromeIdentifierStub(resultsByHost: ["server.local": .success(endpointIdentity)])
        let store = try await savedStore(home: "http://server.local:4533", identifier: identifier)
        XCTAssertEqual(store.endpointState, .local)
        XCTAssertTrue(store.canUseRenderer)
        XCTAssertEqual(try store.rendererCredentials().profile.baseURL.host, "server.local")

        await identifier.setResult(.failure(URLError(.cannotConnectToHost)), for: "server.local")
        await store.networkDidChange()
        XCTAssertEqual(store.endpointState, .unavailable(.serverUnavailable))
        XCTAssertNil(store.activeEndpointURL)
        XCTAssertFalse(store.canUseRenderer)
        XCTAssertThrowsError(try store.rendererCredentials())
        do {
            try await store.requirePlaybackConnection()
            XCTFail("An unreachable saved address must not authorize playback")
        } catch {
            XCTAssertEqual(error as? NavidromeConnectionStoreError, .serverUnavailable)
        }
    }

    @MainActor
    func testReachabilityDistinguishesLoginRejectionFromUnsupportedServer() async throws {
        let host = "music.example.com"
        let identifier = NavidromeIdentifierStub(resultsByHost: [host: .success(endpointIdentity)])
        let store = try await savedStore(remote: "https://music.example.com", identifier: identifier)
        let failures: [(NavidromeConnectionError, NavidromeConnectionStoreError)] = [
            (.serverRejected(code: 40, message: "private server detail"), .invalidCredentials),
            (.httpStatus(401), .invalidCredentials),
            (.openSubsonicRequired, .unsupportedServer),
            (.notNavidrome(serverType: "another-server"), .unsupportedServer),
            (.invalidResponse, .unsupportedServer),
            (.httpStatus(403), .verificationFailed)
        ]
        for (error, expected) in failures {
            await identifier.setResult(.failure(error), for: host)
            await store.refreshReachableEndpoint()
            XCTAssertEqual(store.endpointState, .unavailable(expected))
            XCTAssertNil(store.activeEndpointURL)
            XCTAssertThrowsError(try store.catalogCredentials()) {
                XCTAssertEqual($0 as? NavidromeConnectionStoreError, expected)
            }
            do {
                try await store.requirePlaybackConnection()
                XCTFail("An unsuccessful check must block playback")
            } catch {
                XCTAssertEqual(error as? NavidromeConnectionStoreError, expected)
            }
        }
        await identifier.setResult(.success(endpointIdentity), for: host)
        await store.refreshReachableEndpoint()
        XCTAssertEqual(store.endpointState, .remote)
        XCTAssertNil(store.endpointState.failure)
        try await store.requirePlaybackConnection()
    }

    @MainActor
    func testReachabilityKeepsLoginDiagnosisWhenAlternateAddressIsOffline() async throws {
        let identifier = NavidromeIdentifierStub(resultsByHost: [
            "server.local": .success(endpointIdentity), "music.example.com": .success(endpointIdentity)
        ])
        let store = try await savedStore(
            home: "http://server.local:4533", remote: "https://music.example.com", identifier: identifier
        )
        await identifier.setResult(.failure(URLError(.timedOut)), for: "server.local")
        await identifier.setResult(
            .failure(NavidromeConnectionError.serverRejected(code: 40, message: nil)), for: "music.example.com"
        )
        await store.networkDidChange()
        XCTAssertEqual(store.endpointState, .unavailable(.invalidCredentials))

        await identifier.setResult(.failure(NavidromeConnectionError.openSubsonicRequired), for: "server.local")
        await identifier.setResult(.success(endpointIdentity), for: "music.example.com")
        await store.refreshReachableEndpoint(inParallel: true)
        XCTAssertEqual(store.endpointState, .remote)
    }

    @MainActor
    func testOnlyRemoteConnectionNeverProvidesRendererCredentials() async throws {
        let identifier = NavidromeIdentifierStub(resultsByHost: ["music.example.com": .success(endpointIdentity)])
        let store = try await savedStore(remote: "https://music.example.com", identifier: identifier)
        XCTAssertEqual(store.endpointState, .remote)
        XCTAssertEqual(store.activeEndpointURL?.host, "music.example.com")
        try await store.requirePlaybackConnection()
        XCTAssertFalse(store.canUseRenderer)
        XCTAssertThrowsError(try store.rendererCredentials()) { error in
            XCTAssertEqual(error as? NavidromeConnectionStoreError, .localConnectionRequired)
        }
    }

    @MainActor
    func testPlaybackReusesVerifiedRouteWithoutProbingBetweenTracks() async throws {
        let identifier = NavidromeIdentifierStub(resultsByHost: ["music.example.com": .success(endpointIdentity)])
        let store = try await savedStore(remote: "https://music.example.com", identifier: identifier)
        let initialCalls = await identifier.requestedHosts.count
        try await store.requirePlaybackConnection()
        try await store.requirePlaybackConnection()
        let playbackCalls = await identifier.requestedHosts.count
        XCTAssertEqual(playbackCalls, initialCalls)
        await store.refreshReachableEndpoint()
        let foregroundCalls = await identifier.requestedHosts.count
        XCTAssertEqual(foregroundCalls, initialCalls + 1)
    }

    @MainActor
    func testRestoredLocalHTTPSAddressStaysLocalAndRequiresFreshVerification() async throws {
        let suite = "NavidromeRestoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let credentials = NavidromeCredentialStoreStub()
        let identifier = NavidromeIdentifierStub(resultsByHost: ["server.local": .success(endpointIdentity)])
        let original = NavidromeConnectionStore(
            defaults: defaults, credentialStore: credentials,
            client: identifier, reachabilityClient: identifier
        )
        original.homeServerURL = "https://server.local:4533"
        original.username = "listener"
        original.password = "password"
        await original.verifyAndSave()

        let restored = NavidromeConnectionStore(
            defaults: defaults, credentialStore: credentials,
            client: identifier, reachabilityClient: identifier
        )
        XCTAssertEqual(restored.homeBaseURL?.absoluteString, "https://server.local:4533")
        XCTAssertNil(restored.remoteBaseURL, "A local HTTPS URL must not become a remote address on restart")
        XCTAssertEqual(restored.endpointState, .checking)
        XCTAssertFalse(restored.canUseRenderer)
        XCTAssertThrowsError(try restored.rendererCredentials())
        await restored.refreshReachableEndpoint()
        XCTAssertEqual(restored.endpointState, .local)
        XCTAssertTrue(restored.canUseRenderer)
    }

    @MainActor
    func testBothAddressesPreferLocalFallBackToRemoteAndReturnToLocal() async throws {
        let identifier = NavidromeIdentifierStub(resultsByHost: [
            "server.local": .success(endpointIdentity), "music.example.com": .success(endpointIdentity)
        ])
        let store = try await savedStore(
            home: "http://server.local:4533", remote: "https://music.example.com", identifier: identifier
        )
        let activation = store.connectionActivationRevision
        XCTAssertEqual(store.endpointState, .local)
        await identifier.setResult(.failure(NavidromeConnectionError.invalidResponse), for: "server.local")
        await store.networkDidChange()
        XCTAssertEqual(store.endpointState, .remote)
        XCTAssertEqual(store.connectionActivationRevision, activation)
        XCTAssertEqual(try store.catalogCredentials().profile.baseURL.host, "music.example.com")
        XCTAssertThrowsError(try store.rendererCredentials())

        await identifier.setResult(.success(endpointIdentity), for: "server.local")
        await store.networkDidChange()
        XCTAssertEqual(store.endpointState, .local)
        XCTAssertEqual(store.connectionActivationRevision, activation)
        XCTAssertEqual(try store.rendererCredentials().profile.baseURL.host, "server.local")
    }

    @MainActor
    func testLateReachabilityResponseCannotRestoreRemovedServer() async throws {
        let identifier = NavidromeIdentifierStub(resultsByHost: ["server.local": .success(endpointIdentity)])
        let paused = PausedNavidromeIdentifier()
        let store = try await savedStore(
            home: "http://server.local:4533", identifier: identifier, reachability: paused
        )
        let task = Task { await store.networkDidChange() }
        await paused.waitForRequest()
        XCTAssertEqual(store.endpointState, .checking)
        store.removeServer()
        await paused.complete(with: endpointIdentity)
        await task.value
        XCTAssertNil(store.savedProfile)
        XCTAssertEqual(store.endpointState, .notConfigured)
        XCTAssertFalse(store.canUseRenderer)
    }

    func testPublicAndMalformedHostsNeverPassLocalHTTPPolicy() throws {
        for host in ["10.0.0.1.example.net", "192.168.1.5.evil.net", "[2001:db8::1]", "192.168.999.1", "2130706433", "0x08080808", "010.0.0.1", "[::ffff:8.8.8.8]"] {
            let url = URL(string: "http://\(host):4533")!
            XCTAssertThrowsError(try NavidromeRendererServerURL.validated(url.absoluteString), host)
            let profile = NavidromeServerProfile(name: "Test", baseURL: url, username: "listener")
            let builder = OpenSubsonicRequestBuilder()
            XCTAssertThrowsError(try builder.rendererStreamURL(profile: profile, password: "test", salt: "abcdef", songID: "1"), host)
            XCTAssertThrowsError(try builder.pingRequest(profile: profile, password: "test", salt: "abcdef"), host)
        }
        for host in ["192.168.1.5", "10.0.0.1", "server.local", "umbrel", "[::1]", "[fd00::1]", "[fe80::1]"] {
            XCTAssertNoThrow(try NavidromeRendererServerURL.validated("http://\(host):4533"), host)
        }
    }
    @MainActor
    func testCancelledVerificationCannotSaveLateResponse() async throws {
        let suiteName = "NavidromeConnectionCancellationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let identifier = PausedNavidromeIdentifier()
        let store = NavidromeConnectionStore(
            defaults: defaults,
            credentialStore: NavidromeCredentialStoreStub(),
            client: identifier,
            reachabilityClient: identifier
        )
        store.remoteServerURL = "https://music.example.com"
        store.username = "listener"
        store.password = "password"

        let task = try XCTUnwrap(store.beginVerification())
        await identifier.waitForRequest()
        XCTAssertTrue(store.isConnecting)

        store.cancelPendingVerification()
        XCTAssertFalse(store.isConnecting)

        await identifier.complete(with: NavidromeServerIdentity(
            serverVersion: "0.58.0",
            protocolVersion: "1.16.1"
        ))
        await task.value

        XCTAssertNil(store.savedProfile)
        XCTAssertNil(store.identity)
        XCTAssertNil(store.errorMessage)
    }

    @MainActor
    func testConnectionCanBeSavedWhenOnlyRemoteAddressIsReachable() async throws {
        let suiteName = "NavidromeConnectionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let identity = NavidromeServerIdentity(
            serverVersion: "0.58.0",
            protocolVersion: "1.16.1"
        )
        let identifier = NavidromeIdentifierStub(
            resultsByHost: [
                "umbrel.local": .failure(NavidromeConnectionError.invalidResponse),
                "music.example.com": .success(identity)
            ]
        )
        let credentials = NavidromeCredentialStoreStub()
        let store = NavidromeConnectionStore(
            defaults: defaults,
            credentialStore: credentials,
            client: identifier,
            reachabilityClient: identifier
        )
        store.homeServerURL = "http://umbrel.local:4533"
        store.remoteServerURL = "https://music.example.com"
        store.username = "listener"
        store.password = "password"

        await store.verifyAndSave()

        XCTAssertNil(store.errorMessage)
        XCTAssertEqual(store.savedProfile?.baseURL.host, "music.example.com")
        XCTAssertEqual(store.homeBaseURL?.host, "umbrel.local")
        XCTAssertEqual(store.remoteBaseURL?.host, "music.example.com")
        XCTAssertEqual(store.identity, identity)
        XCTAssertEqual(store.connectionStatus, .partiallyVerified)
    }

    @MainActor
    func testConnectStartsBothProbesAndPrefersLocalWhenRemoteFinishesFirst() async throws {
        let suite = "NavidromeParallelConnectTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let local = expectation(description: "Local probe started")
        let remote = expectation(description: "Remote probe started")
        let identifier = ParallelNavidromeIdentifier { host in
            if host == "server.local" { local.fulfill() }
            if host == "music.example.com" { remote.fulfill() }
        }
        let store = NavidromeConnectionStore(
            defaults: defaults, credentialStore: NavidromeCredentialStoreStub(), client: identifier
        )
        store.homeServerURL = "http://server.local:4533"
        store.remoteServerURL = "https://music.example.com"
        store.username = "listener"
        store.password = "password"

        let connect = try XCTUnwrap(store.beginVerification())
        await fulfillment(of: [local, remote], timeout: 2)
        await identifier.complete(host: "music.example.com", identity: endpointIdentity)
        XCTAssertNil(store.savedProfile)
        XCTAssertTrue(store.isConnecting)
        await identifier.complete(host: "server.local", identity: endpointIdentity)
        await connect.value

        XCTAssertEqual(store.endpointState, .local)
        XCTAssertTrue(store.canUseRenderer)
        XCTAssertNil(store.errorMessage)
    }

    @MainActor
    func testConnectRejectsDifferentVerifiedServerIdentities() async throws {
        let suite = "NavidromeIdentityTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let identifier = NavidromeIdentifierStub(resultsByHost: [
            "server.local": .success(endpointIdentity),
            "music.example.com": .success(NavidromeServerIdentity(serverVersion: "0.60.0", protocolVersion: "1.16.1"))
        ])
        let store = NavidromeConnectionStore(
            defaults: defaults, credentialStore: NavidromeCredentialStoreStub(), client: identifier
        )
        store.homeServerURL = "http://server.local:4533"
        store.remoteServerURL = "https://music.example.com"
        store.username = "listener"
        store.password = "password"
        await store.verifyAndSave()

        XCTAssertNil(store.savedProfile)
        XCTAssertEqual(store.errorMessage, NavidromeConnectionStoreError.addressesDoNotMatch.errorDescription)
    }

    @MainActor
    func testDefaultConnectTimesOutWhenEndpointStalls() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let ready = expectation(description: "Stalling server ready")
        let request = expectation(description: "Stalling server received a request")
        let connections = OSAllocatedUnfairLock(initialState: [NWConnection]())
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.fulfill() }
        }
        listener.newConnectionHandler = { connection in
            connections.withLock { $0.append(connection) }
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
                if data?.isEmpty == false { request.fulfill() }
                // Leave the connection open without answering.
            }
        }
        listener.start(queue: .global())
        defer {
            listener.cancel()
            connections.withLock { $0.forEach { $0.cancel() } }
        }
        await fulfillment(of: [ready], timeout: 3)
        let port = try XCTUnwrap(listener.port)
        let suite = "NavidromeConnectTimeoutTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = NavidromeConnectionStore(defaults: defaults, credentialStore: NavidromeCredentialStoreStub())
        store.homeServerURL = "http://127.0.0.1:\(port.rawValue)"
        store.username = "listener"
        store.password = "password"

        let finished = expectation(description: "Connect finished within the short timeout")
        let connect = try XCTUnwrap(store.beginVerification())
        defer { store.cancelPendingVerification() }
        let watcher = Task {
            await connect.value
            finished.fulfill()
        }
        defer { watcher.cancel() }
        await fulfillment(of: [request, finished], timeout: 7)
        XCTAssertFalse(store.isConnecting)
        XCTAssertNil(store.savedProfile)
        XCTAssertNotNil(store.errorMessage)
    }

    private func pingRequest(
        baseURL: URL,
        username: String = "listener",
        password: String = "password",
        salt: String = "abcdef"
    ) throws -> URLRequest {
        let profile = NavidromeServerProfile(
            name: "Test Server",
            baseURL: baseURL,
            username: username
        )

        return try OpenSubsonicRequestBuilder().pingRequest(
            profile: profile,
            password: password,
            salt: salt
        )
    }

    private func verify(_ data: Data) throws -> NavidromeServerIdentity {
        let envelope = try JSONDecoder().decode(OpenSubsonicPingEnvelope.self, from: data)
        return try NavidromeServerVerifier.identity(from: envelope.response)
    }

    func testSaltedTokenMatchesKnownVector() throws {
        let token = OpenSubsonicAuthentication.token(
            password: "sesame",
            salt: "c19b2d"
        )

        XCTAssertEqual(token, "26719a1196d2a940705a59634eb18eab")
    }

    func testPingRequestUsesHTTPSPostAndDoesNotExposePassword() throws {
        let request = try pingRequest(
            baseURL: URL(string: "https://music.example.com")!,
            password: "super secret",
            salt: "abcdef"
        )

        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "https://music.example.com/rest/ping")
        XCTAssertNil(request.url?.query)

        let body = try XCTUnwrap(request.httpBody.flatMap { String(data: $0, encoding: .utf8) })
        XCTAssertTrue(body.contains("u=listener"))
        XCTAssertTrue(body.contains("s=abcdef"))
        XCTAssertTrue(body.contains("t="))
        XCTAssertTrue(body.contains("v=1.16.1"))
        XCTAssertTrue(body.contains("c=MusiCards"))
        XCTAssertTrue(body.contains("f=json"))
        XCTAssertFalse(body.contains("super"))
        XCTAssertFalse(body.contains("secret"))
        XCTAssertFalse(body.contains("p="))
    }

    func testPingRequestPreservesServerPathPrefix() throws {
        let request = try pingRequest(
            baseURL: URL(string: "https://music.example.com/navidrome")!
        )

        XCTAssertEqual(request.url?.path, "/navidrome/rest/ping")
    }

    func testPingRequestDoesNotDuplicateRestPath() throws {
        let request = try pingRequest(
            baseURL: URL(string: "https://music.example.com/navidrome/rest/")!
        )

        XCTAssertEqual(request.url?.path, "/navidrome/rest/ping")
    }

    func testValidatedProfileAcceptsHTTPSWithPort() throws {
        let profile = try NavidromeServerProfile.validated(
            name: "Home",
            serverURL: "https://music.example.com:4533",
            username: "listener"
        )

        XCTAssertEqual(profile.baseURL.absoluteString, "https://music.example.com:4533")
    }

    func testValidatedProfileAcceptsCaseInsensitiveHTTPS() throws {
        XCTAssertNoThrow(
            try NavidromeServerProfile.validated(
                name: "Home",
                serverURL: "HTTPS://music.example.com",
                username: "listener"
            )
        )
    }

    func testValidatedProfileAddsHTTPSToMissingScheme() throws {
        let profile = try NavidromeServerProfile.validated(
            name: "Home",
            serverURL: "music.example.com",
            username: "listener"
        )

        XCTAssertEqual(profile.baseURL.absoluteString, "https://music.example.com")
    }

    func testValidatedProfileRejectsNonHTTPSSchemes() {
        XCTAssertThrowsError(
            try NavidromeServerProfile.validated(
                name: "Home",
                serverURL: "http://music.example.com",
                username: "listener"
            )
        ) { error in
            XCTAssertEqual(
                error as? NavidromeProfileValidationError,
                .secureConnectionRequired
            )
        }

        for serverURL in ["ftp://music.example.com", "file:///tmp/music"] {
            XCTAssertThrowsError(
                try NavidromeServerProfile.validated(
                    name: "Home",
                    serverURL: serverURL,
                    username: "listener"
                ),
                "Expected rejection for \(serverURL)"
            ) { error in
                XCTAssertTrue(error is NavidromeProfileValidationError)
            }
        }
    }

    func testAlbumListRequestUsesAlphabeticalPagination() throws {
        let profile = NavidromeServerProfile(
            name: "Test Server",
            baseURL: URL(string: "https://music.example.com/navidrome")!,
            username: "listener"
        )
        let request = try OpenSubsonicRequestBuilder().albumListRequest(
            profile: profile,
            password: "password",
            salt: "abcdef",
            offset: 500,
            size: 500
        )

        XCTAssertEqual(
            request.url?.path,
            "/navidrome/rest/getAlbumList2"
        )
        let body = try XCTUnwrap(
            request.httpBody.flatMap { String(data: $0, encoding: .utf8) }
        )
        XCTAssertTrue(body.contains("type=alphabeticalByName"))
        XCTAssertTrue(body.contains("offset=500"))
        XCTAssertTrue(body.contains("size=500"))
    }

    func testAlbumDetailRequestUsesServerAlbumID() throws {
        let profile = NavidromeServerProfile(
            name: "Test Server",
            baseURL: URL(string: "https://music.example.com")!,
            username: "listener"
        )
        let request = try OpenSubsonicRequestBuilder().albumRequest(
            profile: profile,
            password: "password",
            salt: "abcdef",
            albumID: "album/id"
        )

        XCTAssertEqual(request.url?.path, "/rest/getAlbum")
        let body = try XCTUnwrap(
            request.httpBody.flatMap { String(data: $0, encoding: .utf8) }
        )
        XCTAssertTrue(body.contains("id=album%2Fid"))
    }

    func testRawStreamRequestUsesSongIDWithoutTranscodingParameters() throws {
        let profile = NavidromeServerProfile(
            name: "Test Server",
            baseURL: URL(string: "https://music.example.com/navidrome")!,
            username: "listener"
        )
        let request = try OpenSubsonicRequestBuilder().streamRequest(
            profile: profile,
            password: "super secret",
            salt: "abcdef",
            songID: "song/id"
        )

        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/navidrome/rest/stream")
        XCTAssertNil(request.url?.query)
        XCTAssertEqual(
            request.value(forHTTPHeaderField: "Accept"),
            "audio/*, application/octet-stream"
        )

        let body = try XCTUnwrap(
            request.httpBody.flatMap { String(data: $0, encoding: .utf8) }
        )
        XCTAssertTrue(body.contains("id=song%2Fid"))
        XCTAssertTrue(body.contains("format=raw"))
        XCTAssertFalse(body.localizedCaseInsensitiveContains("bitrate"))
        XCTAssertFalse(body.localizedCaseInsensitiveContains("transcod"))
        XCTAssertFalse(body.contains("super"))
        XCTAssertFalse(body.contains("secret"))
        XCTAssertFalse(body.contains("p="))
    }

    func testRendererStreamURLCarriesTokenButNeverPlainPassword() throws {
        let profile = NavidromeServerProfile(
            name: "Test Server",
            baseURL: URL(string: "https://music.example.com/navidrome")!,
            username: "listener"
        )
        let url = try OpenSubsonicRequestBuilder().rendererStreamURL(
            profile: profile,
            password: "super secret",
            salt: "abcdef",
            songID: "song/id"
        )
        let components = try XCTUnwrap(
            URLComponents(url: url, resolvingAgainstBaseURL: false)
        )
        let query = Dictionary(
            uniqueKeysWithValues: (components.queryItems ?? []).map {
                ($0.name, $0.value ?? "")
            }
        )

        XCTAssertEqual(components.path, "/navidrome/rest/stream.view")
        XCTAssertEqual(query["f"], "json")
        XCTAssertEqual(query["u"], "listener")
        XCTAssertEqual(query["s"], "abcdef")
        XCTAssertEqual(query["id"], "song/id")
        XCTAssertEqual(query["format"], "raw")
        XCTAssertEqual(query["maxBitRate"], "0")
        XCTAssertEqual(
            query["t"],
            OpenSubsonicAuthentication.token(
                password: "super secret",
                salt: "abcdef"
            )
        )
        XCTAssertFalse(url.absoluteString.contains("super"))
        XCTAssertFalse(url.absoluteString.contains("secret"))
        XCTAssertNil(query["p"])
    }

    func testRendererAddressAllowsLocalHTTPButRejectsPublicHTTP() throws {
        XCTAssertEqual(
            try NavidromeRendererServerURL.validated("umbrel.local:4533")
                .absoluteString,
            "http://umbrel.local:4533"
        )
        XCTAssertEqual(
            try NavidromeRendererServerURL.validated("http://192.168.0.10:4533")
                .host,
            "192.168.0.10"
        )
        XCTAssertThrowsError(
            try NavidromeRendererServerURL.validated(
                "http://music.example.com:4533"
            )
        ) { error in
            XCTAssertEqual(
                error as? NavidromeRendererServerURLError,
                .insecurePublicAddress
            )
        }
    }

    func testRequestsAllowPrivateLocalHTTP() throws {
        let profile = NavidromeServerProfile(
            name: "Home LAN",
            baseURL: URL(string: "http://umbrel.local:4533")!,
            username: "listener"
        )
        let builder = OpenSubsonicRequestBuilder()

        XCTAssertNoThrow(
            try builder.pingRequest(
                profile: profile,
                password: "password",
                salt: "abcdef"
            )
        )
        XCTAssertEqual(
            try builder.rendererStreamURL(
                profile: profile,
                password: "password",
                salt: "abcdef",
                songID: "song-1"
            ).scheme,
            "http"
        )
    }

    func testAlbumResponsesDecodeReleaseMusicBrainzID() throws {
        let data = Data(
            """
            {
              "subsonic-response": {
                "status": "ok",
                "albumList2": {
                  "album": [{
                    "id": "album-1",
                    "name": "Release",
                    "artist": "Artist 1 feat. Artist 2",
                    "artists": [{
                      "id": "artist-1",
                      "name": "Artist 1"
                    }, {
                      "id": "artist-2",
                      "name": "Artist 2"
                    }],
                    "musicBrainzId": "189002e7-3285-4e2e-92a3-7f6c30d407a2"
                  }]
                }
              }
            }
            """.utf8
        )

        let envelope = try JSONDecoder().decode(
            OpenSubsonicAlbumListEnvelope.self,
            from: data
        )

        XCTAssertEqual(
            envelope.response.albumList?.albums.first?.musicBrainzID,
            "189002e7-3285-4e2e-92a3-7f6c30d407a2"
        )
        XCTAssertEqual(
            envelope.response.albumList?.albums.first?.artist,
            "Artist 1 feat. Artist 2"
        )
        XCTAssertEqual(
            envelope.response.albumList?.albums.first?.artists.map(\.name),
            ["Artist 1", "Artist 2"]
        )
    }

    func testAlbumDetailDecodesSongRecordingMusicBrainzIDs() throws {
        let data = Data(
            """
            {
              "subsonic-response": {
                "status": "ok",
                "album": {
                  "id": "album-1",
                  "name": "Release",
                  "musicBrainzId": "189002e7-3285-4e2e-92a3-7f6c30d407a2",
                  "song": [{
                    "id": "song-1",
                    "musicBrainzId": "bf99cae5-3b83-437a-a266-7126bd5653bf",
                    "discNumber": 2,
                    "track": 3,
                    "title": "Hi-Res Track",
                    "suffix": "flac",
                    "contentType": "audio/flac",
                    "size": 123456789,
                    "duration": 321,
                    "bitRate": 4512,
                    "samplingRate": 96000,
                    "bitDepth": 24,
                    "channelCount": 2
                  }]
                }
              }
            }
            """.utf8
        )

        let envelope = try JSONDecoder().decode(
            OpenSubsonicAlbumEnvelope.self,
            from: data
        )

        XCTAssertEqual(
            envelope.response.album?.songs.first?.musicBrainzID,
            "bf99cae5-3b83-437a-a266-7126bd5653bf"
        )
        let song = try XCTUnwrap(envelope.response.album?.songs.first)
        XCTAssertEqual(song.discNumber, 2)
        XCTAssertEqual(song.track, 3)
        XCTAssertEqual(song.title, "Hi-Res Track")
        XCTAssertEqual(song.suffix, "flac")
        XCTAssertEqual(song.contentType, "audio/flac")
        XCTAssertEqual(song.size, 123_456_789)
        XCTAssertEqual(song.duration, 321)
        XCTAssertEqual(song.bitRate, 4_512)
        XCTAssertEqual(song.samplingRate, 96_000)
        XCTAssertEqual(song.bitDepth, 24)
        XCTAssertEqual(song.channelCount, 2)
    }

    func testAuthenticatedRequestsRejectHTTP() {
        XCTAssertThrowsError(
            try pingRequest(baseURL: URL(string: "http://music.example.com")!)
        ) { error in
            XCTAssertEqual(error as? NavidromeConnectionError, .secureConnectionRequired)
        }
    }

    func testRequestBuilderRejectsNonHTTPSSchemes() {
        for serverURL in [
            "ftp://music.example.com",
            "file:///tmp/music"
        ] {
            XCTAssertThrowsError(
                try pingRequest(baseURL: URL(string: serverURL)!),
                "Expected rejection for \(serverURL)"
            ) { error in
                XCTAssertEqual(error as? NavidromeConnectionError, .secureConnectionRequired)
            }
        }
    }

    func testVerifierAcceptsModernNavidromeResponse() throws {
        let data = Data(
            """
            {
              "subsonic-response": {
                "status": "ok",
                "version": "1.16.1",
                "type": "navidrome",
                "serverVersion": "0.58.0",
                "openSubsonic": true
              }
            }
            """.utf8
        )

        let identity = try verify(data)

        XCTAssertEqual(identity.serverVersion, "0.58.0")
        XCTAssertEqual(identity.protocolVersion, "1.16.1")
    }

    func testVerifierRequiresOpenSubsonic() {
        let data = Data(
            """
            {
              "subsonic-response": {
                "status": "ok",
                "version": "1.16.1",
                "type": "navidrome"
              }
            }
            """.utf8
        )

        XCTAssertThrowsError(try verify(data)) { error in
            XCTAssertEqual(error as? NavidromeConnectionError, .openSubsonicRequired)
        }
    }

    func testVerifierRejectsNonNavidromeServer() {
        let data = Data(
            """
            {
              "subsonic-response": {
                "status": "ok",
                "version": "1.16.1",
                "type": "another-server",
                "openSubsonic": true
              }
            }
            """.utf8
        )

        XCTAssertThrowsError(try verify(data)) { error in
            XCTAssertEqual(
                error as? NavidromeConnectionError,
                .notNavidrome(serverType: "another-server")
            )
        }
    }

    func testVerifierSurfacesServerRejection() {
        let data = Data(
            """
            {
              "subsonic-response": {
                "status": "failed",
                "version": "1.16.1",
                "error": {
                  "code": 40,
                  "message": "Wrong username or password"
                }
              }
            }
            """.utf8
        )

        XCTAssertThrowsError(try verify(data)) { error in
            XCTAssertEqual(
                error as? NavidromeConnectionError,
                .serverRejected(code: 40, message: "Wrong username or password")
            )
        }
    }

    func testPersistedProfileContainsNoPassword() throws {
        let profile = NavidromeServerProfile(
            name: "Home",
            baseURL: URL(string: "https://music.example.com")!,
            username: "listener"
        )

        let data = try JSONEncoder().encode(profile)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))

        XCTAssertFalse(json.localizedCaseInsensitiveContains("password"))
    }
}

private actor PausedNavidromeIdentifier: NavidromeIdentifying {
    private var pendingRequest: CheckedContinuation<NavidromeServerIdentity, Error>?
    private var requestWaiters: [CheckedContinuation<Void, Never>] = []

    func identifyNavidrome(
        profile: NavidromeServerProfile,
        password: String
    ) async throws -> NavidromeServerIdentity {
        try await withCheckedThrowingContinuation { continuation in
            pendingRequest = continuation
            requestWaiters.forEach { $0.resume() }
            requestWaiters.removeAll()
        }
    }

    func waitForRequest() async {
        guard pendingRequest == nil else { return }
        await withCheckedContinuation { continuation in
            requestWaiters.append(continuation)
        }
    }

    func complete(with identity: NavidromeServerIdentity) {
        pendingRequest?.resume(returning: identity)
        pendingRequest = nil
    }
}

private actor ParallelNavidromeIdentifier: NavidromeIdentifying {
    private let onRequest: @Sendable (String) -> Void
    private var waiting = [String: CheckedContinuation<NavidromeServerIdentity, Never>]()
    private var completed = [String: NavidromeServerIdentity]()

    init(onRequest: @escaping @Sendable (String) -> Void) {
        self.onRequest = onRequest
    }

    func identifyNavidrome(
        profile: NavidromeServerProfile, password: String
    ) async throws -> NavidromeServerIdentity {
        let host = profile.baseURL.host ?? ""
        onRequest(host)
        if let identity = completed.removeValue(forKey: host) { return identity }
        return await withCheckedContinuation { waiting[host] = $0 }
    }

    func complete(host: String, identity: NavidromeServerIdentity) {
        if let request = waiting.removeValue(forKey: host) {
            request.resume(returning: identity)
        } else {
            completed[host] = identity
        }
    }
}

actor NavidromeIdentifierStub: NavidromeIdentifying {
    var resultsByHost: [String: Result<NavidromeServerIdentity, Error>]
    private(set) var requestedHosts: [String] = []

    func setResult(_ result: Result<NavidromeServerIdentity, Error>, for host: String) {
        resultsByHost[host] = result
    }

    init(resultsByHost: [String: Result<NavidromeServerIdentity, Error>]) {
        self.resultsByHost = resultsByHost
    }

    func identifyNavidrome(
        profile: NavidromeServerProfile,
        password: String
    ) async throws -> NavidromeServerIdentity {
        requestedHosts.append(profile.baseURL.host ?? "")
        guard let result = resultsByHost[profile.baseURL.host ?? ""] else {
            throw NavidromeConnectionError.invalidResponse
        }
        return try result.get()
    }
}

final class NavidromeCredentialStoreStub:
    NavidromeCredentialStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var passwords: [UUID: String] = [:]
    private var reads = 0
    var readCount: Int { lock.withLock { reads } }

    func save(password: String, for profileID: UUID) throws {
        lock.withLock { passwords[profileID] = password }
    }

    func password(for profileID: UUID) throws -> String? {
        lock.withLock {
            reads += 1
            return passwords[profileID]
        }
    }

    func deletePassword(for profileID: UUID) throws {
        lock.withLock { _ = passwords.removeValue(forKey: profileID) }
    }
}

private actor ConnectionCatalogClientStub: OpenSubsonicCatalogClientProtocol {
    static let releaseID = "189002e7-3285-4e2e-92a3-7f6c30d407a2"
    private(set) var passwords: [String] = []

    func albumListPage(profile: NavidromeServerProfile, password: String,
                       offset: Int, size: Int) async throws -> [OpenSubsonicAlbum] {
        passwords.append(password)
        return [
            OpenSubsonicAlbum(id: "tagged", name: "Tagged", musicBrainzID: Self.releaseID),
            OpenSubsonicAlbum(id: "untagged", name: "Untagged", musicBrainzID: nil)
        ]
    }
    func album(profile: NavidromeServerProfile, password: String,
               id: String) async throws -> OpenSubsonicAlbum {
        throw NavidromeConnectionError.invalidResponse
    }
    func song(profile: NavidromeServerProfile, password: String,
              id: String) async throws -> OpenSubsonicSong {
        throw NavidromeConnectionError.invalidResponse
    }
}
