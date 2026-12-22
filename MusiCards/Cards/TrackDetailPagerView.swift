//
//  TrackDetailPagerView.swift
//  MusiCards
//
//  Created by Hild György on 2026. 04. 10..
//

import SwiftUI

struct TrackDetailPagerView: View {
    @Binding var selectedPage: Int
    let recordingID: String?
    @ObservedObject var detailStore: TrackDetailStore
    let onSelectArtist: (String) -> Void

    @State private var maxPageHeight: CGFloat = 80
    @State private var hoveredPage: Int?

    var detailData: TrackDetailData? { detailStore.data(for: recordingID) }

    #if os(macOS)
        private var selectedDetailPage: some View {
            Group {
                switch selectedPage {
                case 0:
                    creatorsPage
                case 1:
                    performersPage
                case 2:
                    technicalPage
                default:
                    performersPage
                }
            }
        }
    #endif

    var body: some View {
        VStack(spacing: 0) {
            #if os(macOS)
                pageSelector
                pageContent
            #else
                pageContent
                pageSelector
            #endif
        }
        .background(
            VStack(spacing: 0) {
                TrackDetailMeasuredPage { creatorsPage }
                TrackDetailMeasuredPage { performersPage }
                TrackDetailMeasuredPage { technicalPage }
            }
            .hidden()
        )
        .onPreferenceChange(TrackDetailPageHeightPreferenceKey.self) { value in
            if value > 0 {
                maxPageHeight = value
            }
        }
    }
    
    private var pageContent: some View {
        Group {
            #if os(iOS)
                TabView(selection: $selectedPage) {
                    creatorsPage
                        .frame(
                            maxWidth: .infinity,
                            maxHeight: .infinity,
                            alignment: .topLeading
                        )
                        .tag(0)

                    performersPage
                        .frame(
                            maxWidth: .infinity,
                            maxHeight: .infinity,
                            alignment: .topLeading
                        )
                        .tag(1)

                    technicalPage
                        .frame(
                            maxWidth: .infinity,
                            maxHeight: .infinity,
                            alignment: .topLeading
                        )
                        .tag(2)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
            #else
                selectedDetailPage
                    .frame(
                        maxWidth: .infinity,
                        maxHeight: .infinity,
                        alignment: .topLeading
                    )
            
            #endif
        }
        .frame(height: maxPageHeight)
    }
    
    private var pageSelector: some View {
        Group {
            #if os(macOS)

                HStack(spacing: 16) {
                    pageButton("CREATORS", page: 0)
                    pageButton("PERFORMERS", page: 1)
                    pageButton("TECHNICAL", page: 2)
                }
                .tracking(1)

            #else

                HStack(spacing: 6) {
                    ForEach(0..<3, id: \.self) { index in
                        Circle()
                            .fill(
                                index == selectedPage
                                    ? Color.secondary
                                    : Color.secondary.opacity(0.35)
                            )
                            .frame(width: 6, height: 6)
                    }
                }

            #endif
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
    }

    #if os(macOS)
    private func pageButton(_ title: String, page: Int) -> some View {
        Button(title) { selectedPage = page }
            .buttonStyle(.plain)
            .font(.caption.weight(selectedPage == page ? .semibold : .medium))
            .foregroundStyle(hoveredPage == page ? .blue : (selectedPage == page ? .primary : .secondary))
            .onHover { hoveredPage = $0 ? page : nil }
    }
    #endif

    @ViewBuilder
    private var creatorsPage: some View {
        if let detailData {
            if detailData.creators.isEmpty, detailData.workHierarchy.isEmpty,
               detailStore.isLoading(recordingID) || detailStore.didFail(recordingID) {
                detailFallback
            } else {
                TrackCreatorsWorkPage(
                    detailData: detailData,
                    onSelectArtist: onSelectArtist
                )
            }
        } else {
            detailFallback
        }
    }

    @ViewBuilder
    private var performersPage: some View {
        if let detailData {
            TrackGroupedDetailPage(
                groups: detailData.performers,
                onSelectArtist: onSelectArtist
            )
        } else {
            detailFallback
        }
    }

    @ViewBuilder
    private var technicalPage: some View {
        if let detailData {
            TrackTechnicalDetailPage(detailData: detailData)
        } else {
            detailFallback
        }
    }

    @ViewBuilder
    private var detailFallback: some View {
        if detailStore.isLoading(recordingID) {
            MusiCardsSpinner()
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 20)
        } else if detailStore.didFail(recordingID) {
            retryPage
        } else {
            TrackEmptyDetailPage()
        }
    }

    private var retryPage: some View {
        TrackDetailRetryPage {
            guard let recordingID else { return }
            detailStore.fetchIfNeeded(recordingID: recordingID)
        }
    }
}

private struct TrackDetailMeasuredPage<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: TrackDetailPageHeightPreferenceKey.self,
                        value: proxy.size.height
                    )
                }
            )
    }
}

