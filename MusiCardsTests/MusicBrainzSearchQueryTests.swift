import XCTest
@testable import MusiCards

final class MusicBrainzSearchQueryTests: XCTestCase {
    @MainActor
    func testReleaseGroupBrowseDecodesMediaWithoutRequestingRecordings() async throws {
        let group = "4c98076a-5408-4cf4-aede-f5c666df3b02"
        // Fields used by the app from the live Become Desert browse response.
        let fixture = Data("""
        {"releases":[
          {"id":"05980704-ca5b-471a-8abd-a6dcf4f8eec6","title":"Become Desert",
           "artist-credit":[{"name":"John Luther Adams"}],
           "label-info":[{"label":{"name":"Cantaloupe Music"}}],
           "media":[{"format":"CD","track-count":1},{"format":"DVD-Video","track-count":1}]},
          {"id":"987f3e2d-22a6-4a4f-b840-c80c26b8b91a","title":"Become Desert",
           "media":[{"format":"Digital Media","track-count":1}]}
        ]}
        """.utf8)
        let service = MusicBrainzService(
            rateLimiter: RateLimiter(minimumInterval: 0), retryDelays: [],
            requestExecutor: { request in
                let url = try XCTUnwrap(request.url)
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                XCTAssertEqual(query?.first { $0.name == "release-group" }?.value, group)
                XCTAssertEqual(query?.first { $0.name == "inc" }?.value, "artist-credits+labels+media")
                return (fixture, try XCTUnwrap(HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: nil, headerFields: nil
                )))
            }
        )

