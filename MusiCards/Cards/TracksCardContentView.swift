//
//  TracksCardContentView.swift
//  MusiCards
//
//  Created by Hild György on 2026. 04. 07..
//

import SwiftUI

struct TracksCardContentView: View {
    let release: MBRelease?
    let onSelectArtist: (String) -> Void
    @ObservedObject var libraryManager: LibraryManager
    @ObservedObject var trackListPlayback: TrackListPlayback
    let onPlayTrack: (String?, String?) -> Void
    @ObservedObject var detailStore: TrackDetailStore

    @State private var expandedTrackID: String?
    @State private var selectedPageByTrackID: [String: Int] = [:]
    @State private var composerRetry = 0

    // Classical support — owned here, matching the MBViewer pattern.
    @ObservedObject var classicalMetadataStore: ClassicalMetadataStore

    #if os(iOS)
    private let trackActionWidth: CGFloat = 36
    private let trackActionHeight: CGFloat = 36
    private let trackPlayButtonWidth: CGFloat = 36
    private let trackPlayButtonHeight: CGFloat = 36
    #else
    private let trackActionWidth: CGFloat = 28
    private let trackActionHeight: CGFloat = 32
    private let trackPlayButtonWidth: CGFloat = 28
    private let trackPlayButtonHeight: CGFloat = 32
    #endif

    private struct ComposerLoadID: Equatable {
        let releaseID: String
        let recordingIDs: [String]
        let embeddedComposers: [String?]
        let retry: Int
    }
#if os(iOS)
    @Environment(\.deckContentBottomInset) private var deckContentBottomInset
#endif

    // MARK: - Classical detection
    //
    // We detect on title structure alone (no API data needed) so the decision
    // is available immediately and never flips mid-render. A release is
    // considered classical when the formatter produces at least one work
    // header across any medium.

    private func isClassicalRelease(_ release: MBRelease) -> Bool {
        for medium in release.media ?? [] {
            let rows = ClassicalTrackFormatter.buildRows(from: medium.tracks ?? [])
            let hasStructure = rows.contains {
                if case .workHeader = $0 { return true }
                return false
            }
            if hasStructure { return true }
        }
        return false
    }

    // MARK: - Body

