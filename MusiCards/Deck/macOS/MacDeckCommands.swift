#if os(macOS)
import SwiftUI

struct MacDeckCommands: Commands {
    @Binding var selection: DeckSelection<MusiCardID>

    var body: some Commands {
        CommandMenu("Cards") {
            ForEach(MusiCardID.allCases) { card in
                Button(title(for: card)) {
                    withAnimation(DeckStyle.animation) {
                        selection = DeckSelection(activeID: card, activeSlotIndex: card.slotIndex)
                    }
                }
                .keyboardShortcut(String(card.slotIndex + 1).first.map { KeyboardShortcut(KeyEquivalent($0)) })
            }
        }
    }

    private func title(for card: MusiCardID) -> String {
        switch card {
        case .home: "Home"
        case .search: "Search"
        case .release: "Release"
        case .tracks: "Tracks"
        case .artist: "Artist & Discography"
        case .player: "Player"
        }
    }
}
#endif
