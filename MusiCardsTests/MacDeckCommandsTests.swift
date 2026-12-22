import AppKit
import XCTest
@testable import MusiCards

@MainActor
final class MacDeckCommandsTests: XCTestCase {
    func testPlayerMenuShortcutSelectsPlayerFromSearch() throws {
        let model = SharedMusiCardsModel.instance
        let original = model.deckSelection
        defer { model.deckSelection = original }
        model.deckSelection = DeckSelection(activeID: .search, activeSlotIndex: MusiCardID.search.slotIndex)

        let window = try XCTUnwrap(NSApp.windows.first(where: \.isVisible))
        window.makeKeyAndOrderFront(nil)
        let mainMenu = try XCTUnwrap(NSApp.mainMenu)
        let cards = try XCTUnwrap(mainMenu.item(withTitle: "Cards")?.submenu)
        cards.update()
        let player = try XCTUnwrap(cards.item(withTitle: "Player"))
        XCTAssertEqual(player.keyEquivalent, "6")
        XCTAssertEqual(player.keyEquivalentModifierMask, [.command])

        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "6",
            charactersIgnoringModifiers: "6", isARepeat: false, keyCode: 22
        ))
        XCTAssertTrue(mainMenu.performKeyEquivalent(with: event))
        XCTAssertEqual(model.deckSelection.activeID, .player)
        XCTAssertEqual(model.deckSelection.activeSlotIndex, MusiCardID.player.slotIndex)
    }
}