    var body: some View {
        if let release {
            let isClassical = isClassicalRelease(release)
            let composerTracks = isClassical ? (release.media ?? []).flatMap { $0.tracks ?? [] } : []
            let composerIDs = composerTracks.compactMap { $0.recording?.id }
            DeckContentScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    if let message = libraryManager.playbackIssue(forRelease: release.id)?.errorDescription {
                        Text(message)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.bottom, 8)
                    }
                    if isClassical {
                        if !classicalMetadataStore.failedRecordingIDs.isDisjoint(with: composerIDs) {
                            Button("Retry composer credits") { composerRetry &+= 1 }
                                .padding(.bottom, 8)
                        }
                        classicalSections(for: release)
                    } else {
                        flatSections(for: release)
                    }
                    ReleaseLinerNotesView(release: release)
#if os(iOS)
                    Color.clear
                        .frame(height: deckContentBottomInset)
#endif
                }
            }
            .task(id: ComposerLoadID(
                releaseID: release.id, recordingIDs: composerIDs,
                embeddedComposers: composerTracks.map { ClassicalMetadataStore.embeddedComposer(for: $0) },
                retry: composerRetry
            )) {
                // Track details load their own recording/work metadata for
                // every genre. This album-wide preload only supplies the
                // shared composer/work headers in the classical track layout.
                await classicalMetadataStore.preload(for: composerTracks)
            }
            .task(id: "\(libraryManager.source.rawValue)::\(release.id)") {
                await libraryManager.prepareTrackAvailability(
                    forRelease: release.id
                )
            }
        }  else {
            EmptyStateView.tracks
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, 0)
        }
    }

    // MARK: - Flat layout

    @ViewBuilder
    private func flatSections(for release: MBRelease) -> some View {
        let sections = trackSections(from: release)

        ForEach(sections) { section in
            Section {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(section.rows) { row in
                        expandableTrackRow(row)
                    }
                }
                .padding(.bottom, 24)
            } header: {
                mediumHeader(section.title)
            }
        }
    }

    // MARK: - Classical layout

    @ViewBuilder
    private func classicalSections(for release: MBRelease) -> some View {
        ForEach(Array((release.media ?? []).enumerated()), id: \.offset) { index, medium in
            let tracks = medium.tracks ?? []
            let rows = ClassicalTrackFormatter.buildRows(
                from: tracks,
                composerForTrack: { track in
                    classicalMetadataStore.composerName(for: track.recording?.id)
                }
            )
            let sectionTitle = mediumSummaryString(
                medium: medium,
                index: index,
                trackCount: tracks.count
            )

            Section {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, displayRow in
                        switch displayRow {
                        case .composerHeader(let name):
                            classicalComposerHeaderRow(name ?? "Unknown composer")

                        case .workHeader(let title):
                            classicalWorkHeaderRow(title)

                        case .standaloneSeparator:
                            Divider()
                                .padding(.leading, TrackRowLayout.classicalWorkTitleInset)
                                .padding(.trailing, 12)
                                .padding(.vertical, 6)

                        case .track(
                            let releaseTrackID,
                            let position,
                            let title,
                            let length,
                            let recordingID,
                            let isMovement
                        ):
                            // Reconstruct the TrackRow that the shared row
                            // renderer expects, sourcing from the original track.
                            let trackRow = TrackRow(
                                releaseTrackID: releaseTrackID,
                                recordingID: recordingID,
                                number: position,
                                title: title,
                                subtitle: length ?? "",
                                mediumIndex: index,
                                mediumPosition: medium.position ?? index + 1,
                                layout: isMovement ? .movement : .standalone
                            )
                            expandableTrackRow(trackRow)
                        }
                    }
                }
                .padding(.bottom, 24)
            } header: {
                mediumHeader(sectionTitle)
            }
        }
    }

    // MARK: - Classical header rows

    private func classicalComposerHeaderRow(_ name: String) -> some View {
        Text(name.uppercased())
            .font(.footnote)
            .tracking(1.0)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, TrackRowLayout.classicalWorkTitleInset)
            .padding(.trailing, 12)
            .padding(.top, 12)
            .padding(.bottom, 2)
    }

    private func classicalWorkHeaderRow(_ title: String) -> some View {
        Text(title)
            .font(.footnote)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, TrackRowLayout.classicalWorkTitleInset)
            .padding(.trailing, 12)
            .padding(.vertical, 6)
            .foregroundStyle(.primary)
    }

    // MARK: - Shared expandable track row

    @ViewBuilder
    private func expandableTrackRow(_ row: TrackRow) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: isTrackPlayable(row) ? -6 : 2) {
                Button {
                    withAnimation(AppStyle.animation) {
                        toggleExpanded(for: row)
                    }
                } label: {
                    trackRowView(row)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)

                if isTrackPlayable(row) {
                    if isCurrentTrack(row) {
                        NowPlayingIndicator(
                            isAnimating: trackListPlayback.state.isPlaying
                        )
                        .frame(width: trackActionWidth, height: trackActionHeight)
                        .accessibilityLabel(
                            trackListPlayback.state.isPlaying
                                ? "Now playing"
                                : "Current track"
                        )
                    } else {
                        Button {
                            onPlayTrack(row.releaseTrackID, row.recordingID)
                        } label: {
                            Image(systemName: "play.fill")
                                .font(.caption)
                                .frame(width: trackPlayButtonWidth, height: trackPlayButtonHeight)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.blue)
                        .accessibilityLabel(
                            libraryManager.source == .navidrome ? "Play track from Navidrome" : "Play local track"
                        )
                    }
                }
            }
            .zIndex(isExpanded(row) ? 10 : 0)

            if isExpanded(row) {
                if detailStore.isLoading(row.recordingID) {
                    MusiCardsSpinner()
                        .padding()
                } else {
                    TrackDetailPagerView(
                        selectedPage: bindingForSelectedPage(trackID: row.id),
                        recordingID: row.recordingID,
                        detailStore: detailStore,
                        onSelectArtist: onSelectArtist
                    )
                    .padding(.top, 8)
                    .padding(.bottom, 10)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
    }

    // MARK: - Track row visual (shared between flat and classical)

    private func trackRowView(_ row: TrackRow) -> some View {
        TrackRowVisualView(
            row: row,
            isExpanded: isExpanded(row)
        )
    }

    private func isTrackPlayable(_ row: TrackRow) -> Bool {
        guard let releaseID = release?.id else { return false }
        return libraryManager.containsTrack(
            LibraryTrackIdentity(
                releaseID: releaseID,
                releaseTrackID: row.releaseTrackID,
                recordingID: row.recordingID,
                allowsRecordingFallback: release?
                    .hasUniqueOccurrence(ofRecordingID: row.recordingID) == true,
                mediumPosition: row.mediumPosition,
                trackPosition: row.number
            )
        )
    }

    private func isCurrentTrack(_ row: TrackRow) -> Bool {
        let currentTrack = trackListPlayback.state
        guard let releaseID = release?.id,
              identifiersMatch(currentTrack.releaseID, releaseID) else {
            return false
        }

        if let releaseTrackID = row.releaseTrackID,
           let currentReleaseTrackID = currentTrack.releaseTrackID {
            return identifiersMatch(currentReleaseTrackID, releaseTrackID)
        }

        return identifiersMatch(currentTrack.recordingID, row.recordingID)
    }

    private func identifiersMatch(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs, let rhs else { return false }
        return lhs.caseInsensitiveCompare(rhs) == .orderedSame
    }
    
    // MARK: - Medium header

    @ViewBuilder
    private func mediumHeader(_ title: String) -> some View {
        CardSectionHeaderView(title: title)
    }

    // MARK: - Expand / collapse

    private func isExpanded(_ row: TrackRow) -> Bool {
        expandedTrackID == row.id
    }

    private func toggleExpanded(for row: TrackRow) {
        if expandedTrackID == row.id {
            expandedTrackID = nil
        } else {
            expandedTrackID = row.id

            if let id = row.recordingID {
                detailStore.fetchIfNeeded(recordingID: id)
            }
        }
    }

    private func bindingForSelectedPage(trackID: String) -> Binding<Int> {
        return Binding(
            get: { selectedPageByTrackID[trackID] ?? 1 },
            set: { selectedPageByTrackID[trackID] = $0 }
        )
    }

    // MARK: - Data helpers (flat layout)

    private func trackSections(from release: MBRelease) -> [TrackSection] {
        var sections: [TrackSection] = []

        for (index, medium) in (release.media ?? []).enumerated() {
            let tracks = medium.tracks ?? []

            let rows: [TrackRow] = tracks.map { track in
                TrackRow(
                    releaseTrackID: track.id,
                    recordingID: track.recording?.id,
                    number: track.position,
                    title: track.title,
                    subtitle: track.length.map(formatMilliseconds) ?? "",
                    mediumIndex: index,
                    mediumPosition: medium.position ?? index + 1
                )
            }

            let title = mediumSummaryString(
                medium: medium,
                index: index,
                trackCount: tracks.count
            )

            sections.append(
                TrackSection(
                    id: "\(index)",
                    title: title,
                    rows: rows
                )
            )
        }

        return sections
    }

    private func mediumSummaryString(
        medium: MBMedium,
        index: Int,
        trackCount: Int
    ) -> String {
        let mediumName = medium.format ?? "CD \(index + 1)"
        let countText = "\(trackCount) \(trackCount == 1 ? "TRACK" : "TRACKS")"

        let totalMilliseconds =
            (medium.tracks ?? [])
                .compactMap { $0.length }
                .reduce(0, +)

        let durationText =
            totalMilliseconds > 0
            ? formatMilliseconds(totalMilliseconds)
            : ""

        let parts = [mediumName, countText, durationText]
            .filter { !$0.isEmpty }

        return parts.joined(separator: " • ")
    }

    private func formatMilliseconds(_ milliseconds: Int) -> String {
        return MBTextFormatter.minutesAndSeconds(milliseconds / 1000)
    }
}

