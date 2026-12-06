import Foundation

/// A browse/search snapshot of the active source's MusicBrainz-linked releases.
/// The catalog only has artist credit names, so grouping describes those credits
/// and does not infer a MusicBrainz artist ID.
nonisolated struct CarPlayLibraryCatalog: Equatable, Sendable {
    struct Artist: Equatable, Sendable {
        let key: String
        let name: String
        let albumCount: Int
    }

    enum Item: Equatable, Sendable {
        case artist(Artist)
        case album(LibraryCatalogRelease)
    }

    let albums: [LibraryCatalogRelease]
    let artists: [Artist]
    private let albumsByArtist: [String: [LibraryCatalogRelease]]
    private let artistsByKey: [String: Artist]

    init(_ releases: [LibraryCatalogRelease] = []) {
        // Keep album metadata only. Opening a Navidrome album can enrich its
        // track index, which is not part of this snapshot or its search results.
        albums = releases.filter { MBIdentifiers.isMBID($0.releaseID) }.map {
            LibraryCatalogRelease(
                releaseID: $0.releaseID, title: $0.title, artistName: $0.artistName,
                date: $0.date, country: $0.country, label: $0.label, format: $0.format
            )
        }.sorted {
            let artistOrder = $0.artistName.localizedStandardCompare($1.artistName)
            if artistOrder != .orderedSame { return artistOrder == .orderedAscending }
            let titleOrder = $0.title.localizedStandardCompare($1.title)
            if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
            return $0.releaseID < $1.releaseID
        }

        albumsByArtist = Dictionary(grouping: albums) { Self.artistKey($0.artistName) }
        artists = albumsByArtist.compactMap { key, albums in
            guard !key.isEmpty, let first = albums.first else { return nil }
            return Artist(key: key, name: first.artistName, albumCount: albums.count)
        }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.key < $1.key : order == .orderedAscending
        }
        artistsByKey = Dictionary(uniqueKeysWithValues: artists.map { ($0.key, $0) })
    }

    func albums(for artist: Artist) -> [LibraryCatalogRelease] {
        albumsByArtist[artist.key] ?? []
    }

    func search(_ text: String, limit: Int = .max) -> [Item] {
        guard limit > 0 else { return [] }
        let query = LibraryCatalogQuery.fromUserInput(text)
        switch query {
        case .artists(let term):
            guard !LibraryCatalogSearch.normalizedText(term).isEmpty else { return [] }
            var seen = Set<String>()
            let matches: [Item] = LibraryCatalogSearch.search(albums, query: query, limit: .max)
                .compactMap { album in
                    let key = Self.artistKey(album.artistName)
                    guard seen.insert(key).inserted, let artist = artistsByKey[key] else { return nil }
                    return .artist(artist)
                }
            let releases = LibraryCatalogSearch.search(
                albums, query: .releases(artist: nil, text: term), limit: limit
            ).map(Item.album)
            // Surface both kinds of result even when an artist query is broad.
            let leadingArtists = min(3, max(1, limit / 3))
            return Array((matches.prefix(leadingArtists) + releases + matches.dropFirst(leadingArtists)).prefix(limit))
        case .releases, .releaseID, .all:
            return LibraryCatalogSearch.search(albums, query: query, limit: limit).map(Item.album)
        }
    }

    private static func artistKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}
