import AppKit
import XCTest
@testable import MusiCards

@MainActor
final class MacDeckCommandsTests: XCTestCase {
    func testPlayerMenuShortcutSelectsPlayerFromSearch() throws {
        XCTAssertTrue(HostedTestProcess.isRunning)
        let original = HostedDeckCommands.selection
        defer { HostedDeckCommands.selection = original }
        HostedDeckCommands.selection = DeckSelection(activeID: .search, activeSlotIndex: MusiCardID.search.slotIndex)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        defer { window.orderOut(nil) }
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
        XCTAssertEqual(HostedDeckCommands.selection.activeID, .player)
        XCTAssertEqual(HostedDeckCommands.selection.activeSlotIndex, MusiCardID.player.slotIndex)
    }
}
