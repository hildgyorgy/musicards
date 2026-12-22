//
//  DeckCard.swift
//

import Foundation

struct DeckCard<ID: Hashable>: Identifiable {
    let id: ID
    let slotIndex: Int
    let cardLabel: String
    var scrollsHeaderInCompactLayout = false
    var scrollsHeaderAtAccessibilitySizes = false
    var usesTightHeaderSpacing = false
}
