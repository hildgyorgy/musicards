//
//  DeckBackgroundView.swift
//  MusiCards
//
//  Created by Hild György on 2026. 04. 14..
//

import SwiftUI
import UniformTypeIdentifiers

struct DeckBackgroundView: View {

    @ObservedObject var localLibrary: LocalLibraryStore
    @ObservedObject var libraryManager: LibraryManager
    @ObservedObject var navidromeConnection: NavidromeConnectionStore
    let playbackController: PlaybackController
    @ObservedObject var rendererBrowser: UPnPRendererBrowser
    @Binding var activeLibrarySource: LibrarySource?
    let onSelectMusicFolder: ((URL) -> Void)?
    let onCreateOrUpdateLibraryIndex: ((URL) -> Void)?
    let onDisconnectLibrary: (() -> Void)?
    let onShowAbout: (() -> Void)?
    let onShowLibraryConnection: (() -> Void)?
    let showsExplorePrompt: Bool

    @Environment(\.colorScheme) private var colorScheme
    #if os(iOS)
    @Environment(\.compactDeckLayout) private var compactDeckLayout
    @Environment(\.usesSideSignalMeter) private var usesSideSignalMeter
    #endif
    @State private var isShowingAbout = false
    @State private var isHoveringLogo = false
    @State private var isFolderImporterPresented = false
    @State private var isLibraryActionsPresented = false
    #if os(macOS)
    @State private var isIndexReportPresented = false
    #endif
    @State private var folderImportAction: FolderImportAction?

    init(
        localLibrary: LocalLibraryStore,
        libraryManager: LibraryManager,
        navidromeConnection: NavidromeConnectionStore,
        playbackController: PlaybackController,
        rendererBrowser: UPnPRendererBrowser,
        activeLibrarySource: Binding<LibrarySource?>,
        onSelectMusicFolder: ((URL) -> Void)? = nil,
        onCreateOrUpdateLibraryIndex: ((URL) -> Void)? = nil,
        onDisconnectLibrary: (() -> Void)? = nil,
        onShowAbout: (() -> Void)? = nil,
        onShowLibraryConnection: (() -> Void)? = nil,
        showsExplorePrompt: Bool = true
    ) {
        self.localLibrary = localLibrary
        self.libraryManager = libraryManager
        self.navidromeConnection = navidromeConnection
        self.playbackController = playbackController
        self.rendererBrowser = rendererBrowser
        self._activeLibrarySource = activeLibrarySource
        self.onSelectMusicFolder = onSelectMusicFolder
        self.onCreateOrUpdateLibraryIndex = onCreateOrUpdateLibraryIndex
        self.onDisconnectLibrary = onDisconnectLibrary
        self.onShowAbout = onShowAbout
        self.onShowLibraryConnection = onShowLibraryConnection
        self.showsExplorePrompt = showsExplorePrompt
    }

    var body: some View {
        GeometryReader { proxy in
            #if os(iOS)
            iosHome(
                verticalDeckInset: DeckStyle.verticalDeckInset(
                    viewportSize: proxy.size
                )
            )
            #else
            macHome
            #endif
        }
    }

