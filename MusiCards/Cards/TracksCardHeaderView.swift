//
//  TracksCardHeaderView.swift
//  MusiCards
//
//  Created by Hild György on 2026. 04. 08..
//

import SwiftUI

struct TracksCardHeaderView: View {
    let title: String
    let artistCredits: [MBArtistCredit]?
    let onSelectArtist: (String) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.headerSpacing) {
            Text(title)
                .font(AppStyle.primaryHeaderFont.weight(.bold))
                .foregroundStyle(.primary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)
                .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)

            ArtistCreditLinksView(
                artistCredits: artistCredits,
                onSelectArtist: onSelectArtist,
            )
            .font(AppStyle.secondaryHeaderFont)
        }
    }
}
