//
//  MusiCardsAppModel.swift
//  MusiCards
//
//  Created by Hild György on 2026. 04. 07..
//

import Foundation
import SwiftUI
import Combine
import OSLog
import Network
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AppKit)
import AppKit
#endif

@MainActor
private final class CarPlayRouteState {
    var session: UUID?
    var isActive: Bool { session != nil }
}

@MainActor
final class MusiCardsAppModel: ObservableObject {
    nonisolated private static let rendererAdoptionLogger = Logger(
        subsystem: "hu.hildgyorgy.musicards",
        category: "RendererAdoption"
    )

    @Published var deckSelection = DeckSelection<MusiCardID>(
        activeID: .home,
        activeSlotIndex: 0
    ) {
        didSet {
            if oldValue.activeID != deckSelection.activeID
                || oldValue.activeSlotIndex != deckSelection.activeSlotIndex {
                deckSelectionGeneration &+= 1
                if oldValue.activeID == .release || deckSelection.activeID == .release {
                    releaseModel.setCardVisible(deckSelection.activeID == .release)
                }
            }
        }
    }
    private var deckSelectionGeneration: UInt64 = 0

    var selectedReleaseID: String? {
        get { releaseModel.selectedReleaseID }
        set { releaseModel.selectedReleaseID = newValue }
    }
    var selectedRelease: MBRelease? {
        get { releaseModel.selectedRelease }
        set { releaseModel.selectedRelease = newValue }
    }
    var borrowedStreamingLinks: BorrowedStreamingLinks { releaseModel.borrowedStreamingLinks }
    var selectedReleaseCover: PlatformImage? {
        get { releaseModel.selectedReleaseCover }
        set { releaseModel.selectedReleaseCover = newValue }
    }
    var isLoadingRelease: Bool { releaseModel.isLoadingRelease }
    var selectedArtistID: String? { artistModel.selectedArtistID }
    var selectedArtist: MBArtistDetail? { artistModel.selectedArtist }
    var selectedArtistName: String { artistModel.selectedArtistName }
    var selectedArtistLifeSpan: String? { artistModel.selectedArtistLifeSpan }
    var isLoadingArtistHeader: Bool { artistModel.isLoadingArtistHeader }
    var isLoadingArtistWikipedia: Bool { artistModel.isLoadingArtistWikipedia }
    var isLoadingArtistDiscography: Bool { artistModel.isLoadingArtistDiscography }
    var artistReleaseGroups: [MBReleaseGroupSummary] { artistModel.artistReleaseGroups }
    var discographyError: Error? { artistModel.discographyError }
    var artistWikipedia: WikipediaSummary? { artistModel.artistWikipedia }
    var artistWikipediaError: Error? { artistModel.artistWikipediaError }
    var isArtistWikipediaUnavailable: Bool { artistModel.isArtistWikipediaUnavailable }
    var releaseError: Error? { releaseModel.releaseError }
    var artistError: Error? { artistModel.artistError }
    var recentArtists: [SearchArtistRow] { recents.recentArtists }
    var recentReleases: [SearchReleaseRow] { recents.recentReleases }
    var nowPlayingRelease: SearchReleaseRow? {
        #if os(iOS)
        discovery.nowPlayingRelease
        #else
        nil
        #endif
    }
    @Published private(set) var hasCurrentPlaybackItem = false

    #if os(iOS)
    var isShazamListening: Bool { discovery.isShazamListening }
    var shazamStatusMessage: String? { discovery.shazamStatusMessage }
    #else
    var isShazamListening: Bool { false }
    var shazamStatusMessage: String? { nil }
    #endif

    // Pagination for release groups
    var isLoadingMoreReleaseGroups: Bool { artistModel.isLoadingMoreReleaseGroups }
    var hasMoreReleaseGroups: Bool { artistModel.hasMoreReleaseGroups }
    var releaseGroupPaginationError: Error? { artistModel.releaseGroupPaginationError }