        let result = try await service.fetchReleasesForReleaseGroup(id: group, limit: 25, offset: 0)
        XCTAssertEqual(result.releases.map { $0.media?.compactMap(\.format) }, [
            ["CD", "DVD-Video"], ["Digital Media"]
        ])
        XCTAssertEqual(result.releases.first?.artistCredit?.first?.name, "John Luther Adams")
        XCTAssertEqual(result.releases.first?.labelInfo?.first?.label?.name, "Cantaloupe Music")
        XCTAssertFalse(result.hasMore)
    }

    func testRateLimitAppliesOnlyToMusicBrainzHosts() throws {
        XCTAssertTrue(
            MusicBrainzService.requiresMusicBrainzRateLimit(
                try XCTUnwrap(URL(string: "https://musicbrainz.org/ws/2/artist"))
            )
        )
        XCTAssertTrue(
            MusicBrainzService.requiresMusicBrainzRateLimit(
                try XCTUnwrap(URL(string: "https://beta.musicbrainz.org/ws/2/artist"))
            )
        )
        XCTAssertFalse(
            MusicBrainzService.requiresMusicBrainzRateLimit(
                try XCTUnwrap(URL(string: "https://www.wikidata.org/wiki/Q1"))
            )
        )
        XCTAssertFalse(
            MusicBrainzService.requiresMusicBrainzRateLimit(
                try XCTUnwrap(URL(string: "https://de.wikipedia.org/api/rest_v1/page/summary/Test"))
            )
        )
    }

    func testCommaSearchKeepsArtistAndReleaseFields() {
        XCTAssertEqual(
            MusicBrainzService.releaseSearchQuery(
                from: "Patricia Barber, Verse"
            ),
            "artist:(Patricia Barber) AND release:(Verse)"
        )
    }

    func testMultiwordReleaseSearchRequiresEveryWord() {
        XCTAssertEqual(
            MusicBrainzService.releaseSearchQuery(from: "Kind of Blue"),
            "\"Kind\" AND \"of\" AND \"Blue\""
        )
    }

    func testLucenePunctuationIsEscaped() {
        XCTAssertEqual(
            MusicBrainzService.releaseSearchQuery(from: "AC/DC: Live"),
            "\"AC/DC:\" AND \"Live\""
        )
        XCTAssertEqual(
            MusicBrainzService.luceneEscapedText("AC/DC (Live)"),
            "AC\\/DC \\(Live\\)"
        )
    }

    func testQuotedWordEscapesEmbeddedQuote() {
        XCTAssertEqual(
            MusicBrainzService.releaseSearchQuery(from: "Miles \"Electric\""),
            "\"Miles\" AND \"\\\"Electric\\\"\""
        )
    }

    func testExactReleaseGroupValidationQueryPreservesLuceneFields() {
        let query = "rgid:11111111-1111-1111-1111-111111111111 AND (reid:22222222-2222-2222-2222-222222222222)"

        XCTAssertEqual(MusicBrainzService.releaseSearchQuery(from: query), query)
    }

    func testWikipediaSummaryURLTreatsSlashAsTitleContent() {
        XCTAssertEqual(
            MusicBrainzService.wikipediaSummaryURL(for: "AC/DC")?.absoluteString,
            "https://en.wikipedia.org/api/rest_v1/page/summary/AC%2FDC"
        )
    }

    func testWikipediaSummaryURLDoesNotInterpretQueryOrFragmentCharacters() {
        XCTAssertEqual(
            MusicBrainzService.wikipediaSummaryURL(for: "Who? #1")?.absoluteString,
            "https://en.wikipedia.org/api/rest_v1/page/summary/Who%3F_%231"
        )
    }

    func testWikipediaLanguagePreferenceUsesEnglishThenArtistThenFallback() {
        XCTAssertEqual(
            MusicBrainzService.preferredWikipediaLanguage(
                availableLanguages: ["de", "en", "hu"],
                nativeLanguages: ["de"],
                preferredLanguages: ["hu-HU"]
            ),
            "en"
        )
        XCTAssertEqual(
            MusicBrainzService.preferredWikipediaLanguage(
                availableLanguages: ["de", "es", "hu"],
                nativeLanguages: ["es"],
                preferredLanguages: ["hu-HU"]
            ),
            "es"
        )
        XCTAssertEqual(
            MusicBrainzService.preferredWikipediaLanguage(
                availableLanguages: ["de", "hu"],
                nativeLanguages: ["es"],
                preferredLanguages: ["hu-HU"]
            ),
            "hu"
        )
        XCTAssertEqual(
            MusicBrainzService.preferredWikipediaLanguage(
                availableLanguages: ["es"],
                preferredLanguages: ["hu-HU"]
            ),
            "es"
        )
        XCTAssertEqual(
            MusicBrainzService.preferredWikipediaLanguage(
                availableLanguages: ["de", "simple"],
                preferredLanguages: ["hu-HU"]
            ),
            "simple"
        )
        XCTAssertEqual(
            MusicBrainzService.preferredWikipediaLanguage(
                availableLanguages: ["fr", "de"],
                preferredLanguages: ["hu-HU"]
            ),
            "de"
        )
    }

    func testWikidataNativeLanguageResolvesToWikipediaLanguageCode() {
        let artist: [String: Any] = [
            "claims": [
                "P103": [
                    [
                        "rank": "normal",
                        "mainsnak": [
                            "datavalue": ["value": ["id": "Q1321"]]
                        ]
                    ]
                ]
            ]
        ]
        let languages: [String: Any] = [
            "entities": [
                "Q1321": [
                    "claims": [
                        "P424": [
                            [
                                "rank": "normal",
                                "mainsnak": [
                                    "datavalue": ["value": "es"]
                                ]
                            ]
                        ]
                    ]
                ]
            ]
        ]

        let ids = MusicBrainzService.nativeLanguageItemIDs(in: artist)
        XCTAssertEqual(ids, ["Q1321"])
        XCTAssertEqual(
            MusicBrainzService.wikimediaLanguageCodes(
                in: languages,
                for: ids
            ),
            ["es"]
        )
    }

    @MainActor
    func testWikipediaSummarySelectsArtistLanguageWhenEnglishIsMissing()
        async throws {
        let artistData = Data("""
        {"entities":{"Q999":{"claims":{"P103":[{"rank":"normal","mainsnak":{"datavalue":{"value":{"id":"Q1321"}}}}]},"sitelinks":{"eswiki":{"title":"Artista","url":"https://es.wikipedia.org/wiki/Artista"},"frwiki":{"title":"Artiste","url":"https://fr.wikipedia.org/wiki/Artiste"}}}}}
        """.utf8)
        let languageData = Data("""
        {"entities":{"Q1321":{"claims":{"P424":[{"rank":"normal","mainsnak":{"datavalue":{"value":"es"}}}]}}}}
        """.utf8)
        let summaryData = Data("""
        {"extract":"Spanish artist biography"}
        """.utf8)
        let service = MusicBrainzService(
            rateLimiter: RateLimiter(minimumInterval: 0),
            retryDelays: [],
            requestExecutor: { request in
                let url = try XCTUnwrap(request.url)
                let data: Data
                if url.path.contains("Special:EntityData/Q999.json") {
                    data = artistData
                } else if url.path == "/w/api.php" {
                    data = languageData
                } else if url.host == "es.wikipedia.org" {
                    data = summaryData
                } else {
                    throw URLError(.badURL)
                }
                return (
                    data,
                    try XCTUnwrap(HTTPURLResponse(
                        url: url,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: nil
                    ))
                )
            }
        )

        let summary = try await service.fetchWikipediaSummary(
            from: try XCTUnwrap(URL(string: "https://www.wikidata.org/wiki/Q999"))
        )
        XCTAssertEqual(summary?.languageCode, "es")
        XCTAssertEqual(summary?.extract, "Spanish artist biography")
        XCTAssertEqual(
            summary?.pageURL.absoluteString,
            "https://es.wikipedia.org/wiki/Artista"
        )
    }

    @MainActor
    func testReleaseGroupMetadataSearchUsesExactGroupIDsAndDecodesFirstReleaseDate() async throws {
        let ids = ["00000000-0000-0000-0000-000000000001", "00000000-0000-0000-0000-000000000002"]
        let service = MusicBrainzService(
            rateLimiter: RateLimiter(minimumInterval: 0), retryDelays: [], requestExecutor: { request in
                let url = try XCTUnwrap(request.url)
                XCTAssertEqual(url.path, "/ws/2/release-group")
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                XCTAssertEqual(query?.first { $0.name == "query" }?.value, "rgid:\(ids[0]) OR rgid:\(ids[1])")
                let data = Data("""
                {"count":1,"release-groups":[{"id":"\(ids[0])","title":"Album",
                "primary-type":"Album","secondary-types":["Live"],"first-release-date":"1987-06"}]}
                """.utf8)
                return (data, try XCTUnwrap(HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: nil, headerFields: nil
                )))
            }
        )

        let groups = try await service.searchReleaseGroups(ids: ids)
        XCTAssertEqual(groups.map(\.id), [ids[0]])
        XCTAssertEqual(groups.first?.firstReleaseDate, "1987-06")
        XCTAssertEqual(groups.first?.secondaryTypes, ["Live"])
    }

    func testWikipediaURLsUseSelectedLanguage() {
        XCTAssertEqual(
            MusicBrainzService.wikipediaSummaryURL(
                for: "[re:jazz]",
                languageCode: "de"
            )?.absoluteString,
            "https://de.wikipedia.org/api/rest_v1/page/summary/%5Bre:jazz%5D"
        )
        XCTAssertEqual(
            MusicBrainzService.wikipediaPageURL(
                for: "[re:jazz]",
                languageCode: "de"
            )?.absoluteString,
            "https://de.wikipedia.org/wiki/%5Bre:jazz%5D"
        )
    }
}