private struct TrackDetailPageHeightPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct TrackEmptyDetailPage: View {
    var body: some View {
        Text("n/a")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 0)
            .padding(.trailing, 0)
            .padding(.vertical, 8)
    }
}

private struct TrackDetailRetryPage: View {
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Couldn't load complete track details")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Button("TRY AGAIN", action: retry)
                .buttonStyle(.plain)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
    }
}

private struct TrackCreatorsWorkPage: View {
    let detailData: TrackDetailData
    let onSelectArtist: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if detailData.creators.isEmpty && detailData.workHierarchy.isEmpty {
                TrackEmptyDetailPage()
            } else {
                if !detailData.creators.isEmpty {
                    ForEach(
                        Array(detailData.creators.enumerated()),
                        id: \.offset
                    ) { _, item in
                        linkedAlignedDetailRow(
                            role: item.role,
                            artists: item.artists,
                            onSelectArtist: onSelectArtist
                        )
                    }
                }

                if !detailData.workHierarchy.isEmpty {
                    alignedDetailRow(
                        role: "work",
                        value: detailData.workHierarchy.joined(separator: "\n")
                    )
                    .padding(.top, 14)
                }
            }
        }
        .padding(.leading, 0)
        .padding(.trailing, 0)
        .padding(.top, 2)
        .padding(.bottom, 6)
    }
}

private struct TrackGroupedDetailPage: View {
    let groups: [LinkedArtistGroup]
    let onSelectArtist: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if groups.isEmpty {
                TrackEmptyDetailPage()
            } else {
                ForEach(Array(groups.enumerated()), id: \.offset) { _, item in
                    linkedAlignedDetailRow(
                        role: item.role,
                        artists: item.artists,
                        onSelectArtist: onSelectArtist
                    )
                }
            }
        }
        .padding(.leading, 0)
        .padding(.trailing, 0)
        .padding(.top, 2)
        .padding(.bottom, 6)
    }
}

private struct TrackTechnicalDetailPage: View {
    let detailData: TrackDetailData

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if detailData.technical.isEmpty && detailData.notes.isEmpty {
                TrackEmptyDetailPage()
            } else {
                ForEach(Array(detailData.technical.enumerated()), id: \.offset)
                { _, item in
                    alignedDetailRow(
                        role: item.role,
                        value: item.names.joined(separator: ", ")
                    )
                }

                if !detailData.notes.isEmpty {
                    alignedDetailRow(
                        role: "notes",
                        value: detailData.notes.joined(separator: "\n")
                    )
                    .padding(.top, 2)
                }
            }
        }
        .padding(.leading, 0)
        .padding(.trailing, 0)
        .padding(.top, 2)
        .padding(.bottom, 6)
    }
}

@ViewBuilder
private func alignedDetailRow(role: String, value: String) -> some View {
    ColonAlignedRowLayout(colonWidth: 10) {
        Text(role)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.trailing)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .trailing)

        Text(":")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .center)

        Text(value)
            .font(.subheadline)
            .foregroundStyle(role == "notes" ? .secondary : .primary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@ViewBuilder
private func linkedAlignedDetailRow(
    role: String,
    artists: [LinkedArtist],
    onSelectArtist: @escaping (String) -> Void
) -> some View {
    ColonAlignedRowLayout(colonWidth: 10) {
        Text(role)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.trailing)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .trailing)

        Text(":")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .center)

        if artists.count == 1, let artist = artists.first {
            Button {
                onSelectArtist(artist.id)
            } label: {
                Text(artist.name)
                    .font(.subheadline)
                    .foregroundStyle(.tint)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
        } else {
            InlineWrapLayout(spacing: 4, lineSpacing: 0) {
                ForEach(Array(artists.enumerated()), id: \.element.id) {
                    index,
                    artist in
                    Button {
                        onSelectArtist(artist.id)
                    } label: {
                        HStack(spacing: 0) {
                            Text(artist.name)
                                .foregroundStyle(.tint)

                            if index < artists.count - 1 {
                                Text(",")
                                    .foregroundStyle(.primary)
                            }
                        }
                        .font(.subheadline)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
