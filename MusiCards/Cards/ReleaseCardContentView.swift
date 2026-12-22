//
//  ReleaseCardContentView.swift
//  MusiCards
//
//  Created by Hild György on 2026. 04. 07..
//

import SwiftUI

struct ReleaseCardContentView: View {
    let release: MBRelease?
    let onShowVersions: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var labelWidth = 80.0
#if os(iOS)
    @Environment(\.deckContentBottomInset) private var deckContentBottomInset
    @Environment(\.deckScrollsWholeCard) private var deckScrollsWholeCard
#endif

    var body: some View {
        if let release {
            #if os(iOS)
            if deckScrollsWholeCard {
                releaseMetadata(release)
            } else {
                ScrollView { releaseMetadata(release) }
            }
            #else
            ScrollView { releaseMetadata(release) }
            #endif
        } else {
            EmptyStateView.release
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, 0)
        }
    }

    private func releaseMetadata(_ release: MBRelease) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                metaRow("Date", MBTextFormatter.displayDate(from: release.date))
                metaRow("Country", release.country ?? "")
                metaRow("Label", labelText(from: release))
                metaRow("Cat. no.", catalogNumberText(from: release))
                metaRow("Barcode", release.barcode ?? "")
                metaRow("Notes", noteText(from: release))
                Button(action: onShowVersions) {
                    Text("Other versions →")
                        .font(.body)
                        .foregroundStyle(.blue)
                        #if os(iOS)
                        .frame(minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                        #endif
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
                .padding(.leading, dynamicTypeSize.isAccessibilitySize ? 0 : labelWidth + 12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 28)
#if os(iOS)
            Color.clear
                .frame(height: deckContentBottomInset)
#endif
        }
    }

    @ViewBuilder
    private func metaRow(_ title: String, _ value: String) -> some View {
        if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
            layout {
                Text("\(title):")
                    .foregroundStyle(.secondary)
                    .font(.subheadline.weight(.bold))
                    .frame(width: dynamicTypeSize.isAccessibilitySize ? nil : labelWidth, alignment: .leading)

                Text(value)
                    .foregroundStyle(.primary)
                    .font(.subheadline)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, dynamicTypeSize.isAccessibilitySize ? 10 : 0)
        }
    }

    private func labelText(from release: MBRelease) -> String {
        release.labelInfo?
            .compactMap { $0.label?.name }
            .joined(separator: ", ") ?? ""
    }

    private func catalogNumberText(from release: MBRelease) -> String {
        release.labelInfo?
            .compactMap { $0.catalogNumber }
            .joined(separator: ", ") ?? ""
    }

    private func noteText(from release: MBRelease) -> String {
        release.disambiguation ?? ""
    }
}
