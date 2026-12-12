#if os(macOS)
import SwiftUI

struct MacGlassPicker<Selection: Equatable>: View {
    let title: LocalizedStringKey
    let first: (title: LocalizedStringKey, value: Selection)
    let second: (title: LocalizedStringKey, value: Selection)
    @Binding var selection: Selection
    var isSecondEnabled = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let segmentWidth = geometry.size.width / 2
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.blue.opacity(0.08))
                    .frame(width: segmentWidth)
                    .glassEffect(.regular.tint(.blue.opacity(0.18)), in: Capsule())
                    .offset(x: selection == first.value ? 0 : segmentWidth)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                HStack(spacing: 0) {
                    choice(first.title, value: first.value)
                    choice(second.title, value: second.value)
                        .disabled(!isSecondEnabled)
                }
            }
        }
        .frame(maxWidth: 280)
        .frame(height: 34)
        .animation(reduceMotion ? nil : .snappy, value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(title))
    }

    private func choice(_ title: LocalizedStringKey, value: Selection) -> some View {
        Button {
            selection = value
        } label: {
            Text(title)
                .foregroundStyle(selection == value ? Color.blue : Color.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selection == value ? .isSelected : [])
    }
}
#endif