struct CardSectionHeaderView: View {
    let title: String
    var tracking: CGFloat = 0

    @Environment(\.colorScheme) private var colorScheme

    private var cardBackground: Color {
        colorScheme == .dark
            ? AppStyle.darkCardBackgroundColor
            : AppStyle.lightCardBackgroundColor
    }

    var body: some View {
        Text(title)
            .font(.footnote)
            .tracking(tracking)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 6)
            .background {
                #if os(macOS)
                Capsule(style: .continuous)
                    .fill(.ultraThinMaterial)
                #else
                Rectangle().fill(cardBackground)
                #endif
            }
            .padding(.bottom, 6)
    }
}

// MARK: - Private models

private enum TrackRowLayout {
    case flat
    case standalone
    case movement

    static let numberWidth: CGFloat = 20
    static let columnSpacing: CGFloat = 10
    static let classicalWorkTitleInset = numberWidth + columnSpacing

    var numberLeadingInset: CGFloat { self == .flat ? 12 : 0 }
    var numberInsetWithinColumn: CGFloat { self == .flat ? 0 : 12 }
    var additionalTitleInset: CGFloat { self == .movement ? 10 : 0 }
}

private struct TrackRow: Identifiable {
    let releaseTrackID: String?
    let recordingID: String?
    let number: Int?
    let title: String
    let subtitle: String
    let mediumIndex: Int
    let mediumPosition: Int
    var layout: TrackRowLayout = .flat

