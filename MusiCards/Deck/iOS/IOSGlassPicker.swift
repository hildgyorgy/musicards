#if os(iOS)
import SwiftUI

struct IOSGlassPicker<Choice: Equatable>: View {
    let first: (title: String, value: Choice)
    let second: (title: String, value: Choice)
    @Binding var selection: Choice
    var isSecondEnabled = true
    @GestureState private var dragOffset: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            let itemWidth = geometry.size.width / 2
            let selectedOffset = selection == first.value ? 0 : itemWidth
            let maximumOffset = isSecondEnabled ? itemWidth : selectedOffset
            ZStack(alignment: .leading) {
                Color.clear
                    .frame(width: itemWidth, height: 42)
                    .glassEffect(.regular.tint(.blue.opacity(0.18)), in: Capsule())
                    .offset(x: min(max(selectedOffset + dragOffset, 0), maximumOffset))
                HStack(spacing: 0) {
                    choice(first)
                    choice(second).disabled(!isSecondEnabled)
                }
            }
            .animation(.snappy, value: selection)
            .simultaneousGesture(
                DragGesture(minimumDistance: 4)
                    .updating($dragOffset) { value, offset, _ in offset = value.translation.width }
                    .onEnded { value in
                        let destination = selectedOffset + value.predictedEndTranslation.width
                        if destination < itemWidth / 2 {
                            choose(first.value)
                        } else if isSecondEnabled {
                            choose(second.value)
                        }
                    }
            )
        }
        .frame(height: 42)
    }

    private func choice(_ option: (title: String, value: Choice)) -> some View {
        Button {
            choose(option.value)
        } label: {
            Text(option.title)
                .foregroundStyle(selection == option.value ? Color.blue : Color.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 42)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(selection == option.value ? "Selected" : "Not selected")
    }

    private func choose(_ value: Choice) {
        withAnimation(.snappy) { selection = value }
    }
}
#endif
