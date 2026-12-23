import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

@MainActor
@Observable
final class ReleaseModel {
    var selectedReleaseID: String?
    var selectedRelease: MBRelease?
    var selectedReleaseCover: PlatformImage?
    var borrowedStreamingLinks = BorrowedStreamingLinks()
    var isLoadingRelease: Bool = false
    var releaseError: Error?
    private var releaseSelectionGeneration: UInt64 = 0
    private(set) var releaseLoadTask: Task<Void, Never>?
    private(set) var releaseCoverTask: Task<Void, Never>?
    private(set) var streamingLinksTask: Task<Void, Never>?
    private var completedStreamingLinksGeneration: UInt64?
    private(set) var isBackgroundReleaseLoad = false
    private var isCardVisible = false

    private let libraryManager: LibraryManager
    private let playbackController: PlaybackController
    private let recentContentCache: RecentContentCache
    private let recents: RecentsStore
    private let releaseDetailLoader: @Sendable (String) async throws -> MBRelease
    private let releaseCoverLoader: @Sendable (String) async -> PlatformImage?
    private let streamingEditionsLoader:
        (String, Int, Int) async throws -> (releases: [MBReleaseSearchResult], hasMore: Bool)

    init(
        libraryManager: LibraryManager, playbackController: PlaybackController,
        recentContentCache: RecentContentCache, recents: RecentsStore,
        releaseDetailLoader: @escaping @Sendable (String) async throws -> MBRelease,
        releaseCoverLoader: @escaping @Sendable (String) async -> PlatformImage?,
        streamingEditionsLoader: @escaping (String, Int, Int) async throws -> (releases: [MBReleaseSearchResult], hasMore: Bool)
    ) {
        self.libraryManager = libraryManager
        self.playbackController = playbackController
        self.recentContentCache = recentContentCache
        self.recents = recents
        self.releaseDetailLoader = releaseDetailLoader
        self.releaseCoverLoader = releaseCoverLoader
        self.streamingEditionsLoader = streamingEditionsLoader
    }

    func setCardVisible(_ isVisible: Bool) {
        isCardVisible = isVisible
        if isVisible, let selectedRelease {
            startStreamingLinksLookup(for: selectedRelease, generation: releaseSelectionGeneration)
        } else {
            streamingLinksTask?.cancel()
            streamingLinksTask = nil
        }
    }

    func select(_ id: String, onReady: (() -> Void)? = nil) {
        startLoad(id: id, onReady: onReady)
    }

    func retry() {
        guard let selectedReleaseID else { return }
        startLoad(id: selectedReleaseID)
    }

    func preload(from queue: ReleasePlaybackQueue) async -> MBRelease? {
        guard queue.items.indices.contains(queue.selectedIndex) else { return nil }
        let track = queue.items[queue.selectedIndex].track
        guard let id = track.releaseID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !id.isEmpty, selectedReleaseID == nil || selectedReleaseID == id else { return nil }

        if selectedRelease?.id != id {
            startLoad(id: id, forPlayback: true, coverData: track.artworkData)
            let generation = releaseSelectionGeneration
            await releaseLoadTask?.value
            guard generation == releaseSelectionGeneration, selectedReleaseID == id else { return nil }
            isBackgroundReleaseLoad = false
        }

        guard selectedRelease?.id == id else { return nil }
        return selectedRelease
    }

    private func startLoad(
        id: String, forPlayback: Bool = false, coverData: Data? = nil, onReady: (() -> Void)? = nil
    ) {
        releaseLoadTask?.cancel()
        releaseCoverTask?.cancel()
        streamingLinksTask?.cancel()
        streamingLinksTask = nil
        borrowedStreamingLinks = BorrowedStreamingLinks()
        releaseSelectionGeneration &+= 1
        let generation = releaseSelectionGeneration

        if forPlayback {
            selectedReleaseCover = coverData.flatMap(PlatformImage.init(data:))
        } else if selectedReleaseID != id {
            selectedReleaseCover = nil
        }
        selectedReleaseID = id
        selectedRelease = nil
        isBackgroundReleaseLoad = forPlayback
        isLoadingRelease = true
        releaseError = nil

        releaseLoadTask = Task(priority: forPlayback ? .utility : nil) { [weak self] in
            await self?.loadReleaseAndCover(id: id, generation: generation, onReady: onReady)
        }
    }