    #if os(macOS)
    private var macHome: some View {
        VStack(spacing: 0) {
            VStack(spacing: 14) {
                Text("MusiCards")
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(.primary)

                Image("mb_logo")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 52, height: 52)
                    .foregroundStyle(isHoveringLogo ? Color.blue : .primary)
                    .scaleEffect(isHoveringLogo ? 1.05 : 1)
                    .shadow(
                        color: isHoveringLogo
                            ? Color.primary.opacity(0.12)
                            : .clear,
                        radius: 5,
                        y: 5
                    )
                    .padding(.top, 6)
                    .padding(.bottom, 2)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if let onShowAbout {
                            onShowAbout()
                        } else {
                            isShowingAbout = true
                        }
                    }
                    .onHover { isHoveringLogo = $0 }
                    .animation(
                        .spring(response: 0.22, dampingFraction: 0.72),
                        value: isHoveringLogo
                    )

                VStack(spacing: 12) {
                    homeSectionLabel("PLAYBACK SETUP")
                    connectionButton
                    activeLibraryPrompt
                    outputStatus

                    if onCreateOrUpdateLibraryIndex != nil {
                        Button {
                            beginFolderImport(.createOrUpdateIndex)
                        } label: {
                            Text("Create / update library index")
                                .font(.callout)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.blue)
                        .disabled(localLibrary.isScanning)
                        .accessibilityHint("Select a music folder to create or update library.json")
                        .padding(.top, 4)

                        if let summary = localLibrary.indexGenerationSummary, summary.skippedFileCount > 0 {
                            Button("View skipped audio files (\(summary.skippedFileCount))") {
                                isIndexReportPresented = true
                            }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(.blue)
                        }

                        if localLibrary.isScanning,
                           libraryManager.source != .local {
                            ProgressView(
                                localLibrary.statusMessage
                                    ?? "Preparing music library…"
                            )
                            .font(.caption)
                        }
                    }

                    if let report = compatibilityReport {
                        Text(report).homeStatusStyle()
                            .multilineTextAlignment(.center)
                            .padding(.top, 22)
                    }

                    if let message = connectionMessage {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                            .padding(.top, 6)
                    }
                }
            }
            .padding(.top, 16)

