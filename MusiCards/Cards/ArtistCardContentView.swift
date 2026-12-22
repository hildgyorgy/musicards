//
//  ArtistCardContentView.swift
//  MusiCards
//
//  Created by Hild György on 2026. 04. 08..
//

import SwiftUI

struct ArtistCardContentView: View {
    @ObservedObject var libraryManager: LibraryManager
    let artist: MBArtistDetail?
    let artistID: String?
    let artistName: String
    let releaseGroups: [MBReleaseGroupSummary]
    let searchScope: SearchScope
    let wikipedia: WikipediaSummary?
    let discographyError: Error?
    let onSelectReleaseGroup: (MBReleaseGroupSummary) -> Void
    let onRetryDiscography: () -> Void
    let isLoadingWikipedia: Bool
    let wikipediaError: Error?
    let isWikipediaUnavailable: Bool
    let onRetryWikipedia: () -> Void
    let isLoadingDiscography: Bool
    let artistError: Error?
    let onRetryArtist: () -> Void

    // Pagination
    let isActive: Bool
    let hasMore: Bool
    let isLoadingMore: Bool
    let paginationError: Error?
    let onLoadMoreIfNeeded: (MBReleaseGroupSummary?) -> Void
    let onRetryPagination: () -> Void
#if os(iOS)
    @Environment(\.deckContentBottomInset) private var deckContentBottomInset
#endif

    @State private var isShowingWikipedia = false
    @State private var wikipediaURL_: URL? = nil
    @State private var wikipediaPresentationURL: URL? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #if os(iOS)
    @ScaledMetric(relativeTo: .callout) private var yearWidth = 40.0
    #else
    @ScaledMetric(relativeTo: .callout) private var yearWidth = 35.0
    #endif

    private var hasArtistContent: Bool {
        artist != nil || !artistName.isEmpty || !releaseGroups.isEmpty
    }

    private var visibleReleaseGroups: [MBReleaseGroupSummary] {
        guard searchScope == .libraryOnly else { return releaseGroups }
        return libraryManager.libraryDiscography(artistID: artistID, musicBrainzGroups: releaseGroups)
    }

    private var libraryReleaseIDs: [String] {
        libraryManager.releaseIDs(forArtist: artist?.name ?? artistName)
    }

    var body: some View {
        let visibleGroups = visibleReleaseGroups
        let groupsToEnrich = searchScope == .libraryOnly && isActive ? visibleGroups : []
        Group {
            if artistError != nil && !MusiCardsAppModel.hasUsableArtistHeader(
                artist: artist,
                name: artistName
            ) {
                ErrorStateView.artistRetry {
                    onRetryArtist()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if hasArtistContent {
                DeckContentScrollView {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {

                        // Wikipedia excerpt stays above Discography in the stable card layout.
                        wikipediaSection

                        if let discographyError, releaseGroups.isEmpty, visibleGroups.isEmpty {
                            ErrorStateView.discographyRetry(for: discographyError) {
                                onRetryDiscography()
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 20)
                        } else if isLoadingDiscography && releaseGroups.isEmpty && visibleGroups.isEmpty {
                            MusiCardsSpinner()
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 20)
                        } else {
                            // Discography sections
                            ForEach(groupedDiscographySections(from: visibleGroups)) { section in
                                Section {
                                    VStack(alignment: .leading, spacing: 0) {
                                        ForEach(section.items) { group in
                                            Button {
#if os(iOS)
                                                UIApplication.shared.sendAction(
                                                    #selector(UIResponder.resignFirstResponder),
                                                    to: nil,
                                                    from: nil,
                                                    for: nil
                                                )
#endif
                                                onSelectReleaseGroup(group)
                                            } label: {
                                                HStack(alignment: .firstTextBaseline, spacing: 16) {
                                                    let layout = dynamicTypeSize.isAccessibilitySize
                                                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                                                        : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 16))
                                                    layout {
                                                        Text(MBTextFormatter.year(from: group.firstReleaseDate))
                                                            .font(.callout)
                                                            .foregroundStyle(.secondary)
                                                            .frame(width: dynamicTypeSize.isAccessibilitySize ? nil : yearWidth, alignment: .leading)
                                                        Text(group.title)
                                                            .font(.callout)
                                                            .foregroundStyle(Color.blue)
                                                            .fixedSize(horizontal: false, vertical: true)
                                                            .frame(maxWidth: .infinity, alignment: .leading)
                                                    }

                                                    if isPlayable(group) {
                                                        Image(systemName: "play.fill")
                                                            .font(.caption2)
                                                            .foregroundStyle(Color.blue)
                                                            .accessibilityLabel(
                                                                "Release group available in music library"
                                                            )
                                                    }
                                                }
#if os(macOS)
                                                .padding(.leading, 10)
#endif
                                                .padding(.vertical, 4)
                                            }
                                            .buttonStyle(.plain)
                                            .task(id: isLoadingDiscography) {
                                                if searchScope != .libraryOnly {
                                                    onLoadMoreIfNeeded(group)
                                                }
                                            }
                                        }
                                    }
                                    .padding(.bottom, 24)
                                } header: {
                                    CardSectionHeaderView(title: section.title.uppercased(), tracking: AppStyle.cardLabelTracking)
                                        .zIndex(1)
                                }
                            }

                            if visibleGroups.isEmpty && !hasMore {
                                Text("n/a")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 20)
                            }

                            // Rearm while the end of the filtered list stays on screen.
                            if searchScope == .libraryOnly, isActive, hasMore,
                               !isLoadingDiscography, paginationError == nil {
                                Color.clear
                                    .frame(height: 1)
                                    .task(id: releaseGroups.count) { onLoadMoreIfNeeded(nil) }
                            }
                        }

                        // Loading indicator at the bottom
                        if isLoadingMore {
                            MusiCardsSpinner()
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 16)
                        } else if let paginationError {
                            ErrorStateView.discographyRetry(for: paginationError, onRetryPagination)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 20)
                        }

#if os(iOS)
                        Color.clear
                            .frame(height: deckContentBottomInset)
#endif

                    }
                }
                .padding(.bottom, 36)
            
            } else {
                EmptyStateView.artist
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.top, 0)
            }
        }
        .task(id: libraryReleaseIDs) {
            await libraryManager.prepareReleaseMetadata(for: libraryReleaseIDs)
        }
        .task(id: groupsToEnrich.map(\.id).sorted()) {
            await libraryManager.prepareDiscographyMetadata(for: groupsToEnrich)
        }