    @Published var activeLibrarySource: LibrarySource? {
        didSet {
            libraryManager.setActiveSource(activeLibrarySource)
            LibrarySourcePreference.save(activeLibrarySource, to: defaults)
            if activeLibrarySource != .navidrome,
               rendererBrowser.hasSelectedRendererPreference {
                rendererBrowser.selectSystemAudioImmediately()
            }
        }
    }

    let searchViewModel: SearchViewModel
    let trackDetailStore: TrackDetailStore
    let classicalMetadataStore: ClassicalMetadataStore
    let playbackController: PlaybackController
    let localLibrary: LocalLibraryStore
    let libraryManager: LibraryManager
    let navidromeConnection: NavidromeConnectionStore
    let rendererBrowser: UPnPRendererBrowser
    private let playbackStarter: PlaybackStarter
    private let carPlayRoute: CarPlayRouteState

    private var localPlaybackNowPlayingCoordinator:
        PlatformNowPlayingCoordinator?
    private var playbackItemObservation: AnyCancellable?
    private var rendererOutputObservation: AnyCancellable?
    private var endpointObservation: AnyCancellable?
    private let networkMonitor = NWPathMonitor()

    private let musicBrainzService = MusicBrainzService()
    private let releaseDetailLoader: @Sendable (String) async throws -> MBRelease
    private let streamingEditionsLoader:
        (String, Int, Int) async throws -> (releases: [MBReleaseSearchResult], hasMore: Bool)
    private let releaseCoverLoader: @Sendable (String) async -> PlatformImage?
    private let artistDetailLoader:
        @Sendable (String) async throws -> MBArtistDetail
    private let artistReleaseGroupsLoader:
        @Sendable (String, Int, Int) async throws
        -> (groups: [MBReleaseGroupSummary], hasMore: Bool)
    private let artistWikipediaLoader:
        @Sendable (URL) async throws -> WikipediaSummary?
    private let recentContentCache: RecentContentCache

    private let recents: RecentsStore
    private let defaults: UserDefaults

#if os(iOS)
    private lazy var discovery = DiscoveryModel(service: musicBrainzService)
    #endif

    var releaseLoadTask: Task<Void, Never>? { releaseModel.releaseLoadTask }
    var releaseCoverTask: Task<Void, Never>? { releaseModel.releaseCoverTask }
    var streamingLinksTask: Task<Void, Never>? { releaseModel.streamingLinksTask }
    var isBackgroundReleaseLoad: Bool { releaseModel.isBackgroundReleaseLoad }
    private var libraryArtistResolutionTask: Task<Void, Never>?

    private lazy var releaseModel = ReleaseModel(
        libraryManager: libraryManager, playbackController: playbackController,
        recentContentCache: recentContentCache, recents: recents,
        releaseDetailLoader: releaseDetailLoader, releaseCoverLoader: releaseCoverLoader,
        streamingEditionsLoader: streamingEditionsLoader
    )

    private lazy var artistModel = ArtistModel(
        libraryManager: libraryManager, recentContentCache: recentContentCache,
        artistDetailLoader: artistDetailLoader, artistReleaseGroupsLoader: artistReleaseGroupsLoader,
        artistWikipediaLoader: artistWikipediaLoader,
        isRecentArtist: { [weak self] id in self?.recentArtists.contains { $0.id == id } == true },
        shouldPrefetchHiddenGroups: { [weak self] in
            self?.searchViewModel.searchScope == .libraryOnly && self?.deckSelection.activeID == .artist
        }
    )

