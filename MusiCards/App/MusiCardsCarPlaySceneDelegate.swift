#if os(iOS)
import CarPlay
import Combine
import UIKit

/// A compact album browser for the active, indexed source. Playback and Now
/// Playing remain owned by the shared app model and system media commands.
@MainActor
final class MusiCardsCarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate,
    CPInterfaceControllerDelegate, CPTabBarTemplateDelegate, CPSearchTemplateDelegate {
    private enum BrowseList {
        case albums, artists
        case artist(CarPlayLibraryCatalog.Artist)
        case search(String)
    }

    private final class ListPage {
        let list: BrowseList
        var index = 0
        var renderedRevision: UInt64?
        var coverTasks: [Task<Void, Never>] = []

        init(_ list: BrowseList) { self.list = list }

        isolated deinit { coverTasks.forEach { $0.cancel() } }
    }

    private struct Selection {
        let item: CarPlayLibraryCatalog.Item
        let session: UUID
        let scope: CatalogScope
    }

    private struct CatalogScope: Equatable {
        let source: LibrarySource
        let connectionRevision: Int?
    }

    private let appModel = SharedMusiCardsModel.instance
    private var interfaceController: CPInterfaceController?
    private var tabBar: CPTabBarTemplate?
    private var catalog = CarPlayLibraryCatalog()
    private var catalogScope: CatalogScope?
    private var catalogState: LibraryCatalogState = .unknown
    private var catalogRevision: UInt64 = 0
    private var catalogUpdateTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var connectionTask: Task<Void, Never>?
    private var playbackTask: Task<Void, Never>?
    private var session: UUID?
    private var searchCoverTasks: [Task<Void, Never>] = []
    private var catalogObservation: AnyCancellable?
    private var sourceObservation: AnyCancellable?
    private var activationObservation: AnyCancellable?

    private var activeScope: CatalogScope {
        let source = appModel.libraryManager.source
        return CatalogScope(
            source: source,
            connectionRevision: source == .navidrome ? appModel.navidromeConnection.catalogConnectionRevision : nil
        )
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        self.interfaceController = interfaceController
        playbackTask?.cancel()
        let session = appModel.beginCarPlaySession()
        self.session = session
        catalog = CarPlayLibraryCatalog()
        catalogScope = activeScope
        catalogState = .unknown
        catalogRevision &+= 1
        let albums = makeList(.albums, title: "Albums")
        let artists = makeList(.artists, title: "Artists")
        albums.tabImage = UIImage(systemName: "opticaldisc")
        artists.tabImage = UIImage(systemName: "person.2")
        let tabs = CPTabBarTemplate(templates: [albums, artists])
        tabs.delegate = self
        tabBar = tabs
        interfaceController.delegate = self
        interfaceController.setRootTemplate(tabs, animated: false, completion: nil)

        connectionTask?.cancel()
        connectionTask = Task { [weak self, appModel] in
            await appModel.prepareCarPlaySystemAudio(for: session)
            guard !Task.isCancelled, let self, self.session == session else { return }
            self.observeCatalog()
            self.updateCatalogSnapshot()
            self.requestCatalogRefresh()
        }
    }

    private func observeCatalog() {
        catalogObservation = appModel.libraryManager.objectWillChange.sink { [weak self] in
            self?.scheduleCatalogUpdate()
        }
        sourceObservation = appModel.$activeLibrarySource.dropFirst().sink { [weak self] source in
            guard let self, (source ?? .local) != self.appModel.libraryManager.source else { return }
            self.playbackTask?.cancel()
        }
        activationObservation = appModel.navidromeConnection.$connectionActivationRevision.dropFirst().sink { [weak self] _ in
            guard let self, self.appModel.libraryManager.source == .navidrome else { return }
            self.playbackTask?.cancel()
        }
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        guard self.interfaceController === interfaceController, let session else { return }
        playbackTask?.cancel()
        playbackTask = nil
        appModel.endCarPlaySession(session)
        self.session = nil
        connectionTask?.cancel()
        catalogUpdateTask?.cancel()
        catalogUpdateTask = nil
        refreshTask?.cancel()
        refreshTask = nil
        cancelSearchArtwork()
        catalog = CarPlayLibraryCatalog()
        catalogScope = nil
        catalogState = .unknown
        catalogObservation = nil
        sourceObservation = nil
        activationObservation = nil
        tabBar = nil
        interfaceController.delegate = nil
        self.interfaceController = nil
    }

    /// Provider notifications redraw the cached catalog. Fetching here would
    /// start another request each time a failed refresh publishes its result.
    private func scheduleCatalogUpdate() {
        guard let session, catalogUpdateTask == nil else { return }
        catalogUpdateTask = Task { [weak self] in
            guard !Task.isCancelled, let self, self.session == session else { return }
            self.catalogUpdateTask = nil
            self.updateCatalogSnapshot()
        }
    }

    private func requestCatalogRefresh() {
        guard let session, refreshTask == nil else { return }
        refreshTask = Task { [weak self, appModel] in
            guard !Task.isCancelled else { return }
            await appModel.libraryManager.refreshActiveCatalogIfNeeded()
            guard !Task.isCancelled, let self, self.session == session else { return }
            self.refreshTask = nil
            self.updateCatalogSnapshot()
        }
    }

    private func updateCatalogSnapshot() {
        let scope = activeScope
        let scopeChanged = catalogScope != scope
        if scopeChanged {
            catalogScope = scope
            refreshTask?.cancel()
            refreshTask = nil
            cancelSearchArtwork()
            if interfaceController?.topTemplate is CPSearchTemplate {
                interfaceController?.popTemplate(animated: true, completion: nil)
            }
        }
        let manager = appModel.libraryManager
        let updated = CarPlayLibraryCatalog(manager.searchCatalog(query: .all, limit: .max))
        let state = manager.catalogState
        guard scopeChanged || updated != catalog || state != catalogState else { return }
        catalog = updated
        catalogState = state
        catalogRevision &+= 1
        let top = interfaceController?.topTemplate
        if let list = top as? CPListTemplate {
            render(list)
        } else if top == nil || top === tabBar,
                  let selected = tabBar?.selectedTemplate as? CPListTemplate {
            render(selected)
        }
    }

    func templateWillAppear(_ template: CPTemplate, animated: Bool) {
        if let list = template as? CPListTemplate { render(list) }
    }

    func tabBarTemplate(_ tabBarTemplate: CPTabBarTemplate, didSelect selectedTemplate: CPTemplate) {
        if let list = selectedTemplate as? CPListTemplate { render(list) }
    }

    private func makeList(_ content: BrowseList, title: String) -> CPListTemplate {
        let template = CPListTemplate(title: title, sections: [
            CPListSection(items: [CPListItem(text: "Loading library…", detailText: nil)])
        ])
        template.userInfo = ListPage(content)
        render(template)
        return template
    }

    private func render(_ template: CPListTemplate) {
        guard let session, let catalogScope, let page = template.userInfo as? ListPage,
              page.renderedRevision != catalogRevision else { return }
        page.renderedRevision = catalogRevision
        page.coverTasks.forEach { $0.cancel() }
        page.coverTasks.removeAll()

        let items: [CarPlayLibraryCatalog.Item]
        let emptyText: String
        var rows: [CPListItem] = []
        switch page.list {
        case .albums:
            items = catalog.albums.map(CarPlayLibraryCatalog.Item.album)
            emptyText = "No playable albums"
            if #available(iOS 27.0, *) { rows.append(searchRow(in: session)) }
        case .artists:
            items = catalog.artists.map(CarPlayLibraryCatalog.Item.artist)
            emptyText = "No artists in this library"
            if #available(iOS 27.0, *) { rows.append(searchRow(in: session)) }
        case .artist(let artist):
            items = catalog.albums(for: artist).map(CarPlayLibraryCatalog.Item.album)
            emptyText = "No playable albums for this artist"
        case .search(let query):
            items = catalog.search(query)
            emptyText = "No matching albums or artists"
        }

        // Reserve room for Search and the paging controls within the vehicle's list limit.
        let pageSize = min(24, max(1, CPListTemplate.maximumItemCount - rows.count - 2))
        let lastPage = max(0, items.count - 1) / pageSize
        page.index = min(max(page.index, 0), lastPage)
        let start = page.index * pageSize
        if page.index > 0 { rows.append(pageButton("Previous", offset: -1, in: template)) }
        for item in items.dropFirst(start).prefix(pageSize) {
            let selection = Selection(item: item, session: session, scope: catalogScope)
            let row = makeRow(selection, coverTasks: &page.coverTasks)
            row.handler = { [weak self] _, completion in
                completion()
                self?.select(selection)
            }
            rows.append(row)
        }
        if items.isEmpty {
            if catalogScope.source == .navidrome, !appModel.navidromeConnection.isConfigured {
                rows.append(CPListItem(text: "No Navidrome library connected", detailText: nil))
            } else {
                appendCatalogStatus(to: &rows, emptyText: emptyText, session: session)
            }
        }
        if page.index < lastPage { rows.append(pageButton("More", offset: 1, in: template)) }
        template.updateSections([CPListSection(items: rows)])
    }

    private func appendCatalogStatus(to rows: inout [CPListItem], emptyText: String, session: UUID) {
        switch catalogState {
        case .failed:
            rows.append(CPListItem(text: "Library unavailable", detailText: nil))
            let retry = CPListItem(text: "Retry", detailText: nil)
            retry.handler = { [weak self] _, completion in
                completion()
                guard let self, self.session == session else { return }
                self.requestCatalogRefresh()
            }
            rows.append(retry)
        case .unknown, .loading:
            rows.append(CPListItem(text: "Loading library…", detailText: nil))
        case .ready:
            rows.append(CPListItem(text: emptyText, detailText: nil))
        }
    }

    private func pageButton(_ title: String, offset: Int, in template: CPListTemplate) -> CPListItem {
        let button = CPListItem(text: title, detailText: nil)
        button.handler = { [weak self, weak template, session, catalogRevision] _, completion in
            completion()
            guard let self, self.session == session, self.catalogRevision == catalogRevision,
                  let template, let page = template.userInfo as? ListPage else { return }
            page.index += offset
            page.renderedRevision = nil
            self.render(template)
        }
        return button
    }

    private func makeRow(_ selection: Selection, coverTasks: inout [Task<Void, Never>]) -> CPListItem {
        switch selection.item {
        case .artist(let artist):
            let count = artist.albumCount == 1 ? "1 album" : "\(artist.albumCount) albums"
            let row = CPListItem(text: artist.name, detailText: count)
            row.accessoryType = .disclosureIndicator
            return row
        case .album(let album):
            let year = album.date.map { String($0.prefix(4)) }
            let subtitle = [album.artistName, year, album.format, album.country]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            let row = CPListItem(text: album.title, detailText: subtitle)
            coverTasks.append(Task { [weak self, weak row] in
                guard !Task.isCancelled, row != nil,
                      let image = await CoverArtCache.shared.image(for: album.releaseID),
                      !Task.isCancelled, self?.session == selection.session,
                      self?.activeScope == selection.scope else { return }
                row?.setImage(Self.carPlayImage(from: image))
            })
            return row
        }
    }

    private func select(_ selection: Selection) {
        guard session == selection.session, selection.scope == activeScope else { return }
        switch selection.item {
        case .artist(let artist):
            guard !catalog.albums(for: artist).isEmpty else { return }
            let template = makeList(.artist(artist), title: artist.name)
            interfaceController?.pushTemplate(template, animated: true, completion: nil)
        case .album(let album):
            playAlbum(album.releaseID, in: selection.session)
        }
    }

    @available(iOS 27.0, *)
    private func searchRow(in session: UUID) -> CPListItem {
        // The tab strip and system MiniPlayer can occupy the entire navigation bar.
        let row = CPListItem(text: "Search", detailText: nil, image: UIImage(systemName: "magnifyingglass"))
        row.accessoryType = .disclosureIndicator
        row.handler = { [weak self] _, completion in
            completion()
            guard let self, self.session == session else { return }
            self.openSearch()
        }
        return row
    }

    @available(iOS 27.0, *)
    private func openSearch() {
        guard let interfaceController, !(interfaceController.topTemplate is CPSearchTemplate) else { return }
        let template = CPSearchTemplate()
        template.delegate = self
        interfaceController.pushTemplate(template, animated: true, completion: nil)
    }

    func searchTemplate(
        _ searchTemplate: CPSearchTemplate,
        updatedSearchText searchText: String,
        completionHandler: @escaping ([CPListItem]) -> Void
    ) {
        cancelSearchArtwork()
        searchTemplate.userInfo = searchText
        guard let session, let catalogScope, catalogScope == activeScope else {
            completionHandler([])
            return
        }
        let limit = min(12, CPListTemplate.maximumItemCount)
        var coverTasks: [Task<Void, Never>] = []
        let rows = catalog.search(searchText, limit: limit).map { item in
            let selection = Selection(item: item, session: session, scope: catalogScope)
            let row = makeRow(selection, coverTasks: &coverTasks)
            row.userInfo = selection
            return row
        }
        searchCoverTasks = coverTasks
        completionHandler(rows)
    }

    func searchTemplate(
        _ searchTemplate: CPSearchTemplate,
        selectedResult item: CPListItem,
        completionHandler: @escaping () -> Void
    ) {
        completionHandler()
        if let selection = item.userInfo as? Selection { select(selection) }
    }

    func searchTemplateSearchButtonPressed(_ searchTemplate: CPSearchTemplate) {
        guard let query = searchTemplate.userInfo as? String,
              !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let results = makeList(.search(query), title: "Search Results")
        interfaceController?.pushTemplate(results, animated: true, completion: nil)
    }

    private func cancelSearchArtwork() {
        searchCoverTasks.forEach { $0.cancel() }
        searchCoverTasks.removeAll()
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
            titleVariants: ["Album unavailable. Internet access is required to load album details."],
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