#if os(iOS)
        .sheet(isPresented: $isShowingWikipedia) {
            if let url = wikipediaPresentationURL {
                SafariView(url: url)
                    .presentationDetents([.fraction(0.83)])
            }
        }
#else
        .overlay {
            if wikipediaURL_ != nil {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        wikipediaURL_ = nil
                    }
            }
        }
        .overlay(alignment: .bottom) {
            if let url = wikipediaURL_ {
                WikipediaSheetView(url: url, onDismiss: {
                    wikipediaURL_ = nil
                })
                .padding(5)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .onTapGesture { }  // swallow taps so they don't fall through to dismiss
            }
        }
        .animation(.spring(duration: 0.35), value: wikipediaURL_)
        .onKeyPress(.escape) {
            if wikipediaURL_ != nil {
                wikipediaURL_ = nil
                return .handled
            }
            return .ignored
        }
#endif
    }

    // MARK: - Helpers

    @ViewBuilder
    private var wikipediaSection: some View {
        if isLoadingWikipedia {
            MusiCardsSpinner()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)
                .padding(.bottom, 16)
        } else if let wikipedia {
            VStack(alignment: .leading, spacing: 6) {
                Text(displayExcerpt(for: wikipedia.extract))
                    .font(.callout)
                    .foregroundStyle(.primary)

                Button(readMoreTitle(for: wikipedia)) {
                    openWikipedia(wikipedia)
                }
                .font(.callout)
                .foregroundStyle(Color.blue)
                .buttonStyle(.plain)
            }
            .padding(.top, 8)
            .padding(.bottom, 16)
        } else if let wikipediaError {
            ErrorStateView.wikipediaRetry(for: wikipediaError) {
                onRetryWikipedia()
            }
            .padding(.vertical, 8)
        } else if isWikipediaUnavailable {
            Text("n/a")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.top, 8)
                .padding(.bottom, 16)
        }
    }

    private func openWikipedia(_ wikipedia: WikipediaSummary) {
        let url = WikipediaURLPresentation.url(
            wikipedia.pageURL,
            isDark: colorScheme == .dark
        )
        #if os(macOS)
        wikipediaURL_ = url
        #else
        wikipediaPresentationURL = url
        isShowingWikipedia = true
        #endif
    }

    private func isPlayable(_ group: MBReleaseGroupSummary) -> Bool {
        libraryManager.containsReleaseGroup(id: group.id)
    }

    private func displayExcerpt(for text: String, limit: Int = 150) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }

        let endIndex = trimmed.index(trimmed.startIndex, offsetBy: limit)
        let base = String(trimmed[..<endIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
        return base + "..."
    }

    private func readMoreTitle(for wikipedia: WikipediaSummary) -> String {
        "Wikipedia · \(wikipedia.languageCode.uppercased()) →"
    }


}

enum WikipediaURLPresentation {
    private static let vectorNightMode = "vectornightmode"
    private static let minervaNightMode = "minervanightmode"

    /// Wikimedia-provided night-mode parameters, isolated because their
    /// temporary forcing/debug status may change in a future Wikimedia release.
    static func url(_ canonicalURL: URL, isDark: Bool) -> URL {
        guard isDark,
              var components = URLComponents(
                url: canonicalURL,
                resolvingAgainstBaseURL: false
              ) else {
            return canonicalURL
        }

        let nightModeNames = [vectorNightMode, minervaNightMode]
        let existingItems = components.queryItems ?? []
        components.queryItems = existingItems.filter {
            !nightModeNames.contains($0.name.lowercased())
        } + [
            URLQueryItem(name: vectorNightMode, value: "1"),
            URLQueryItem(name: minervaNightMode, value: "1")
        ]

        return components.url ?? canonicalURL
    }
}
