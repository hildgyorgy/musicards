import XCTest
@testable import MusiCards_Sync

final class SyncConfigurationValidatorTests: XCTestCase {
    private let validator = SyncConfigurationValidator(
        directoryExists: { _ in true }
    )

    func testRejectsDangerousRemoteDestinationsAfterNormalization() {
        for path in ["/", "//", "/srv/music/../..", "/home", "/home/music/", "/Users/listener",
                     "/root", "/etc", "/etc/ssh", "/usr/local", "/var/lib", "/Volumes", "/mnt"] {
            var config = configuration(source: "/Volumes/Music", destination: "/unused")
            config.destination = remoteDestination()
            config.destination.path = path
            XCTAssertThrowsError(try validator.validate(config), path) { error in
                XCTAssertEqual(error as? SyncConfigurationValidator.ValidationError, .unsafeDestinationPath, path)
            }
        }
    }

    func testAllowsDedicatedRemoteMusicFolders() {
        for path in ["/srv/music/", "/home/music/library/", "/Users/listener/Music/",
                     "/mnt/music/", "/media/ssd/", "/var/lib/navidrome/music/", "/opt/music/"] {
            var config = configuration(source: "/Volumes/Music", destination: "/unused")
            config.destination = remoteDestination()
            config.destination.path = path
            XCTAssertNoThrow(try validator.validate(config), path)
        }
    }

    func testRejectsLocalHomeAndSystemFoldersWithExternalSource() {
        for path in [FileManager.default.homeDirectoryForCurrentUser.path, "/Users", "/Applications", "/Library"] {
            XCTAssertThrowsError(try validator.validate(configuration(
                source: "/Volumes/Music", destination: path
            ))) { error in
                XCTAssertEqual(error as? SyncConfigurationValidator.ValidationError, .unsafeDestinationPath)
            }
        }
    }

