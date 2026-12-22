import SwiftUI

struct DeckContentScrollView<Content: View>: View {
    @ViewBuilder let content: () -> Content

    #if os(iOS)
    @Environment(\.deckScrollsWholeCard) private var deckScrollsWholeCard
    #endif

    var body: some View {
        #if os(iOS)
        if deckScrollsWholeCard {
            content()
        } else {
            ScrollView(content: content)
        }
        #else
        ScrollView(content: content)
        #endif
    }
}