            Spacer(minLength: 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $isIndexReportPresented) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Skipped audio files")
                    .font(.headline)
                if let summary = localLibrary.indexGenerationSummary {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            skippedIndexFiles(summary.unreadableFilePaths, heading: "Unreadable audio metadata")
                            skippedIndexFiles(summary.missingReleaseMBIDFilePaths, heading: "Missing Release MBID")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Button("Done") { isIndexReportPresented = false }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(20)
            .frame(width: 440, height: 300)
        }
        .fileImporter(
            isPresented: $isFolderImporterPresented,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false,
            onCompletion: handleFolderImport
        )
    }

    @ViewBuilder
    private func skippedIndexFiles(_ paths: [String], heading: String) -> some View {
        if !paths.isEmpty {
            Text(heading).font(.subheadline.weight(.semibold))
            ForEach(paths, id: \.self) { path in
                Text(path)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
            }
        }
    }
    #endif

    @ViewBuilder
    private var activeLibraryPrompt: some View {
        if isLibraryConnected {
            Text(libraryManager.source == .navidrome ? "NAVIDROME MUSIC LIBRARY" : "LOCAL MUSIC LIBRARY")
                .homeStatusStyle()
        } else {
            Text("YOUR MUSIC LIBRARY").homeStatusStyle()
        }
    }

    #if os(iOS)
    // Give the tablet/Duo home the same breathing room in both orientations.
    private var usesSpaciousHomeLayout: Bool {
        !showsExplorePrompt || usesSideSignalMeter
    }

    // Side-rail phones use the Duo layout. iPad also has a side meter,
    // so keep this adjustment restricted to the phone form factor.
    private var usesDuoHomeLayout: Bool {
        usesSideSignalMeter && UIDevice.current.userInterfaceIdiom == .phone
    }

    private func iosHome(verticalDeckInset: CGFloat) -> some View {
        VStack(spacing: 0) {
            VStack(spacing: usesSpaciousHomeLayout ? 24 : (compactDeckLayout ? 8 : 16)) {
                Text("MusiCards")
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(.primary)

                Image("mb_logo")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 52, height: 52)
                    .foregroundStyle(.primary)
                    .padding(.top, compactDeckLayout ? 0 : 10)
                    .padding(.bottom, compactDeckLayout ? 0 : 4)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        isShowingAbout = true
                    }

                VStack(spacing: usesSpaciousHomeLayout ? 16 : (compactDeckLayout ? 8 : 14)) {
                    homeSectionLabel("PLAYBACK SETUP")

                    Button {
                        isLibraryActionsPresented = true
                    } label: {
                        Text(connectionButtonTitle)
                            .font(.footnote.weight(.semibold))
                            .tracking(4)
                            .foregroundStyle(
                                colorScheme == .dark ? Color.black : .white
                            )
                            .padding(.horizontal, 30)
                            .frame(height: 32)
                            .background {
                                Capsule(style: .continuous)
                                    .fill(Color.primary)
                                    .shadow(
                                        color: .black.opacity(0.22),
                                        radius: 8,
                                        y: 4
                                    )
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(connectionAccessibilityLabel)

                    activeLibraryPrompt
                    outputStatus

                    if let report = compatibilityReport {
                        Text(report).homeStatusStyle()
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: usesDuoHomeLayout)
                            .layoutPriority(usesDuoHomeLayout ? 1 : 0)
                            .padding(.top, usesDuoHomeLayout ? 8 : (usesSpaciousHomeLayout ? 32 : (compactDeckLayout ? 12 : 28)))
                    }

                    if let message = connectionMessage {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 36)
                            .padding(.top, 8)
                    }
                }
            }
            .padding(.top, usesDuoHomeLayout ? 32 : (compactDeckLayout ? 52 : 100))

            Spacer(minLength: 24)

            if showsExplorePrompt && !usesDuoHomeLayout {
                homeSectionLabel("TO EXPLORE:")
                    .padding(
                        .bottom,
                        explorePromptBottomInset + verticalDeckInset
                    )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $isShowingAbout) {
            AboutView()
        }
        .sheet(isPresented: $isLibraryActionsPresented) {
            libraryConnectionView
        }
        .fileImporter(
            isPresented: $isFolderImporterPresented,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in handleFolderImport(result) }
    }

    #endif

    private func homeSectionLabel(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.medium))
            .tracking(2)
            .foregroundStyle(.primary)
    }

    private var outputStatus: some View {
        PlaybackOutputStatusView(
            controller: playbackController,
            rendererBrowser: rendererBrowser,
            navidromeConnection: navidromeConnection,
            activeLibrarySource: activeLibrarySource
        )
    }

    private var connectionButton: some View {
        Button {
            #if os(macOS)
            if let onShowLibraryConnection {
                onShowLibraryConnection()
            }
            #else
            isLibraryActionsPresented = true
            #endif
        } label: {
            Text(connectionButtonTitle)
                .font(.footnote.weight(.semibold))
                .tracking(4)
                .foregroundStyle(
                    colorScheme == .dark ? Color.black : .white
                )
                .padding(.horizontal, 30)
                .frame(height: 28)
                .background {
                    Capsule(style: .continuous)
                        .fill(Color.primary)
                        .shadow(
                            color: .black.opacity(0.22),
                            radius: 8,
                            y: 4
                        )
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(connectionAccessibilityLabel)
    }

    private var isLibraryConnected: Bool {
        switch libraryManager.source {
        case .local:
            localLibrary.summary.folderCount > 0
                && localLibrary.connectionErrorMessage == nil
        case .navidrome:
            navidromeConnection.isConfigured
        }
    }

    private var connectionButtonTitle: String {
        if isActiveLibraryLoading { return "CONNECTING" }
        return "SOURCE"
    }

    private var connectionAccessibilityLabel: String {
        isLibraryConnected
            ? "Connected music library. Select another library"
            : "Connect your music library"
    }

    private var compatibilityReport: String? {
        guard isLibraryConnected, !isActiveLibraryLoading else { return nil }
        if libraryManager.source == .navidrome,
           libraryManager.catalogState != .ready {
            return nil
        }
        let summary = libraryManager.catalogSummary
        if let total = summary.totalAlbumCount {
            return "\(summary.identifiedAlbumCount) / \(total) ALBUMS\nIDENTIFIED AS PLAYABLE"
        }
        return "\(summary.identifiedAlbumCount) ALBUMS\nIDENTIFIED AS PLAYABLE"
    }

    private var connectionMessage: String? {
        switch libraryManager.source {
        case .local:
            if let error = localLibrary.connectionErrorMessage {
                return error.uppercased()
            }
            guard localLibrary.isScanning else { return nil }
            return localLibrary.statusMessage?.uppercased()
        case .navidrome:
            if case .failed(let message) = libraryManager.catalogState {
                return message.uppercased()
            }
            if libraryManager.catalogState == .loading {
                return "LOADING NAVIDROME CATALOG…"
            }
            return navidromeConnection.errorMessage?.uppercased()
        }
    }

    private var isActiveLibraryLoading: Bool {
        switch libraryManager.source {
        case .local:
            localLibrary.isScanning
        case .navidrome:
            navidromeConnection.isConnecting
                || libraryManager.catalogState == .loading
        }
    }

    private func handleFolderImport(
        _ result: Result<[URL], Error>
    ) {
        defer { folderImportAction = nil }
        guard case .success(let urls) = result,
              let url = urls.first else {
            return
        }
        switch folderImportAction {
        case .connectExisting:
            onSelectMusicFolder?(url)
        case .createOrUpdateIndex:
            onCreateOrUpdateLibraryIndex?(url)
        case nil:
            break
        }

        #if os(iOS)
        Task { @MainActor in
            await Task.yield()
            isLibraryActionsPresented = true
        }
        #endif
    }

    private func beginFolderImport(_ action: FolderImportAction) {
        folderImportAction = action
        isLibraryActionsPresented = false
        Task { @MainActor in
            await Task.yield()
            isFolderImporterPresented = true
        }
    }

    #if os(iOS)
    private var libraryConnectionView: some View {
        LibraryConnectionView(
            localLibrary: localLibrary,
            navidromeConnection: navidromeConnection,
            activeLibrarySource: $activeLibrarySource,
            onConnectExisting: {
                beginFolderImport(.connectExisting)
            },
            onDisconnect: {
                onDisconnectLibrary?()
            }
        )
    }

    private var explorePromptBottomInset: CGFloat {
        let collapsedCardPeeks = CGFloat(MusiCardID.allCases.count - 2)
            * DeckStyle.peek
        return DeckStyle.cardBottomInset
            + DeckStyle.collapsedPlayerHeight
            + collapsedCardPeeks
            + 24
    }
    #endif
}

private struct PlaybackOutputStatusView: View {
    @ObservedObject var controller: PlaybackController
    @ObservedObject var rendererBrowser: UPnPRendererBrowser
    @ObservedObject var navidromeConnection: NavidromeConnectionStore
    let activeLibrarySource: LibrarySource?
    @Environment(\.colorScheme) private var colorScheme
    @State private var isShowingOutputPicker = false

    var body: some View {
        Button {
            isShowingOutputPicker = true
        } label: {
            statusContent
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $isShowingOutputPicker) {
            RendererDiscoveryView(
                browser: rendererBrowser,
                controller: controller,
                navidromeConnection: navidromeConnection,
                activeLibrarySource: activeLibrarySource
            )
        }
    }

    private var statusContent: some View {
        VStack(spacing: 10) {
            Text("OUTPUT")
                .font(.footnote.weight(.semibold))
                .tracking(4)
                .foregroundStyle(
                    colorScheme == .dark ? Color.black : .white
                )
                .padding(.horizontal, 30)
                .frame(height: pillHeight)
                .background {
                    Capsule(style: .continuous)
                        .fill(Color.primary)
                        .shadow(
                            color: .black.opacity(0.22),
                            radius: 8,
                            y: 4
                        )
                }

            Text(outputDisplayName)
                .homeStatusStyle()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(.top, 12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "Current output: \(outputDisplayName)"
        )
    }

    private var outputDisplayName: String {
        rendererBrowser.selectedRendererDisplayName
            ?? controller.outputRoute.displayName
    }

    private var pillHeight: CGFloat {
        #if os(iOS)
        32
        #else
        28
        #endif
    }
}

private extension Text {
    func homeStatusStyle() -> some View {
        font(.system(.footnote, design: .monospaced))
            .tracking(2)
            .foregroundStyle(.primary)
    }
}

private enum FolderImportAction {
    case connectExisting
    case createOrUpdateIndex
}