    func testRejectsSymlinkToProtectedLocalFolder() throws {
        let link = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: FileManager.default.homeDirectoryForCurrentUser)
        defer { try? FileManager.default.removeItem(at: link) }
        XCTAssertThrowsError(try validator.validate(configuration(
            source: "/Volumes/Music", destination: link.path
        ))) { error in
            XCTAssertEqual(error as? SyncConfigurationValidator.ValidationError, .unsafeDestinationPath)
        }
    }

    func testAllowsSeparateLocalFolders() throws {
        XCTAssertNoThrow(
            try validator.validate(
                configuration(source: "/Volumes/Music", destination: "/Volumes/Backup/Music")
            )
        )
    }

    func testRejectsVolumeRootsAndAllowsTheirMusicSubfolders() throws {
        let mountPoints = ["/Volumes/Backup", "/Users/listener/mounts/archive"]
        let validator = SyncConfigurationValidator(
            directoryExists: { _ in true },
            isVolumeRoot: { mountPoints.contains($0.path) }
        )
        for root in mountPoints {
            XCTAssertThrowsError(try validator.validate(configuration(
                source: "/Volumes/Source", destination: root + "/Music/../"
            ))) { error in
                XCTAssertEqual(error as? SyncConfigurationValidator.ValidationError, .localVolumeRoot)
            }
            XCTAssertNoThrow(try validator.validate(configuration(
                source: "/Volumes/Source", destination: root + "/Music"
            )))
        }
        XCTAssertThrowsError(try SyncConfigurationValidator().validateLocalDestinationSafety("/")) { error in
            XCTAssertEqual(error as? SyncConfigurationValidator.ValidationError, .localVolumeRoot)
        }
    }

    func testRejectsSymlinkToVolumeRoot() throws {
        let manager = FileManager.default
        let fixture = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let mount = fixture.appendingPathComponent("Mounted disk")
        let link = fixture.appendingPathComponent("Backup")
        try manager.createDirectory(at: mount, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: fixture) }
        try manager.createSymbolicLink(at: link, withDestinationURL: mount)
        let resolvedMount = mount.resolvingSymlinksInPath().path
        let validator = SyncConfigurationValidator(isVolumeRoot: { $0.path == resolvedMount })

        XCTAssertThrowsError(try validator.validateLocalDestinationSafety(link.path)) { error in
            XCTAssertEqual(error as? SyncConfigurationValidator.ValidationError, .localVolumeRoot)
        }
    }

    func testRejectsPersonalFolderRootsButAllowsDedicatedSubfolders() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for path in ["\(home)/Desktop", "\(home)/Downloads", "\(home)/Pictures",
                     "/Users/listener/Documents", "/Users/listener/Music", "/home/listener/Movies"] {
            XCTAssertThrowsError(try validator.validate(configuration(
                source: "/Volumes/Source", destination: path
            )), path) { error in
                XCTAssertEqual(error as? SyncConfigurationValidator.ValidationError, .localPersonalFolder)
            }
            XCTAssertNoThrow(try validator.validate(configuration(
                source: "/Volumes/Source", destination: path + "/Music Mirror"
            )), path)
        }
    }

    func testLocalOnlyRootsAreStillValidAsRemoteLocations() throws {
        for path in ["/Volumes/ServerDisk", "/Users/listener/Documents", "/home/listener/Music"] {
            var config = configuration(source: "/Volumes/Source", destination: "/unused")
            config.destination = remoteDestination()
            config.destination.path = path
            XCTAssertNoThrow(try validator.validate(config), path)
        }
    }

    func testRejectsSameLocalFolder() {
        XCTAssertThrowsError(
            try validator.validate(
                configuration(source: "/Volumes/Music", destination: "/Volumes/Music/")
            )
        ) { error in
            XCTAssertEqual(
                error as? SyncConfigurationValidator.ValidationError,
                .sameSourceAndDestination
            )
        }
    }

    func testRejectsDestinationInsideSource() {
        XCTAssertThrowsError(
            try validator.validate(
                configuration(
                    source: "/Volumes/Music",
                    destination: "/Volumes/Music/Backup"
                )
            )
        ) { error in
            XCTAssertEqual(
                error as? SyncConfigurationValidator.ValidationError,
                .destinationInsideSource
            )
        }
    }

    func testRejectsSourceInsideDestination() {
        XCTAssertThrowsError(
            try validator.validate(
                configuration(
                    source: "/Volumes/Backup/Music",
                    destination: "/Volumes/Backup"
                )
            )
        ) { error in
            XCTAssertEqual(
                error as? SyncConfigurationValidator.ValidationError,
                .sourceInsideDestination
            )
        }
    }

    func testRemoteDestinationDoesNotUseLocalOverlapRules() throws {
        var configuration = SyncConfiguration.defaultConfiguration
        configuration.sourcePath = "/Music/"
        configuration.destination = remoteDestination()

        XCTAssertNoThrow(try validator.validate(configuration))
    }

    func testRejectsIncompleteRemoteDestination() {
        var configuration = SyncConfiguration.defaultConfiguration
        configuration.sourcePath = "/Music/"
        configuration.destination = DestinationProfile(
            name: "Server",
            kind: .remote,
            user: "music",
            host: "",
            path: "/srv/music/"
        )

        XCTAssertThrowsError(try validator.validate(configuration)) { error in
            XCTAssertEqual(
                error as? SyncConfigurationValidator.ValidationError,
                .incompleteRemoteDestination
            )
        }
    }

    func testRejectsInvalidRemotePort() {
        var configuration = SyncConfiguration.defaultConfiguration
        configuration.sourcePath = "/Music/"
        configuration.destination = DestinationProfile(
            name: "Server",
            kind: .remote,
            user: "music",
            host: "server.local",
            port: 70_000,
            path: "/srv/music/"
        )

        XCTAssertThrowsError(try validator.validate(configuration)) { error in
            XCTAssertEqual(
                error as? SyncConfigurationValidator.ValidationError,
                .invalidRemotePort
            )
        }
    }

    func testAcceptsConservativeRemoteUsernamesAndHosts() {
        for (user, host) in [
            ("gyuri", "umbrel.local"),
            ("music_user", "server.example.com"),
            ("backup-user", "192.168.1.90"),
            ("user123", "server.example.com")
        ] {
            var configuration = SyncConfiguration.defaultConfiguration
            configuration.sourcePath = "/Music/"
            configuration.destination = DestinationProfile(
                name: "Server",
                kind: .remote,
                user: user,
                host: host,
                path: "/srv/music/"
            )
            XCTAssertNoThrow(try validator.validate(configuration))
        }
    }

    func testRejectsUnsafeRemoteUsernames() {
        for user in ["", "user name", "user@example", "-user", "user:foo", "user/foo", "user;rm"] {
            var configuration = SyncConfiguration.defaultConfiguration
            configuration.destination = DestinationProfile(
                name: "Server", kind: .remote, user: user,
                host: "server.example.com", path: "/srv/music/"
            )
            XCTAssertThrowsError(try validator.validate(configuration)) { error in
                XCTAssertEqual(
                    error as? SyncConfigurationValidator.ValidationError,
                    user.isEmpty ? .incompleteRemoteDestination : .invalidRemoteUsername
                )
            }
        }
    }

    func testRejectsUnsafeRemoteHostnames() {
        for host in ["", "my server", "-example.com", "user@example.com", "example.com:22", "example.com/path", "example.com;rm"] {
            var configuration = SyncConfiguration.defaultConfiguration
            configuration.destination = DestinationProfile(
                name: "Server", kind: .remote, user: "music",
                host: host, path: "/srv/music/"
            )
            XCTAssertThrowsError(try validator.validate(configuration)) { error in
                XCTAssertEqual(
                    error as? SyncConfigurationValidator.ValidationError,
                    host.isEmpty ? .incompleteRemoteDestination : .invalidRemoteHostname
                )
            }
        }
    }

    func testRejectsUnavailableLocalDestination() {
        let validator = SyncConfigurationValidator(
            directoryExists: { path in path != "/Volumes/Missing" }
        )

        XCTAssertThrowsError(
            try validator.validate(
                configuration(
                    source: "/Volumes/Source",
                    destination: "/Volumes/Missing"
                )
            )
        ) { error in
            XCTAssertEqual(
                error as? SyncConfigurationValidator.ValidationError,
                .localDestinationUnavailable("/Volumes/Missing")
            )
        }
    }

    private func configuration(
        source: String,
        destination: String
    ) -> SyncConfiguration {
        SyncConfiguration(
            sourcePath: source,
            destination: DestinationProfile(
                name: "Local folder",
                kind: .local,
                path: destination
            ),
            sshKeyPath: "/tmp/key"
        )
    }

    private func remoteDestination() -> DestinationProfile {
        DestinationProfile(
            name: "Test server",
            kind: .remote,
            user: "music",
            host: "server.local",
            path: "/srv/music/"
        )
    }
}
