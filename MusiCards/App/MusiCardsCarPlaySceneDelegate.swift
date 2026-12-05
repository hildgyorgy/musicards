#if os(iOS)
import CarPlay
import Combine
import UIKit

/// A compact album browser for the active, indexed source. Playback and Now
/// Playing remain owned by the shared app model and system media commands.
@MainActor
final class MusiCardsCarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private let appModel = SharedMusiCardsModel.instance
    private var interfaceController: CPInterfaceController?
    private var albumTemplate: CPListTemplate?
    private var albums: [LibraryCatalogRelease] = []
    private var page = 0
    private var generation: UInt64 = 0
    private var refreshTask: Task<Void, Never>?
    private var connectionTask: Task<Void, Never>?
    private var playbackTask: Task<Void, Never>?
    private var session: UUID?
    private var coverTasks: [Task<Void, Never>] = []
    private var catalogObservation: AnyCancellable?
    private var sourceObservation: AnyCancellable?

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        self.interfaceController = interfaceController
        playbackTask?.cancel()
        let session = appModel.beginCarPlaySession()
        self.session = session
        let template = CPListTemplate(title: "Albums", sections: [
            CPListSection(items: [CPListItem(text: "Loading library…", detailText: nil)])
        ])
        albumTemplate = template
        interfaceController.setRootTemplate(template, animated: false, completion: nil)

        connectionTask?.cancel()
        connectionTask = Task { [weak self, appModel] in
            await appModel.prepareCarPlaySystemAudio(for: session)
            guard !Task.isCancelled, let self, self.session == session else { return }
            self.observeCatalog()
            self.scheduleRefresh()
        }
    }

    private func observeCatalog() {
        catalogObservation = appModel.libraryManager.objectWillChange.sink { [weak self] in
            Task { @MainActor [weak self] in
                await Task.yield()
                self?.scheduleRefresh()
            }
        }
        sourceObservation = appModel.$activeLibrarySource.dropFirst().sink { [weak self] _ in
            Task { @MainActor [weak self] in self?.scheduleRefresh() }
        }
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        guard self.interfaceController === interfaceController, let session else { return }
        generation &+= 1
        playbackTask?.cancel()
        playbackTask = nil
        appModel.endCarPlaySession(session)
        self.session = nil
        connectionTask?.cancel()
        refreshTask?.cancel()
        coverTasks.forEach { $0.cancel() }
        coverTasks.removeAll()
        catalogObservation = nil
        sourceObservation = nil
        albumTemplate = nil
        self.interfaceController = nil
    }

    private func scheduleRefresh() {
        guard session != nil else { return }
        generation &+= 1
        let request = generation
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            guard let self else { return }
            let source = self.appModel.libraryManager.source
            let catalog = await self.appModel.carPlayAlbums()
            guard !Task.isCancelled, request == self.generation,
                  self.appModel.libraryManager.source == source else { return }
            self.albums = catalog.sorted {
                let artistOrder = $0.artistName.localizedStandardCompare($1.artistName)
                if artistOrder != .orderedSame { return artistOrder == .orderedAscending }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
            self.page = 0
            self.showPage()
        }
    }

    private func showPage() {
        guard let albumTemplate else { return }
        coverTasks.forEach { $0.cancel() }
        coverTasks.removeAll()
        // Reserve two rows for navigation. The limit can vary by vehicle.
        let pageSize = max(1, CPListTemplate.maximumItemCount - 2)
        let pageCount = max(1, (albums.count + pageSize - 1) / pageSize)
        page = min(max(page, 0), pageCount - 1)
        let start = page * pageSize
        let end = min(start + pageSize, albums.count)
        var rows: [CPListItem] = []
        if page > 0 {
            let previous = CPListItem(text: "Previous Albums", detailText: nil)
            previous.handler = { [weak self] _, completion in
                self?.page -= 1
                self?.showPage()
                completion()
            }
            rows.append(previous)
        }
        if start < end {
            for album in albums[start..<end] {
                let row = CPListItem(text: album.title, detailText: album.artistName)
                row.handler = { [weak self, session] _, completion in
                    completion()
                    guard let session, self?.session == session else { return }
                    self?.playAlbum(album.releaseID, in: session)
                }
                rows.append(row)
                let request = generation
                coverTasks.append(Task { [weak self, weak row] in
                    guard let image = await CoverArtCache.shared.image(for: album.releaseID),
                          !Task.isCancelled, let self,
                          request == self.generation else { return }
                    row?.setImage(Self.carPlayImage(from: image))
                })
            }
        } else {
            rows.append(CPListItem(text: "No playable albums", detailText: "Set up SOURCE on your iPhone"))
        }
        if page + 1 < pageCount {
            let next = CPListItem(text: "More Albums", detailText: nil)
            next.handler = { [weak self] _, completion in
                self?.page += 1
                self?.showPage()
                completion()
            }
            rows.append(next)
        }
        albumTemplate.updateSections([CPListSection(items: rows)])
    }

    private func playAlbum(_ releaseID: String, in session: UUID) {
        playbackTask?.cancel()
        playbackTask = Task { [weak self, appModel] in
            let played = await appModel.playCarPlayRelease(releaseID, in: session)
            guard !Task.isCancelled, let self, self.session == session else { return }
            guard played else {
                self.showPlaybackFailure()
                return
            }
            self.interfaceController?.pushTemplate(
                CPNowPlayingTemplate.shared, animated: true, completion: nil
            )
        }
    }

    private func showPlaybackFailure() {
        guard let interfaceController else { return }
        let dismiss = CPAlertAction(title: "OK", style: .default) { _ in
            interfaceController.dismissTemplate(animated: true, completion: nil)
        }
        let alert = CPAlertTemplate(
            titleVariants: ["Album unavailable. Check SOURCE on your iPhone."],
            actions: [dismiss]
        )
        interfaceController.presentTemplate(alert, animated: true, completion: nil)
    }

    private static func carPlayImage(from image: UIImage) -> UIImage {
        let size = CPListItem.maximumImageSize
        guard size.width > 0, size.height > 0 else { return image }
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }
}
#endif
