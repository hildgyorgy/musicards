//
//  DeckCardView.swift
//

#if os(iOS)
import SwiftUI

struct DeckCardView<ID: Hashable, CollapsedHeaderContent: View, HeaderContent: View, CardContent: View>: View {
    let card: DeckCard<ID>
    let cardWidth: CGFloat
    let cardHeight: CGFloat
    let bottomCornerRadius: CGFloat
    let collapsedPlayerHeight: CGFloat
    let isActive: Bool
    let showsCollapsedHeader: Bool
    let onTap: () -> Void
    let isPanEnabled: Bool
    let onPanBegan: (() -> Void)?
    let onPanChanged: (CGFloat) -> Void
    let onPanEnded: (_ translationY: CGFloat, _ velocityY: CGFloat) -> Void

    let collapsedHeader: CollapsedHeaderContent
    let header: HeaderContent
    let content: CardContent

    init(
        card: DeckCard<ID>,
        cardWidth: CGFloat,
        cardHeight: CGFloat,
        bottomCornerRadius: CGFloat,
        collapsedPlayerHeight: CGFloat,
        isActive: Bool,
        showsCollapsedHeader: Bool,
        onTap: @escaping () -> Void,
        isPanEnabled: Bool,
        onPanBegan: (() -> Void)? = nil,
        onPanChanged: @escaping (CGFloat) -> Void,
        onPanEnded: @escaping (_ translationY: CGFloat, _ velocityY: CGFloat) -> Void,
        @ViewBuilder collapsedHeader: () -> CollapsedHeaderContent,
        @ViewBuilder header: () -> HeaderContent,
        @ViewBuilder content: () -> CardContent
    ) {
        self.card = card
        self.cardWidth = cardWidth
        self.cardHeight = cardHeight
        self.bottomCornerRadius = bottomCornerRadius
        self.collapsedPlayerHeight = collapsedPlayerHeight
        self.isActive = isActive
        self.showsCollapsedHeader = showsCollapsedHeader
        self.onTap = onTap
        self.isPanEnabled = isPanEnabled
        self.onPanBegan = onPanBegan
        self.onPanChanged = onPanChanged
        self.onPanEnded = onPanEnded
        self.collapsedHeader = collapsedHeader()
        self.header = header()
        self.content = content()
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.compactDeckLayout) private var compactDeckLayout
    @Environment(\.usesSideSignalMeter) private var usesSideSignalMeter
    @Environment(\.deckCornerRadiusOverride) private var cornerRadiusOverride

    var cardBackground: Color {
        colorScheme == .dark
            ? DeckStyle.darkCardBackgroundColor
            : DeckStyle.lightCardBackgroundColor
    }

    var strokeColor: Color {
        colorScheme == .dark
            ? DeckStyle.strokeDark
            : DeckStyle.strokeLight
    }

    private var cardShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: cornerRadiusOverride ?? DeckStyle.topCornerRadius,
            bottomLeadingRadius: cornerRadiusOverride ?? bottomCornerRadius,
            bottomTrailingRadius: cornerRadiusOverride ?? bottomCornerRadius,
            topTrailingRadius: cornerRadiusOverride ?? DeckStyle.topCornerRadius,
            style: .continuous
        )
    }

    var body: some View {
        ZStack(alignment: .top) {
            cardContent
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(
            width: cardWidth,
            height: cardHeight,
            alignment: .top
        )
        .background(cardBackground)
        .clipShape(cardShape)
        .overlay(
            cardShape
                .stroke(strokeColor, lineWidth: DeckStyle.strokeWidth)
        )
        .overlay {
            if colorScheme == .dark && isActive {
                // One continuous neon tube: the same core and glow around every edge.
                cardShape
                    .stroke(
                        DeckStyle.glassEdgeBlue.opacity(DeckStyle.activeGlassEdgeStrength),
                        lineWidth: DeckStyle.neonCoreWidth
                    )
                    .shadow(
                        color: DeckStyle.glassEdgeBlue.opacity(DeckStyle.activeGlassGlowStrength),
                        radius: DeckStyle.activeGlassGlowRadius
                    )
                .allowsHitTesting(false)
            }
        }
        .shadow(
            color: DeckStyle.shadowColor,
            radius: DeckStyle.shadowRadius,
            y: DeckStyle.shadowYOffset
        )
    }

    private var usesDuoPlayerSpacing: Bool {
        card.usesTightHeaderSpacing && usesSideSignalMeter
            && UIDevice.current.userInterfaceIdiom == .phone
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            topBarView
            expandedContent
                .accessibilityHidden(!isActive)
        }
        .padding(.horizontal, DeckStyle.contentHorizontalPadding)
    }

    @ViewBuilder
    private var expandedContent: some View {
        if !isShowingCollapsedHeader {
            if (compactDeckLayout && card.scrollsHeaderInCompactLayout)
                || (dynamicTypeSize.isAccessibilitySize && card.scrollsHeaderAtAccessibilitySizes) {
                ScrollView {
                    VStack(alignment: .leading, spacing: DeckStyle.contentTopSpacing) {
                        header
                        content
                            .environment(\.deckScrollsWholeCard, true)
                    }
                    .padding(.top, usesSideSignalMeter ? 0 : DeckStyle.headerTopSpacing)
                }
                // Match the regular phone cover position while keeping the
                // scroll viewport below the card label (56 + 20 - 36 = 40).
                .padding(.top, usesSideSignalMeter ? -16 : 0)
            } else {
                Spacer().frame(height: usesDuoPlayerSpacing ? 0 : DeckStyle.headerTopSpacing)

                header
                    // Match the Release card's side-rail content start.
                    .padding(.top, usesDuoPlayerSpacing ? -16 : 0)

                Spacer().frame(height: usesDuoPlayerSpacing ? 0 : DeckStyle.contentTopSpacing)

                content
            }
        }
    }

    private var topBarView: some View {
        ZStack(alignment: .topTrailing) {
            PanHandleView(
                isTapEnabled: true,
                isPanEnabled: isPanEnabled,
                onTap: onTap,
                onBegan: onPanBegan,
                onChanged: onPanChanged,
                onEnded: onPanEnded
            )
            .frame(height: topBarHeight)
            .deckHeaderAccessibility(label: card.cardLabel, isExpanded: isActive, onActivate: onTap)

            if isShowingCollapsedHeader {
                collapsedHeader
                    .frame(maxWidth: .infinity)
                    .frame(height: collapsedPlayerHeight)
                    .transition(.opacity)
            } else {
                Text(card.cardLabel)
                    .font(DeckStyle.cardLabelFont)
                    .tracking(dynamicTypeSize.isAccessibilitySize ? 1 : DeckStyle.cardLabelTracking)
                    .textCase(.uppercase)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 1 : nil)
                    .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 0.45 : 1)
                    .foregroundStyle(
                        colorScheme == .dark && isActive
                            ? DeckStyle.activeCardLabelColor
                            : DeckStyle.cardLabelColor
                    )
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, dynamicTypeSize.isAccessibilitySize ? 2 : DeckStyle.cardLabelTopPadding)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(height: topBarHeight, alignment: .top)
        .animation(DeckStyle.animation, value: isShowingCollapsedHeader)
    }

    private var isShowingCollapsedHeader: Bool {
        !isActive && showsCollapsedHeader
    }

    private var topBarHeight: CGFloat {
        isShowingCollapsedHeader
            ? collapsedPlayerHeight
            : DeckStyle.cardLabelHitHeight
    }
}
#endif
