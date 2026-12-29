import Foundation
import ImageIO
import SwiftUI

@main
struct MusiCardsWatchApp: App {
    @State private var playback = WatchPlaybackModel()

    var body: some Scene {
        WindowGroup {
            WatchPlayerView(playback: playback)
        }
    }
}

private struct WatchPlayerView: View {
    let playback: WatchPlaybackModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showsTrackDetails = false

    private var hasArtwork: Bool { playback.snapshot?.track?.artworkThumbnail != nil }

    var body: some View {
        GeometryReader { viewport in
            ZStack {
                playerScroll(coverSize: min(88, max(64, viewport.size.width - 100)))
                    .opacity(showsTrackDetails ? 0 : 1)
                    .allowsHitTesting(!showsTrackDetails)
                    .accessibilityHidden(showsTrackDetails)

                if showsTrackDetails {
                    WatchTrackDetailsView(playback: playback, topInset: viewport.safeAreaInsets.top) {
                        showsTrackDetails = false
                    }
                }
            }
            .ignoresSafeArea(.container, edges: showsTrackDetails ? .top : [])
        }
        .task(id: scenePhase) {
            if scenePhase == .active { await playback.refresh() }
        }
    }

    private func playerScroll(coverSize: CGFloat) -> some View {
        ScrollView {
            if let snapshot = playback.snapshot, let track = snapshot.track {
                VStack(spacing: 4) {
                    if let data = track.artworkThumbnail,
                       let source = CGImageSourceCreateWithData(data as CFData, nil),
                       let cover = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                        Image(decorative: cover, scale: 2)
                            .resizable()
                            .scaledToFit()
                            .frame(width: coverSize, height: coverSize)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, 18)
                    }
                    trackLink(track)
                    HStack(spacing: 14) {
                        control(.previous, "Previous track", "backward.fill", for: track.id)
                            .disabled(!snapshot.hasPrevious)
                        if snapshot.isLoading {
                            ProgressView()
                                .frame(width: 44, height: 44)
                                .accessibilityLabel("Loading track")
                        } else if snapshot.isPlaying {
                            control(.pause, "Pause", "pause.fill", for: track.id)
                        } else {
                            control(.play, "Play", "play.fill", for: track.id)
                        }
                        control(.next, "Next track", "forward.fill", for: track.id)
                            .disabled(!snapshot.hasNext)
                    }
                    .disabled(!playback.isReachable || playback.isSendingCommand || snapshot.isLoading)

                    if let progress = snapshot.progress {
                        WatchSeekBar(
                            progress: progress,
                            isConnected: playback.isReachable,
                            isEnabled: playback.isReachable && progress.canSeek && !playback.isSendingCommand
                        ) { position in
                            await playback.control(.seek, for: track.id, position: position)
                        }
                        .id(track.id)
                    }
                }
            } else if playback.isReachable {
                if playback.snapshot != nil {
                    ContentUnavailableView("Nothing Playing", systemImage: "music.note",
                                           description: Text("Start an album on your iPhone."))
                } else if playback.connectionMessage == nil {
                    ProgressView().accessibilityLabel("Connecting to iPhone")
                }
            }
            if !playback.isReachable || playback.connectionMessage != nil {
                Text(playback.connectionMessage ?? "Waiting for MusiCards on iPhone…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                if playback.isReachable {
                    Button("Reconnect") {
                        Task { await playback.refresh() }
                    }
                }
            }
        }
        .contentMargins(.top, hasArtwork ? 17 : 0, for: .scrollContent)
        .ignoresSafeArea(.container, edges: hasArtwork ? .top : [])
        .scrollEdgeEffectHidden(hasArtwork, for: .top)
    }

    @ViewBuilder
    private func trackLink(_ track: WatchPlaybackSnapshot.Track) -> some View {
        if track.hasRecordingID {
            Button {
                showsTrackDetails = true
            } label: {
                trackLabel(track, opensDetails: true)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens Track Details")
        } else {
            trackLabel(track, opensDetails: false)
        }
    }

    private func trackLabel(_ track: WatchPlaybackSnapshot.Track, opensDetails: Bool) -> some View {
        VStack(spacing: 2) {
            Text(track.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(opensDetails ? Color.blue : Color.primary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
            Text(track.artist)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    private func control(
        _ action: WatchPlaybackRequest.Action, _ title: LocalizedStringKey, _ symbol: String, for itemID: UUID
    ) -> some View {
        Button {
            Task { await playback.control(action, for: itemID) }
        } label: {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 17, height: 17)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.circle)
        .controlSize(.small)
        .fixedSize()
        .frame(width: 44, height: 44)
        .accessibilityLabel(Text(title))
    }
}

private struct WatchSeekBar: View {
    let progress: WatchPlaybackSnapshot.Progress
    let isConnected: Bool
    let isEnabled: Bool
    let onSeek: (TimeInterval) async -> Void

    @GestureState private var preview: TimeInterval?
    @State private var requestedPosition: TimeInterval?

    var body: some View {
        TimelineView(.animation(minimumInterval: 1, paused: !isConnected || !progress.isAdvancing)) { context in
            let current = isConnected ? progress.position(at: context.date) : progress.position
            let position = preview ?? requestedPosition ?? current
            GeometryReader { proxy in
                let width = max(proxy.size.width, 1)
                let filled = width * position / progress.duration
                ZStack(alignment: .leading) {
                    Capsule().fill(.secondary.opacity(0.35))
                    Capsule().fill(.primary).frame(width: filled)
                }
                .frame(height: preview == nil ? 5 : 8)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($preview) { value, state, _ in
                            state = time(at: value.location.x, width: width)
                        }
                        .onEnded { value in
                            seek(to: time(at: value.location.x, width: width))
                        },
                    isEnabled: isEnabled
                )
            }
            .frame(height: 30)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Playback position")
            .accessibilityValue(Text("\(timeLabel(position)) of \(timeLabel(progress.duration))"))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: seek(to: min(position + 10, progress.duration))
                case .decrement: seek(to: max(position - 10, 0))
                @unknown default: break
                }
            }
            .accessibilityHint(isEnabled ? "Adjust by ten seconds" : "Seeking is unavailable")
        }
        .padding(.horizontal, 12)
        .environment(\.layoutDirection, .leftToRight)
        .opacity(isEnabled ? 1 : 0.65)
    }

    private func seek(to position: TimeInterval) {
        guard isEnabled, requestedPosition == nil else { return }
        requestedPosition = position
        Task {
            defer { requestedPosition = nil }
            await onSeek(position)
        }
    }

    private func time(at x: CGFloat, width: CGFloat) -> TimeInterval {
        min(max(x / width, 0), 1) * progress.duration
    }

    private func timeLabel(_ time: TimeInterval) -> String {
        Duration.seconds(time).formatted(.time(pattern: .minuteSecond))
    }
}

