import SwiftUI

extension View {
    func deckHeaderAccessibility(
        label: String,
        isExpanded: Bool,
        onActivate: @escaping () -> Void
    ) -> some View {
        accessibilityRepresentation {
            Button(action: onActivate) {
                Text(label)
            }
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
        }
    }
}