    init(
        playbackEngine: PlaybackEngine? = nil,
        libraryManager injectedLibraryManager: LibraryManager? = nil,
        rendererBrowser: UPnPRendererBrowser = UPnPRendererBrowser(),
        navidromeConnection: NavidromeConnectionStore = NavidromeConnectionStore(),
        releaseDetailLoader: (@Sendable (String) async throws -> MBRelease)? = nil,
        releaseCoverLoader: (@Sendable (String) async -> PlatformImage?)? = nil,
        streamingEditionsLoader:
            ((String, Int, Int) async throws -> (releases: [MBReleaseSearchResult], hasMore: Bool))? = nil,
        artistDetailLoader:
            (@Sendable (String) async throws -> MBArtistDetail)? = nil,
        artistReleaseGroupsLoader:
            (@Sendable (String, Int, Int) async throws
            -> (groups: [MBReleaseGroupSummary], hasMore: Bool))? = nil,
        artistWikipediaLoader:
            (@Sendable (URL) async throws -> WikipediaSummary?)? = nil,
        recentContentCache: RecentContentCache = .shared,
        searchBehavior: SearchBehavior = .scoped,
        defaults: UserDefaults = .standard,
        localLibrary: LocalLibraryStore = LocalLibraryStore()
    ) {
        let service = musicBrainzService
        self.defaults = defaults
        self.recents = RecentsStore(defaults: defaults, cache: recentContentCache)
        let carPlayRoute = CarPlayRouteState()
        self.carPlayRoute = carPlayRoute
        let navidromeLibraryProvider: NavidromeLibraryProvider?
        let libraryManager: LibraryManager
        if let injectedLibraryManager {
            libraryManager = injectedLibraryManager
            navidromeLibraryProvider = nil
        } else {
            let provider = NavidromeLibraryProvider(connectionStore: navidromeConnection)
            navidromeLibraryProvider = provider
            libraryManager = LibraryManager(
                localProvider: LocalLibraryProvider(store: localLibrary),
                navidromeProvider: provider
            )
        }
        let effectivePlaybackEngine: PlaybackEngine
        let rendererEngine: UPnPPlaybackEngine?
        if let playbackEngine {
            effectivePlaybackEngine = playbackEngine
            rendererEngine = nil
        } else {
            let upnpRendererEngine = UPnPPlaybackEngine(
                streamURLProvider: NavidromeRendererStreamURLProvider(
                    connection: navidromeConnection
                )
            )
            rendererEngine = upnpRendererEngine
            effectivePlaybackEngine = OutputRoutingPlaybackEngine(
                systemEngine: PlaybackEngineFactory.makeDefault(),
                rendererEngine: upnpRendererEngine,
                selection: {
                    if carPlayRoute.isActive { return .system }
                    guard libraryManager.source == .navidrome else {
                        return .system
                    }
                    if let renderer = rendererBrowser.selectedRenderer {
                        guard navidromeConnection.canUseRenderer else {
                            return .unavailable(name: renderer.friendlyName)
                        }
                        return .renderer(renderer)
                    }
                    if rendererBrowser.hasSelectedRendererPreference {
                        return .unavailable(
                            name: rendererBrowser.selectedRendererDisplayName
                                ?? "network renderer"
                        )
                    }
                    return .system
                },
                validatePlayback: {
                    guard libraryManager.source == .navidrome else { return }
                    try await navidromeConnection.requirePlaybackConnection()
                    if carPlayRoute.isActive { return }
                    if rendererBrowser.hasSelectedRendererPreference,
                       !navidromeConnection.canUseRenderer {
                        throw NavidromeConnectionStoreError.localConnectionRequired
                    }
                }
            )
        }
        let playbackController = PlaybackController(
            engine: effectivePlaybackEngine,
            assetResolver: libraryManager
        )
        rendererEngine?.nextItemProvider = { [weak playbackController] in
            try await playbackController?.resolvedNextItemForRenderer()
        }
        rendererEngine?.releaseQueueProvider = { [weak playbackController] in
            try await playbackController?.resolvedReleaseQueueForRenderer()
        }
        let releasePlaybackQueueBuilder = ReleasePlaybackQueueBuilder(
            libraryManager: libraryManager
        )

        self.navidromeConnection = navidromeConnection
        self.rendererBrowser = rendererBrowser
        self.localLibrary = localLibrary
        self.libraryManager = libraryManager
        let detailLoader: @Sendable (String) async throws -> MBRelease = releaseDetailLoader ?? { id in
            try await service.loadRelease(id: id)
        }
        self.streamingEditionsLoader = streamingEditionsLoader ?? { id, limit, offset in
            try await service.fetchReleasesForReleaseGroup(id: id, limit: limit, offset: offset)
        }
        let coverLoader: @Sendable (String) async -> PlatformImage? = releaseCoverLoader ?? { id in
            await CoverArtCache.shared.image(for: id, size: .full)
        }
        self.releaseDetailLoader = detailLoader
        self.releaseCoverLoader = coverLoader
        self.playbackStarter = PlaybackStarter(
            playbackController: playbackController, libraryManager: libraryManager,
            releasePlaybackQueueBuilder: releasePlaybackQueueBuilder, navidromeConnection: navidromeConnection,
            releaseDetailLoader: detailLoader, releaseCoverLoader: coverLoader
        )
        self.artistDetailLoader = artistDetailLoader ?? { id in
            try await service.fetchArtist(id: id)
        }
        self.artistReleaseGroupsLoader = artistReleaseGroupsLoader
            ?? { id, limit, offset in
                try await service.fetchArtistReleaseGroups(
                    id: id,
                    limit: limit,
                    offset: offset
                )
            }
        self.artistWikipediaLoader = artistWikipediaLoader ?? { url in
            try await service.fetchWikipediaSummary(from: url)
        }
        self.recentContentCache = recentContentCache
        self.searchViewModel = SearchViewModel(
            service: service,
            libraryManager: libraryManager,
            searchBehavior: searchBehavior
        )
        let trackMetadata = WorkCachingTrackDetailService(service: service)
        self.trackDetailStore = TrackDetailStore(service: trackMetadata)
        self.classicalMetadataStore = ClassicalMetadataStore(service: trackMetadata)
        self.playbackController = playbackController
        self.rendererOutputObservation = rendererBrowser
            .$selectedRendererDisplayName
            .removeDuplicates()
            .sink { [weak playbackController] name in
                guard !carPlayRoute.isActive else { return }
                playbackController?.setExternalOutputDisplayName(name)
            }
        self.localPlaybackNowPlayingCoordinator =
            PlatformNowPlayingCoordinator(controller: self.playbackController)
        var previousEndpoint: URL?
        self.endpointObservation = navidromeConnection.$endpointState
            .removeDuplicates()
            .sink { [weak playbackController, weak navidromeConnection] state in
                guard state == .local || state == .remote || state.failure != nil else { return }
                Task { @MainActor [weak playbackController, weak navidromeConnection] in
                    await Task.yield()
                    guard let playbackController, let navidromeConnection,
                          navidromeConnection.endpointState == state else { return }
                    let endpoint = navidromeConnection.activeEndpointURL
                    if endpoint != previousEndpoint {
                        previousEndpoint = endpoint
                        playbackController.navidromeEndpointDidChange()
                    }
                    guard state != .local,
                          playbackController.externalOutputDisplayName != nil,
                          playbackController.status.isPlaying else { return }
                    await playbackController.pause()
                }
            }
        self.playbackItemObservation = self.playbackController.$currentIndex
            .map { $0 != nil }
            .removeDuplicates()
            .sink { [weak self] hasCurrentItem in
                self?.hasCurrentPlaybackItem = hasCurrentItem
            }

        if let navidromeLibraryProvider {
            playbackController.rendererQueueResolver = { songID in
                try await navidromeLibraryProvider.playbackQueue(containingNavidromeSongID: songID)
            }
        }
        playbackController.rendererPlaybackAdopted = { [weak self] queue in
            Task { @MainActor [weak self] in
                guard let self else { return }
                async let artwork: Void = self.preloadPlaybackArtwork(from: queue)
                await self.preloadPlaybackContext(from: queue)
                await artwork
            }
        }

        rendererBrowser.selectionCommitHandler = { [weak self] in
            guard let self, !self.carPlayRoute.isActive else { return }
            Task { @MainActor [weak self] in
                guard let self, !self.carPlayRoute.isActive else { return }
                await self.playbackController.outputSelectionDidChange()
                await self.adoptRendererPlaybackIfAvailable()
            }
        }
        rendererBrowser.selectedRendererResolvedHandler = { [weak self] in
            guard let self, !self.carPlayRoute.isActive else { return }
            Task { @MainActor [weak self] in
                guard let self, !self.carPlayRoute.isActive else { return }
                await self.playbackController.refreshOutputVolume()
                await self.adoptRendererPlaybackIfAvailable()
            }
        }

        let restoredLibrarySource = LibrarySourcePreference.restoredSource(
            from: defaults,
            navidromeIsConfigured: navidromeConnection.isConfigured
        )
        self.activeLibrarySource = restoredLibrarySource
        libraryManager.setActiveSource(restoredLibrarySource)
        LibrarySourcePreference.save(restoredLibrarySource, to: defaults)
        if restoredLibrarySource != .navidrome {
            rendererBrowser.selectSystemAudioImmediately()
        }

        networkMonitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.navidromeConnection.networkDidChange()
            }
        }
        if playbackEngine == nil {
            networkMonitor.start(queue: DispatchQueue(label: "MusiCards.network-path"))
        }
        if rendererBrowser.hasSelectedRendererPreference {
            rendererBrowser.refresh()
        }
        Task { [weak self] in
            await self?.recents.refreshReleaseMetadataFromCache()
        }
