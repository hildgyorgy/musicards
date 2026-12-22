import SwiftUI

struct InlineWrapLayout: Layout {
    let spacing: CGFloat
    let lineSpacing: CGFloat

    init(spacing: CGFloat = 0, lineSpacing: CGFloat = 0) {
        self.spacing = spacing
        self.lineSpacing = lineSpacing
    }

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let maxWidth = proposal.width ?? .infinity

        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var lineHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(
                ProposedViewSize(width: maxWidth, height: nil)
            )

            if currentX > 0, currentX + size.width > maxWidth {
                usedWidth = max(usedWidth, currentX)
                currentX = 0
                currentY += lineHeight + lineSpacing
                lineHeight = 0
            }

            currentX += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }

        usedWidth = max(usedWidth, currentX)
        let totalHeight = currentY + lineHeight

        return CGSize(width: usedWidth, height: totalHeight)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let maxWidth = bounds.width

        var currentX = bounds.minX
        var currentY = bounds.minY
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(
                ProposedViewSize(width: maxWidth, height: nil)
            )

            if currentX > bounds.minX,
                currentX + size.width > bounds.minX + maxWidth
            {
                currentX = bounds.minX
                currentY += lineHeight + lineSpacing
                lineHeight = 0
            }

            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                proposal: ProposedViewSize(
                    width: size.width,
                    height: size.height
                )
            )

            currentX += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
struct ColonAlignedRowLayout: Layout {
    let colonWidth: CGFloat

    init(colonWidth: CGFloat = 10) {
        self.colonWidth = colonWidth
    }

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        guard subviews.count == 3 else { return .zero }

        let totalWidth = proposal.width ?? 0
        let sideWidth = max((totalWidth - colonWidth) / 2, 0)

        let leftSize = subviews[0].sizeThatFits(
            ProposedViewSize(width: sideWidth, height: nil)
        )
        let colonSize = subviews[1].sizeThatFits(
            ProposedViewSize(width: colonWidth, height: nil)
        )
        let rightSize = subviews[2].sizeThatFits(
            ProposedViewSize(width: sideWidth, height: nil)
        )

        let height = max(leftSize.height, colonSize.height, rightSize.height)

        return CGSize(width: totalWidth, height: height)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard subviews.count == 3 else { return }

        let sideWidth = max((bounds.width - colonWidth) / 2, 0)

        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: sideWidth, height: bounds.height)
        )

        subviews[1].place(
            at: CGPoint(x: bounds.minX + sideWidth, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: colonWidth, height: bounds.height)
        )

        subviews[2].place(
            at: CGPoint(
                x: bounds.minX + sideWidth + colonWidth,
                y: bounds.minY
            ),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: sideWidth, height: bounds.height)
        )
    }
}
