# Music data, matching and persistence

Verified against source: 2026-12-05. Relevant code: `MusiCards/Models/`,
`Services/Classical*`, `LibraryAccess/`, `LocalLibrary/`, `RemoteLibrary/`,
`Playback/PlaybackModels.swift` and `Shared/MusicLibraryIndex/`.

## Identities must stay distinct

| Entity | Meaning in MusiCards |
| --- | --- |
| Release | A particular edition; canonical viewer and library availability identity |
| Release group | Groups editions of a release; used for discography/versions, not proof a particular edition is owned |
| Medium | A disc/layer within a release; position and format matter for playable track matching |
| Release track | A particular track occurrence on an edition/medium; distinct from the recording |
| Recording | The recorded performance reused across editions or track occurrences |
| Artist / artist credit | Entity identity versus credited name/join phrases; collaborations are not comma-separated guesses |
| Work | Composition and part/movement relationships behind classical presentation |
| Label / label info | Label entity plus the release's catalogue information |
| Relations | Source credits such as creators, performers and technical roles; retain role semantics |

The decoded `MB*` models represent API responses. Search rows, grouped classical
tracks and credit pages are purpose-built projections for listeners, not another
copy of the MusicBrainz database. Missing source data stays missing; do not invent
relationships, edition ownership, output formats or credits.

## Matching the user's files

- Exact Release MBID establishes edition availability. Album/artist-title equality
  alone must never create a blue play symbol or resolve a discography arrow.
- Local lookup prioritizes release-track MBID within the release. Recording-MBID
  fallback is only for permitted legacy/incomplete cases; ambiguous occurrences
  are rejected. Preserve the hybrid CD/SACD layer and repeated-recording tests.
- Navidrome provides recording IDs and album membership. Matching also uses disc
  and track positions where available; the unique-recording fallback excludes
  positional/duplicate ambiguity. See `NavidromeLibraryProvider.matchedSong`.
  When several Navidrome albums share a Release MBID, MusiCards chooses one
  album that covers every candidate's verified playable tracks. A known position
  must match exactly. Equivalent copies are ordered by Navidrome album ID.
- Artist credits resolve through actual identities/credits; do not split combined
  names on commas or select the first fuzzy search result.
- Artist search deduplicates MusicBrainz rows by artist MBID. A library credit
  stays separate until its cached release credits identify a single artist; a
  matching MusicBrainz row can then take its library-first position.
- In My Library, artist discography also includes groups from owned editions
  whose MusicBrainz release credits contain the selected artist's MBID. Release
  Versions reuses verified release-to-group membership to promote owned editions
  even when the group title or artist credit differs from the catalog text.
  Discography takes types and first-release dates from release-group metadata.
  When those fields are missing, it can enrich visible groups using exact
  Release Group MBIDs. The date of an owned edition does not replace the first
  release date of its group.
- Picard is the supported tagging workflow. The technical contract is the required
  identifiers in tags/index/catalog, not a check of which tagger wrote the file.

## The shared library index

`library.json` is a JSON array of album objects. `album_mbid` identifies the
release; `folder_path` plus each track's `filename` are relative asset paths.
`track_mbid` means recording MBID; `release_track_mbid` means track occurrence.
Optional metadata includes codec, depth, rate, bitrate, channels, size and timestamps.
The generators emit cache revision 3 with the existing JSON fields. Revision 2
manifests remain importable; regeneration rereads their tags to refresh grouping.

MusiCards for Mac, Sync and `Tools/generate_library.py` generate this interoperable
index. iOS imports it and never scans the whole folder to create one. Navidrome
needs no manifest. Generation is incremental and writes safely; import rejects
paths escaping the selected root. Do not replace original access URLs/bookmarks
with prettified paths shown in UI. A folder may yield several album objects, one
per Release MBID. Files missing that tag are listed and omitted individually.

Native generation rescans folders with duplicate cached entries for the same
release or file path. Import coalesces identical entries for the same relative
path and reports conflicts before updating the current library.
If audio metadata cannot be read, native generation skips the affected file and
continues with readable tracks. MusiCards shows missing-tag and unreadable-file
paths under View skipped audio files on Home. Sync lists them in its progress report.
The native indexer runs each metadata read in a bundled macOS helper process.
The per-file deadline is 45 seconds. A timeout stops the helper, reports the
relative path and frees the scan slot. Cancellation stops pending workers
before the index can be published.

## Playback projections

`PlaybackTrack` carries display identity/metadata; `PlaybackSource` represents a
local file, a remote asset, or a provider-owned unresolved reference.
`PlaybackQueueItem` combines them without conflating file and MusicBrainz identity.
`ReleasePlaybackQueueBuilder` preserves release/medium order and selected offset.
Source resolution is lazy for ordinary playback; album handoff resolves the
contiguous release's assets without changing the selected logical track.

The renderer reports its current Navidrome song ID through TrackURI. The provider
can reconstruct an album queue around that song. Controller adoption checks the
latest transport before committing; it does not mean the user browsed that release.
Late cover data updates matching queue items, preserving IDs and transport state.

## Durable storage and migration boundaries

| Storage | Owns | Rules |
| --- | --- | --- |
| SwiftData local records | Imported roots, bookmarks, indexed audio-file metadata | Preserve original access identity; current store has an in-memory fallback on persistent-container failure, not an explicit schema migration plan |
| UserDefaults | UI preferences, recents, active-source/profile metadata | Preserve established keys or implement migration |
| Keychain | Active and saved-profile passwords | Saved editor-profile UUID and verified active credential UUID are deliberately separate |
| RecentContentCache | Version-1 disk snapshots for recent releases/artists | Cache schema is separate from index version; unknown cache version is not an asset migration |
| CoverArtCache | Bounded images and coalesced in-flight requests | Memory cache, not a durable library or guarantee of artwork availability |
| Navidrome provider | Current catalog/availability snapshots | Invalidate on verified connection revision. Revalidate cached track details on use after a successful catalog reload |

Saved SOURCE profiles migrate an older single verified connection once. Malformed
saved-profile data is retained rather than silently overwritten. Save/select/delete
are editor actions; Connect verifies/activates. Disconnect preserves saved profiles.
CarPlay tracks explicit connection activation independently of catalog endpoint
revisions so a pending album request cannot cross verified Navidrome profiles.
Navidrome library queue entries retain an exact release-track matching identity
and their server profile ID. Preparation can resolve a new Navidrome song ID
after a rescan using the same recording and position rules as the Tracks card.
Before changing persistence, inspect current keys/Codable models and upgrade tests.
Do not treat cache deletion as a migration strategy for user configuration.
