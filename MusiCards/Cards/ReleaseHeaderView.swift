//
//  ReleaseHeaderView.swift
//  MusiCards
//
//  Created by Hild György on 2026. 04. 08..
//

import SwiftUI

struct ReleaseHeaderView: View {
    let release: MBRelease?
    let borrowedStreamingLinks: BorrowedStreamingLinks
    let coverImage: PlatformImage?
    let isPlayable: Bool
    let onPlayRelease: () -> Void
    let onSelectArtist: (String) -> Void
    
    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredService: String?
    @Environment(\.openURL) private var openURL
    #if os(iOS)
    @Environment(\.compactDeckLayout) private var compactDeckLayout
    @Environment(\.usesSideSignalMeter) private var usesSideSignalMeter
    @Environment(\.deckVisibleContentHeight) private var visibleContentHeight

    private var compactCoverSize: CGFloat? {
        compactDeckLayout && !usesSideSignalMeter
            ? min(200, visibleContentHeight * 0.45)
            : nil
    }
    #endif
    
    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.headerSpacing) {
            if let coverImage {
#if canImport(UIKit)
                Image(uiImage: coverImage)
                    .resizable()
                    .aspectRatio(1, contentMode: .fit)
                    .frame(
                        width: compactCoverSize,
                        height: compactCoverSize
                    )
                    .cornerRadius(12)
                    .shadow(
                        color: colorScheme == .dark
                        ? Color.white.opacity(0.18)
                        : Color.black.opacity(0.18),
                        radius: 12,
                        y: 6
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.top, compactDeckLayout ? 0 : -36)
#else
                Image(nsImage: coverImage)
                    .resizable()
                    .aspectRatio(1, contentMode: .fit)
                    .cornerRadius(12)
                    .shadow(
                        color: colorScheme == .dark
                        ? Color.white.opacity(0.18)
                        : Color.black.opacity(0.18),
                        radius: 12,
                        y: 6
                    )
                    .padding(.top, -20)
#endif
            }
            
            if let release = release {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: AppStyle.headerSpacing) {
                        Text(release.title)
                            .font(AppStyle.primaryHeaderFont.weight(.bold))
                            .foregroundStyle(.primary)
                            .lineLimit(3)

                        ArtistCreditLinksView(
                            artistCredits: release.artistCredit,
                            onSelectArtist: onSelectArtist,
                        )
                        .font(AppStyle.secondaryHeaderFont)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if isPlayable {
                        Button(action: onPlayRelease) {
                            Image(systemName: "play.fill")
                                .font(.title3)
                                .foregroundStyle(.blue)
                                .padding(.top, 3)
                                .frame(width: 44, height: 44, alignment: .top)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Play release")
                    }
                }
                .padding(.top, 6)
                
                if [
                    release.appleMusicURL ?? borrowedStreamingLinks.appleMusic?.url,
                    release.spotifyURL ?? borrowedStreamingLinks.spotify?.url,
                    release.tidalURL ?? borrowedStreamingLinks.tidal?.url,
                    release.qobuzURL ?? borrowedStreamingLinks.qobuz?.url,
                    release.discogsURL
                ].contains(where: { $0 != nil }) {
                    HStack(spacing: 12) {
                        if let url = release.appleMusicURL {
                            externalLinkButton(
                                url: url,
                                imageName: "apple_music_logo"
                            )
                        } else if let link = borrowedStreamingLinks.appleMusic {
                            externalLinkButton(url: link.url, imageName: "apple_music_logo", borrowed: link)
                        }

                        if let url = release.spotifyURL {
                            externalLinkButton(
                                url: url,
                                imageName: "spotify_logo"
                            )
                        } else if let link = borrowedStreamingLinks.spotify {
                            externalLinkButton(url: link.url, imageName: "spotify_logo", borrowed: link)
                        }

                        if let url = release.tidalURL {
                            externalLinkButton(
                                url: url,
                                imageName: "tidal_logo"
                            )
                        } else if let link = borrowedStreamingLinks.tidal {
                            externalLinkButton(url: link.url, imageName: "tidal_logo", borrowed: link)
                        }

                        if let url = release.qobuzURL {
                            externalLinkButton(
                                url: url,
                                imageName: "qobuz_logo"
                            )
                        } else if let link = borrowedStreamingLinks.qobuz {
                            externalLinkButton(url: link.url, imageName: "qobuz_logo", borrowed: link)
                        }

                        if let url = release.discogsURL {
                            externalLinkButton(
                                url: url,
                                imageName: "discogs_logo"
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                #if os(iOS)
                    .padding(.top, 6)
                    .padding(.bottom, -10)
                #else
                    .padding(.top, 0)
                    .padding(.bottom, -10)
                #endif
                }
                if let sources = borrowedSources, !sources.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(sources, id: \.name) { source in
                            Text("\(source.name): \(source.link.releaseTitle) · \(source.link.releaseDate ?? "Date unknown")")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
    private func externalLinkButton(
        url: URL,
        imageName: String,
        borrowed: BorrowedStreamingLink? = nil
    ) -> some View {
        Button {
            openURL(url)
        } label: {
            Image(imageName)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
    #if os(iOS)
                .frame(width: 20, height: 20)
    #else
                .frame(width: 18, height: 18)
    #endif
                .foregroundStyle(
                    borrowed != nil || hoveredService == imageName ? Color.blue : .primary
                )
        }
        .buttonStyle(.plain)
    #if os(macOS)
        .onHover { hovering in
            hoveredService = hovering ? imageName : nil
        }
    #endif
        .accessibilityLabel(borrowed.map {
            "\(imageName), from \($0.releaseTitle), \($0.releaseDate ?? "date unknown")"
        } ?? imageName)
    }

    private var borrowedSources: [(name: String, link: BorrowedStreamingLink)]? {
        var sources: [(name: String, link: BorrowedStreamingLink)] = []
        if release?.appleMusicURL == nil, let link = borrowedStreamingLinks.appleMusic { sources.append(("Apple Music", link)) }
        if release?.spotifyURL == nil, let link = borrowedStreamingLinks.spotify { sources.append(("Spotify", link)) }
        if release?.tidalURL == nil, let link = borrowedStreamingLinks.tidal { sources.append(("Tidal", link)) }
        if release?.qobuzURL == nil, let link = borrowedStreamingLinks.qobuz { sources.append(("Qobuz", link)) }
        return sources
    }
}
