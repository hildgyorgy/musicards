import Foundation
import XCTest
@testable import MusiCards

extension XCTestCase {
    @MainActor
    func makeTestAppModel(
        playbackEngine: PlaybackEngine,
        libraryManager: LibraryManager? = nil,
        rendererBrowser: UPnPRendererBrowser? = nil,
        navidromeConnection: NavidromeConnectionStore? = nil,
        releaseDetailLoader: (@Sendable (String) async throws -> MBRelease)? = nil,
        releaseCoverLoader: (@Sendable (String) async -> PlatformImage?)? = nil,
        streamingEditionsLoader:
            ((String, Int, Int) async throws -> (releases: [MBReleaseSearchResult], hasMore: Bool))? = nil,
        artistDetailLoader: (@Sendable (String) async throws -> MBArtistDetail)? = nil,
        artistReleaseGroupsLoader: (@Sendable (String, Int, Int) async throws -> (groups: [MBReleaseGroupSummary], hasMore: Bool))? = nil,
        artistWikipediaLoader: (@Sendable (URL) async throws -> WikipediaSummary?)? = nil,
        recentContentCache: RecentContentCache? = nil
    ) -> MusiCardsAppModel {
        let suite = "MusiCardsTests.AppModel.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        addTeardownBlock {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }

        return MusiCardsAppModel(
            playbackEngine: playbackEngine,
            libraryManager: libraryManager,
            rendererBrowser: rendererBrowser ?? UPnPRendererBrowser(userDefaults: defaults),
            navidromeConnection: navidromeConnection ?? NavidromeConnectionStore(
                defaults: defaults, credentialStore: NavidromeCredentialStoreStub()
            ),
            releaseDetailLoader: releaseDetailLoader,
            releaseCoverLoader: releaseCoverLoader,
            streamingEditionsLoader: streamingEditionsLoader,
            artistDetailLoader: artistDetailLoader,
            artistReleaseGroupsLoader: artistReleaseGroupsLoader,
            artistWikipediaLoader: artistWikipediaLoader,
            recentContentCache: recentContentCache ?? RecentContentCache(
                fileURL: directory.appendingPathComponent("RecentContent.json")
            ),
            defaults: defaults,
            localLibrary: LocalLibraryStore(inMemory: true)
        )
    }
}