    var id: String {
        if let releaseTrackID {
            return releaseTrackID
        }
        if let recordingID {
            return recordingID
        } else {
            return "\(mediumIndex)-\(number ?? 0)-\(title)"
        }
    }
}

private struct TrackSection: Identifiable {
    let id: String
    let title: String
    let rows: [TrackRow]
}

private struct TrackRowVisualView: View {
    let row: TrackRow
    let isExpanded: Bool

    @State private var isHovering = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .callout) private var pillHeight: CGFloat = 30

    private var showsPill: Bool {
        isExpanded || isHovering
    }

    var body: some View {
        ZStack {
            if showsPill {
                Capsule(style: .continuous)
                    .fill(Color.gray.opacity(0.15))
                    .frame(height: pillHeight)
            }

            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            numberText
                            Spacer(minLength: 10)
                            durationText
                        }
                        titleText
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: TrackRowLayout.columnSpacing) {
                        numberText
                            .frame(width: TrackRowLayout.numberWidth, alignment: .leading)
                            .padding(.leading, row.layout.numberInsetWithinColumn)
                            .padding(.trailing, -row.layout.numberInsetWithinColumn)
                        titleText
                        Spacer(minLength: 10)
                        durationText
                    }
                }
            }
            .padding(.leading, row.layout.numberLeadingInset)
            .padding(.trailing, 12)
            .padding(.vertical, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
    }

    private var titleText: some View {
        Text(row.title)
            .font(.callout.weight(isExpanded ? .semibold : .regular))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .fixedSize(horizontal: false, vertical: false)
            .padding(.leading, row.layout.additionalTitleInset)
    }

    private var numberText: some View {
        Text(row.number.map(String.init) ?? "")
            .font(.callout)
            .foregroundStyle(.secondary)
            .monospacedDigit()
    }

    private var durationText: some View {
        Text(row.subtitle)
            .font(.callout)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .fixedSize(horizontal: true, vertical: false)
    }
}
