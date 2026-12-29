# Architecture and platform boundaries

Verified against source: 2026-12-05. Current release state belongs in
[the handoff](HANDOFF.md); playback invariants in
[PLAYER_ARCHITECTURE.md](../PLAYER_ARCHITECTURE.md).

## Composition and state

`MusiCards/App/CardsApp.swift` is the SwiftUI entry point and owns the shared app
model. `ContentView.swift` supplies content/header builders to the platform deck;
the iOS CarPlay scene delegate uses the same model for playback.
`MusiCardsAppModel` composes services and owns deck navigation. Its properties
expose the observable state of the release, artist, recents and iOS discovery
models. A playback starter prepares queues for the shared controller.

| Boundary | Source / responsibility |
| --- | --- |
| App navigation | `App/MusiCardsAppModel.swift`: deck selection, activation generations and lazy playback context |
| Release and artist browsing | `App/ReleaseModel.swift`, `App/ArtistModel.swift`: requests, selection state and cancellation |
| Recents and discovery | `App/RecentsStore.swift`, `App/DiscoveryModel.swift`: history and iOS recognition/Now Playing |
| Playback start | `App/PlaybackStarter.swift`: queue preparation for track, album and CarPlay requests |
| Search | `ViewModels/SearchViewModel.swift`: search origin/scope, paging, library-first merging |
| MusicBrainz | `Services/MusicBrainzService.swift`: requests, limiter, retries, Wikipedia discovery |
| Library abstraction | `LibraryAccess/LibraryProvider.swift`, `LibraryManager.swift`: active provider and matching |
| Local library | `LocalLibrary/`: persistent import, root access, lookup; shared index code under `Shared/MusicLibraryIndex/` |
| Remote connection | `RemoteLibrary/`: connection/profile state, credentials, catalog API and ranged media I/O |
| Playback state | `Playback/PlaybackController.swift`: logical queue, commands, cancellation/generations |
| Routing | `Playback/OutputRoutingPlaybackEngine.swift`: explicit system/renderer route |
| Native audio | `AudioUnitPlaybackCore.swift`, platform engines, decoders and C renderer under `Playback/` |
| Renderer control | `Playback/UPnP/`: discovery, endpoint policy, SOAP, playlist handoff and observation |
| Presentation | `Cards/`, `Deck/`, `Playback/*View.swift`; design constants in `Styles/AppStyle.swift` and platform DeckStyle files |
| Cache/detail state | `Services/CoverArtCache.swift`, `RecentContentCache.swift`, `TrackDetailStore.swift`, `ClassicalMetadataStore.swift` |

Paths in the table are relative to `MusiCards/` unless explicitly rooted elsewhere.

## Two independent selections

The browsed release/artist and the actual playback queue are different state.
A user can explore an unrelated release while the Player follows the selected
renderer. Playback adoption may preload release/artist context lazily only when
it does not replace an unrelated browsing selection. Player artwork is loaded
independently and patches matching queue metadata without preparing audio again.
The expanded Player retains one decoded cover keyed by its artwork data. When
the payload changes, including when a cover arrives late, it refreshes the bitmap
independently of transport progress.
The Tracks card observes a deduplicated playback snapshot containing the current
track identifiers and whether playback is active. Position, signal level and
artwork updates stay on the playback surfaces that display them.

## Async work and errors

App targets have Swift 6 MainActor default isolation. UI models use observable
state; independent parsing/value types opt out deliberately. Actors serialize
shared caches and the MusicBrainz limiter. Blocking file work/decoding belongs
outside the UI actor. Task cancellation alone is not sufficient: generation and
identity checks after awaits stop stale loads, seeks, catalog refreshes and
renderer lookups from overwriting newer user intent.

Classical composer headers resolve Recording MBIDs to Work MBIDs. The headers
and expanded track credits share in-flight and successful work lookups for the
app session. A cancelled Tracks view stops its preload pass. Returning to the
release or choosing Retry composer credits can retry a failed lookup.

Failures retain their domain meaning: no-results is not a network failure,
cancellation is not an error, unavailable endpoints are not successful saved
connections, and renderer polling failure is not proof the music stopped.
Successful reconnects resynchronize actual state without resetting transport.

## Persistence and caches

See [Data model](DATA_MODEL.md) for ownership and migration boundaries. In brief:
SwiftData stores imported local lookup records/bookmarks; defaults hold settings,
recents and saved profile metadata; Keychain holds passwords. Recent metadata has
a versioned disk cache; cover images have a bounded memory cache with shared
in-flight work. Navidrome catalog snapshots are provider-owned and invalidate
when the verified connection revision changes, not merely when an editor field
changes. Do not introduce a second cache/provider to bypass these boundaries.

## Platform differences

- Shared SwiftUI content sits in the iOS stacked deck and macOS accordion/window
  implementations under `Deck/iOS/` and `Deck/macOS/`.
- iPad and supported fold/side-rail phone layouts reuse `SideMeterDeckLayout`;
  conventional phones retain their deck. Fold APIs are availability-gated.
  iPad/fold windows rotate; conventional iPhones retain portrait orientations.
- `IOSSystemPlaybackEngine` owns AVAudioSession policy; `MacSystemPlaybackEngine`
  owns Core Audio device policy. System output follows the OS-selected route.
- Platform Now Playing integration is in `PlatformNowPlayingCoordinator`.
  The CarPlay audio scene uses `CarPlayLibraryCatalog` for Albums and Artists
  browsing and iOS 27 native search. It opens the system Now Playing template
  through the shared playback controller. Album selection leaves phone browsing
  independent, and CarPlay playback uses system output.
  Optional camera/Shazam/Apple Music recognition follows platform availability.
  `AppleMusicReleaseLookup` owns iOS system music notifications and the release
  lookup. It discards superseded responses before publishing the Search card's
  Apple Music result. The deck observes `SearchViewModel` directly for its label.
- The watchOS companion uses the iPhone's shared Player. The iOS app delegate
  starts `WatchPlaybackCoordinator`, which publishes the current queue item
  and accepts immediate commands for that item. Credits come from
  `TrackDetailStore` using the active item's recording MBID. The latest
  snapshot goes through Watch Connectivity application context. Interactive
  requests return a snapshot and the Watch discards older updates. The Watch
  receives display metadata and an opaque identifier scoped to the active track.
  The phone downsamples the current playback artwork once per image and sends
  a bounded JPEG thumbnail. Late artwork refreshes the snapshot for that item.
  Progress advances locally from a sampled position and time. The phone
  corrects drift while the Watch is reachable and validates the track identifier,
  duration and seek support before forwarding a seek to the existing controller.
  The phone keeps ownership of source, output and renderer state.
- Main-app folder access is sandbox/bookmark based. Sync is intentionally a
  separate, non-sandboxed macOS utility; do not copy its permissions to MusiCards.
- Signing, deployment targets and usage descriptions are in [Release](RELEASE.md).

## Sync and neighboring projects

Sync has its own app entry point, observable `SyncViewModel`, native views,
`SyncEngine` process boundary and deterministic parsers. It shares the index
format/generator, not playback state. Its detailed map is in
[the Sync guide](<MusiCards Sync/MusiCards-Sync_base_info.md>).
MusicBrainz Explorer and MusiRenderer are external peers using protocols, not
additional modules that should be reorganized in this repository.
