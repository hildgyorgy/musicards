//
//  SearchArtistRow.swift
//  MusiCards
//
//  Created by Hild György on 2026. 04. 08..
//

import Foundation

struct SearchArtistRow: Identifiable, Codable {
    let id: String
    let name: String
    let lifeSpan: String
    private(set) var disambiguation: String? = nil
    /// The artist query that produced a library credit, which may name several artists.
    let librarySearchTerm: String?

    private enum CodingKeys: String, CodingKey {
        case id, name, lifeSpan, librarySearchTerm
    }

    nonisolated init(
        id: String, name: String, lifeSpan: String,
        librarySearchTerm: String? = nil, disambiguation: String? = nil
    ) {
        self.id = id
        self.name = name
        self.lifeSpan = lifeSpan
        self.librarySearchTerm = librarySearchTerm
        self.disambiguation = disambiguation
    }

    var isLibraryCredit: Bool { id.hasPrefix("library-artist-") }
}