#if os(iOS)
        discovery.start()
        #endif
        #if os(macOS)
        localLibrary.startAutomaticRefresh()
        #endif
    }

    deinit {
        networkMonitor.cancel()
    }

    private func adoptRendererPlaybackIfAvailable() async {
        guard activeLibrarySource == .navidrome else { return }
        guard playbackController.canAdoptRendererPlayback else { return }
        do {
            guard let snapshot = try await playbackController.rendererSnapshot(),
                  snapshot.transport.state.isActive,
                  UPnPPlaybackEngine.navidromeSongID(
                    in: snapshot.position.trackURI
                  ) != nil else { return }
            guard activeLibrarySource == .navidrome,
                  playbackController.canAdoptRendererPlayback else { return }
            playbackController.followRendererPlaybackIfAvailable(snapshot)
        } catch {
            // Discovery and ordinary local playback remain usable when an
            // external renderer session cannot be identified as Navidrome.
            Self.rendererAdoptionLogger.notice(
                "Renderer playback could not be adopted errorType=\(String(reflecting: type(of: error)), privacy: .public) detail=\(error.localizedDescription, privacy: .private)"
            )
        }
    }

    /// Fetch the playing album's cover independently of the browsing selection
    /// so artwork never delays or restarts transport.
    func preloadPlaybackArtwork(from queue: ReleasePlaybackQueue) async {
        await playbackStarter.preloadPlaybackArtwork(from: queue)
    }

    func preloadPlaybackContext(
        from queue: ReleasePlaybackQueue
    ) async {
        guard let release = await releaseModel.preload(from: queue),
              selectedArtistID == nil,
              let artist = Self.unambiguousArtist(in: release) else { return }
        selectArtist(
            id: artist.id,
            name: artist.name,
            lifeSpan: nil,
            activateImmediately: false,
            priority: .utility
        )
    }

    func selectMusicFolder(_ url: URL) {
        localLibrary.selectMusicFolder(url)
    }

    func createOrUpdateLibraryIndex(_ url: URL) {
        #if os(macOS)
        localLibrary.createOrUpdateLibraryIndex(in: url)
        #endif
    }

    func disconnectMusicLibrary() {
        localLibrary.disconnectLibrary()
    }

    func restoreAudioOutputConfiguration() {
        playbackController.restoreOutputConfiguration()
    }

    func refreshActiveLibraryIfNeeded() {
        Task {
            if activeLibrarySource == .navidrome {
                await navidromeConnection.refreshReachableEndpoint()
                await libraryManager.refreshActiveCatalogIfNeeded()
            } else {
                await libraryManager.refreshActiveCatalogIfNeeded()
                await navidromeConnection.refreshReachableEndpoint()
            }
        }
    }

    func playIndexedTrack(releaseTrackID: String?, recordingID: String?) {
        guard let release = selectedRelease else { return }
        playbackStarter.playIndexedTrack(
            release: release, releaseTrackID: releaseTrackID, recordingID: recordingID,
            artworkData: { [weak self] in self?.playbackArtworkData(for: $0) }
        )
    }

    func playSelectedRelease() {
        guard let release = selectedRelease else { return }
        playbackStarter.playSelectedRelease(release) { [weak self] in
            self?.playbackArtworkData(for: $0)
        }
    }

    private func playbackArtworkData(for releaseID: String) -> Data? {
        guard selectedReleaseID == releaseID else { return nil }
        return PlaybackStarter.imageData(for: selectedReleaseCover)
    }

    func beginCarPlaySession() -> UUID {
        let session = UUID()
        carPlayRoute.session = session
        playbackController.setExternalOutputDisplayName(nil)
        return session
    }

    func endCarPlaySession(_ session: UUID) {
        guard carPlayRoute.session == session else { return }
        carPlayRoute.session = nil
        playbackController.setExternalOutputDisplayName(rendererBrowser.selectedRendererDisplayName)
    }

    /// The routing engine stops the active route even after the selection is cleared.
    func prepareCarPlaySystemAudio(for session: UUID) async {
        guard isCurrentCarPlaySession(session),
              rendererBrowser.hasSelectedRendererPreference else { return }
        rendererBrowser.selectSystemAudioForCarPlay()
        await playbackController.stop()
    }

    private func isCurrentCarPlaySession(_ session: UUID) -> Bool {
        !Task.isCancelled && carPlayRoute.session == session
    }

    func playCarPlayRelease(_ releaseID: String, in session: UUID) async -> Bool {
        await playbackStarter.playCarPlayRelease(releaseID) { isCurrentCarPlaySession(session) }
    }

    var showsNavigationLoadingIndicator: Bool {
        (isLoadingRelease && !isBackgroundReleaseLoad)
            || isLoadingArtistHeader
    }

    // MARK: - Release

    func selectRelease(_ row: SearchReleaseRow, activateImmediately: Bool = false) {
        libraryArtistResolutionTask?.cancel()
        let activationGeneration = deckSelectionGeneration
        releaseModel.select(row.id, onReady: activateImmediately ? nil : { [weak self] in
            guard let self, activationGeneration == deckSelectionGeneration else { return }
            activateReleaseCardIfNeeded()
        })
        if activateImmediately {
            withAnimation(AppStyle.animation) {
                deckSelection = DeckSelection(activeID: .release, activeSlotIndex: MusiCardID.release.slotIndex)
            }
        }
    }

    /// Recent-history mutation is deliberately a side effect of selecting
    /// the exact tapped Release, never a prerequisite for navigation.
    func selectRecentRelease(_ row: SearchReleaseRow) {
        selectRelease(row, activateImmediately: true)
        addRecentRelease(row)
    }

    func retryRelease() { releaseModel.retry() }

    private func activateReleaseCardIfNeeded() {
        guard deckSelection.activeID != .release else { return }
        withAnimation(AppStyle.animation) {
            deckSelection = DeckSelection<MusiCardID>(
                activeID: .release,
                activeSlotIndex: MusiCardID.release.slotIndex
            )
        }
    }

    // MARK: - Artist

    func selectArtist(_ row: SearchArtistRow) {
        libraryArtistResolutionTask?.cancel()
        if row.isLibraryCredit {
            let query = searchViewModel.searchQuery
            let generation = artistModel.artistSelectionGeneration
            let navigationGeneration = deckSelectionGeneration
            libraryArtistResolutionTask = Task { [weak self] in
                guard let self,
                      let artist = await libraryManager.artistForLibraryCredit(row),
                      !Task.isCancelled,
                      generation == artistModel.artistSelectionGeneration,
                      navigationGeneration == deckSelectionGeneration,
                      query == searchViewModel.searchQuery else { return }
                selectArtist(id: artist.id, name: artist.name, lifeSpan: nil)
            }
            return
        }
        selectArtist(
            id: row.id,
            name: row.name,
            lifeSpan: row.lifeSpan.nilIfEmpty
        )
    }

    func selectArtist(id: String) {
        selectArtist(id: id, name: nil, lifeSpan: nil)
    }

    private func selectArtist(
        id: String, name: String?, lifeSpan: String?,
        activateImmediately: Bool = true, priority: TaskPriority? = nil
    ) {
        libraryArtistResolutionTask?.cancel()
        artistModel.selectArtist(id: id, name: name, lifeSpan: lifeSpan, priority: priority) {
            if activateImmediately {
                withAnimation(AppStyle.animation) {
                    deckSelection = DeckSelection(activeID: .artist, activeSlotIndex: MusiCardID.artist.slotIndex)
                }
            }
        }
    }

    nonisolated static func unambiguousArtist(
        in release: MBRelease
    ) -> MBArtist? {
        guard let credits = release.artistCredit, !credits.isEmpty else {
            return nil
        }
        let artists = credits.compactMap(\.artist).filter {
            !$0.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard artists.count == credits.count else { return nil }
        let artistsByID = Dictionary(
            artists.map { ($0.id.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        guard artistsByID.count == 1,
              let artist = artistsByID.values.first,
              artist.id.lowercased()
                != "89ad4ac3-39f7-470e-963a-56509c546377" else {
            return nil
        }
        return artist
    }

    func retryArtist() { artistModel.retryArtist() }
    func retryDiscography() { artistModel.retryDiscography() }
    func retryArtistWikipedia() { artistModel.retryArtistWikipedia() }

    nonisolated static func hasUsableArtistHeader(artist: MBArtistDetail?, name: String) -> Bool {
        ArtistModel.hasUsableArtistHeader(artist: artist, name: name)
    }

    func loadMoreReleaseGroupsIfNeeded(currentItem: MBReleaseGroupSummary? = nil) {
        artistModel.loadMoreReleaseGroupsIfNeeded(currentItem: currentItem)
    }

    func retryReleaseGroupPagination() { artistModel.retryReleaseGroupPagination() }

    // MARK: - Release group selection

    func selectReleaseGroup(_ group: MBReleaseGroupSummary) {
        let artistName = selectedArtist?.name ?? selectedArtistName
        guard !artistName.isEmpty else { return }

        searchViewModel.loadReleaseGroupResults(
            releaseGroupID: group.id,
            releaseTitle: group.title,
            artistName: artistName
        )

        deckSelection = DeckSelection<MusiCardID>(
            activeID: .search,
            activeSlotIndex: MusiCardID.search.slotIndex
        )
    }

    // MARK: - Recents

    func addRecentArtist(_ artist: SearchArtistRow) {
        recents.addRecentArtist(artist)
    }

    func addRecentRelease(_ release: SearchReleaseRow) {
        recents.addRecentRelease(release)
    }

    // MARK: - Shazam

    func startShazamSearch() {
        #if os(iOS)
        discovery.startShazamSearch(playbackController: playbackController) { [weak self] match in
            self?.searchViewModel.searchByRecognizedTrack(match)
        }
        #endif
    }

    // MARK: - Now Playing

#if os(iOS)
    func openNowPlayingVersions() {
        guard
            let match = discovery.nowPlayingMatch,
            let groupID = match.releaseGroupID
        else { return }

        searchViewModel.loadReleaseGroupResults(
            releaseGroupID: groupID,
            releaseTitle: match.releaseGroupTitle,
            artistName: match.artist
        )

        withAnimation(AppStyle.animation) {
            deckSelection = DeckSelection<MusiCardID>(
                activeID: .search,
                activeSlotIndex: MusiCardID.search.slotIndex
            )
        }
    }

#endif
}

private extension String {
    var nilIfEmpty: String? {
        let value = trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