    private func loadReleaseAndCover(
        id: String,
        generation: UInt64,
        onReady: (() -> Void)?
    ) async {
        let cached = await recentContentCache.release(for: id)
        guard !Task.isCancelled,
              generation == releaseSelectionGeneration,
              selectedReleaseID == id else { return }
        if let cached {
            selectedRelease = cached.release
            startStreamingLinksLookup(for: cached.release, generation: generation)
            if selectedReleaseCover == nil {
                selectedReleaseCover = cached.coverData.flatMap(PlatformImage.init(data:))
            }
            isLoadingRelease = false
            releaseError = nil
            recents.updateReleaseMetadata(from: cached.release)
            onReady?()
        }

        // Fetch in parallel, then apply the cover after metadata and its snapshot.
        let metadataTask = releaseLoadTask
        releaseCoverTask = Task { [weak self, releaseCoverLoader] in
            guard let cover = await releaseCoverLoader(id) else { return }
            await metadataTask?.value
            guard let self, !Task.isCancelled,
                  generation == self.releaseSelectionGeneration,
                  let release = self.selectedRelease, release.id == id else { return }

            self.selectedReleaseCover = cover
            guard let data = PlaybackStarter.imageData(for: cover) else { return }
            self.playbackController.updateArtwork(data, forReleaseID: id)
            await self.saveRecentReleaseSnapshot(release, coverData: data)
        }

        do {
            let release = try await releaseDetailLoader(id)

            guard generation == releaseSelectionGeneration,
                  selectedReleaseID == id else {
                return
            }

            let lookupIsStillValid = selectedRelease?.releaseGroup?.id == release.releaseGroup?.id
                && selectedRelease?.isDigitalMedia == release.isDigitalMedia
            if !lookupIsStillValid {
                streamingLinksTask?.cancel()
                streamingLinksTask = nil
                completedStreamingLinksGeneration = nil
                borrowedStreamingLinks = BorrowedStreamingLinks()
            }
            selectedRelease = release
            startStreamingLinksLookup(for: release, generation: generation)
            if let group = release.releaseGroup {
                libraryManager.rememberReleaseGroup(id: group.id, releaseIDs: [release.id])
            }
            isLoadingRelease = false
            releaseError = nil
            recents.updateReleaseMetadata(from: release)

            onReady?()

            if recents.recentReleases.contains(where: { $0.id == id }) {
                await saveRecentReleaseSnapshot(release, coverData: PlaybackStarter.imageData(for: selectedReleaseCover))
            }
        } catch is CancellationError {
            return
        } catch {
            guard generation == releaseSelectionGeneration,
                  selectedReleaseID == id else {
                return
            }

            isLoadingRelease = false
            if selectedRelease?.id == id {
                releaseError = nil
            } else {
                selectedRelease = nil
                selectedReleaseCover = nil
                releaseError = error
            }
        }
    }

    private func saveRecentReleaseSnapshot(_ release: MBRelease, coverData: Data?) async {
        guard recents.recentReleases.contains(where: { $0.id == release.id }) else { return }
        await recentContentCache.save(
            RecentReleaseSnapshot(savedAt: Date(), release: release, coverData: coverData),
            for: release.id
        )
    }

    private func startStreamingLinksLookup(for release: MBRelease, generation: UInt64) {
        guard isCardVisible, streamingLinksTask == nil,
              completedStreamingLinksGeneration != generation,
              !release.isDigitalMedia, let groupID = release.releaseGroup?.id else { return }

        streamingLinksTask = Task {
            var candidates: [String: MBReleaseSearchResult] = [:]
            var offset = 0
            do {
                while true {
                    try Task.checkCancellation()
                    let page = try await streamingEditionsLoader(groupID, 100, offset)
                    for candidate in page.releases where candidate.id != release.id &&
                        candidate.media?.contains(where: { $0.format == "Digital Media" }) == true {
                        candidates[candidate.id] = candidate
                    }
                    guard page.hasMore, !page.releases.isEmpty else { break }
                    offset += page.releases.count
                }

                let newest = candidates.values.sorted { left, right in
                    let leftDate = left.date ?? ""
                    let rightDate = right.date ?? ""
                    if leftDate != rightDate { return leftDate > rightDate }
                    return left.id < right.id
                }
                var links = BorrowedStreamingLinks()
                for candidate in newest.prefix(5) {
                    try Task.checkCancellation()
                    let detail: MBRelease
                    do {
                        detail = try await releaseDetailLoader(candidate.id)
                    } catch is CancellationError {
                        return
                    } catch {
                        continue
                    }
                    guard detail.isDigitalMedia, detail.releaseGroup?.id == groupID else { continue }
                    guard !Task.isCancelled, generation == releaseSelectionGeneration,
                          selectedReleaseID == release.id else { return }

                    links.consider(detail)
                    borrowedStreamingLinks = links
                    if links.appleMusic != nil && links.spotify != nil &&
                        links.tidal != nil && links.qobuz != nil { break }
                }
            } catch is CancellationError {
                return
            } catch {
                // The release's own links remain usable if related editions cannot load.
            }
            guard !Task.isCancelled, generation == releaseSelectionGeneration else { return }
            completedStreamingLinksGeneration = generation
            streamingLinksTask = nil
        }
    }
}