private struct WatchTrackDetailsView: View {
    private enum Page: String, CaseIterable {
        case creators, performers, technical

        var title: LocalizedStringKey {
            switch self {
            case .creators: "Creators"
            case .performers: "Performers"
            case .technical: "Tech Credits"
            }
        }
    }

    private struct DetailRequest: Equatable {
        let itemID: UUID
        let isReachable: Bool
    }

    let playback: WatchPlaybackModel
    let topInset: CGFloat
    let onBack: () -> Void
    @State private var selection: Page = .performers
    private let creditLeadingInset: CGFloat = 20

    private var detailRequest: DetailRequest? {
        guard let track = playback.snapshot?.track, track.hasRecordingID else { return nil }
        return DetailRequest(itemID: track.id, isReachable: playback.isReachable)
    }

    var body: some View {
        VStack(spacing: 0) {
            // The system clock sits lower when the top safe area grows.
            heading(clockOffset: (topInset - 40) * 0.8 - 6.5)
                .zIndex(1)
            creditPages
        }
        .task(id: detailRequest) {
            if let request = detailRequest, request.isReachable {
                await playback.loadDetails(for: request.itemID)
            }
        }
    }

    private func heading(clockOffset: CGFloat) -> some View {
        HStack(spacing: 0) {
            Button(action: onBack) {
                Text(selection.title)
                    .textCase(.uppercase)
                    .font(.system(size: 16, weight: .medium).width(.condensed))
                    .tracking(-0.45)
                    .foregroundStyle(.blue)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .offset(y: clockOffset)
                    .frame(minHeight: 44)
                    .frame(height: 52, alignment: .top)
                    .padding(.leading, creditLeadingInset)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)
            .accessibilityHint("Back to player")

            Spacer(minLength: 68)
        }
        .frame(height: 44, alignment: .top)
    }

    private var creditPages: some View {
        TabView(selection: $selection) {
            ForEach(Page.allCases, id: \.self) { page in
                ScrollView {
                    VStack(alignment: .leading, spacing: 7) {
                        pageContent(page)
                    }
                    .font(.footnote)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, creditLeadingInset)
                    .padding(.trailing, 18)
                }
                .id(playback.snapshot?.track?.id)
                .tag(page)
            }
        }
        .tabViewStyle(.page)
    }

    @ViewBuilder
    private func pageContent(_ page: Page) -> some View {
        let snapshot = playback.snapshot
        let credits = snapshot?.credits
        let groups = switch page {
        case .creators: credits?.creators ?? []
        case .performers: credits?.performers ?? []
        case .technical: credits?.technical ?? []
        }
        let extra = switch page {
        case .creators: credits?.workHierarchy ?? []
        case .technical: credits?.notes ?? []
        case .performers: [String]()
        }

        ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
            VStack(alignment: .leading, spacing: 2) {
                Text(group.role.capitalized)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(group.names.joined(separator: ", "))
            }
        }
        ForEach(Array(extra.enumerated()), id: \.offset) { _, line in
            Text(line)
        }

        switch snapshot?.detailStatus {
        case .pending, .loading:
            if !playback.isReachable {
                Text("Waiting for credits from iPhone…")
                    .foregroundStyle(.secondary)
            } else if let message = playback.connectionMessage {
                Text(message).foregroundStyle(.secondary)
                retryButton
            } else {
                ProgressView().accessibilityLabel("Loading credits")
            }
        case .failed:
            if groups.isEmpty && extra.isEmpty {
                Text("Couldn’t load credits.")
                    .foregroundStyle(.secondary)
            }
            retryButton
        case .loaded:
            if groups.isEmpty && extra.isEmpty {
                Text("No credits listed.").foregroundStyle(.secondary)
            }
        case .unavailable, nil:
            Text("No track details available.").foregroundStyle(.secondary)
        }
    }

    private var retryButton: some View {
        Button("Retry") {
            guard let request = detailRequest else { return }
            Task { await playback.loadDetails(for: request.itemID) }
        }
        .disabled(!playback.isReachable)
    }
}
