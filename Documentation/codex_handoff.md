# MusiCards — current handoff

Updated: **2026-12-22**. Read [AGENTS.md](../AGENTS.md) and [README.md](../README.md)
first. This file is the current snapshot, not a development diary. Replace stale
statements rather than appending another contradictory checkpoint.

## Checkout and release identity

- The latest verified commit on GitHub `main` is `b9bdbe8`. Debug signing is
  automatic, and the owner confirmed an iPad Run. macOS Release uses automatic
  signing. iOS Release uses manual signing with the `MusiCards App Store` profile and
  `iPhone Distribution` identity setting.
- On 2026-12-12, a local macOS Release archive (2.5/14) succeeded with automatic
  development signing. The archived app is arm64 and passed strict signature
  verification. Distribution validation and upload were not run.
- Project settings: **MusiCards 2.6 / build 15**; **Sync 1.0 / build 2**.
  Do not reset these from older screenshots or archive notes.
- Both apps are established working products. The owner refers to v2.5 as the
  most recent App Store upload; its exact build/commit and Store availability
  were not verified here. Project version is not publication evidence.
- Repository memory is now organized: README/AGENTS entry, this current snapshot,
  focused topic docs and marked history. Local links/configuration are checked;
  see [the migration record](History/2026-12-05-documentation.md) for the audit.
- Apple approved CarPlay Audio and the owner enabled it on the iOS App ID.
  The local `MusiCards dev` profile authorizes CarPlay Audio and multicast and
  includes the test iPhone. On 2026-12-07 a local iOS Release archive (2.5/14)
  succeeded with the regenerated `MusiCards App Store` profile and Apple
  Distribution. The app signature passed strict verification and both CarPlay
  Audio and multicast were verified in the app signature and embedded profile.
  App Store Connect validation and upload were not run.

## Working capabilities

- MusicBrainz browsing/search, classical track structure, credits, artwork and
  artist discography; library-only and library-plus-MusicBrainz search scopes.
- Local manifest import on iOS/Mac, index generation on Mac/Sync/command line;
  exact MBID-based availability, including distinct hybrid SACD/CD media.
- Navidrome catalog and native system playback; local/remote endpoint selection;
  multiple saved SOURCE profiles with independent editor and active credentials.
- UPnP discovery, playback, volume/mute, control recovery and live cross-device
  following. DIDL_S-capable renderers can own the remaining album after app exit.
- iPad/Duo side-rail layout and real system-audio stereo spectrum; ordinary phone
  deck and Mac accordion. Metering has no fabricated UPnP audio data.
- Sync: one-way local/SSH mirroring, previews, real progress, cancellation, index
  generation/publication and verification. See [the Sync guide](<MusiCards Sync/MusiCards-Sync_base_info.md>).

## Most recent application work and evidence

- MusiCards and Sync share their license sheet implementation. Sync supplies
  its own notices, typography configuration and sheet dimensions. The
  macOS, iOS and Sync build resources matched the source files byte for byte.
  `./Tools/verify.sh` passed (108 Sync tests, MusiCards macOS tests and unsigned
  generic iOS build).
- Sync tests cover a complete local Check and approved Sync through Verify,
  actual destination deletion and index publication, failure and Stop during
  transfer, pairing approval and error routing with injected services, and
  bundled-rsync Unicode convergence on repeat. `./Tools/verify.sh` passed
  (108 Sync tests, MusiCards macOS tests and unsigned generic iOS build).
- Sync progress and saved Check logs retain the most recent 2,000 lines and
  report omitted lines. A regression covers truncation of the recheck log
  and preservation of its snapshot. `./Tools/verify.sh` passed (104 Sync
  tests, MusiCards macOS tests and unsigned generic iOS build).
- Sync labels its icon-only buttons for VoiceOver, uses a magnifying glass
  for Check and shows full paths and status lines in hover help. Both
  SF Symbols resolved in AppKit. `./Tools/verify.sh` passed (103 Sync tests,
  MusiCards macOS tests and unsigned generic iOS build).
- The Sync main window composes separate source, index, destination, preview,
  transfer, summary and status views. It retains ownership of its sheets,
  confirmation dialogs and folder panels. `./Tools/verify.sh` passed (103
  Sync tests, MusiCards macOS tests and unsigned generic iOS build).
- SyncEngine shares rsync transport arguments and executable validation.
  SSHInvocation builds common options for the direct version probe and the
  rsync remote shell. Existing fixtures and a read-only type probe regression
  passed. `./Tools/verify.sh` passed (103 Sync tests, MusiCards macOS tests
  and unsigned generic iOS build).
- SyncProgressModel owns transfer counts, index progress and current and
  saved logs. The ViewModel owns the operation phase and cancellation.
  Model tests cover transfer accounting and the saved Check log.
  `./Tools/verify.sh` passed (102 Sync tests, MusiCards macOS tests and unsigned
  generic iOS build).
- RsyncStatusModel owns local and remote version validation, status
  presentation and background probe cancellation. A delayed remote failure
  fixture verifies that a newer destination's status stays visible.
  `./Tools/verify.sh` passed (100 Sync tests, MusiCards macOS tests and unsigned
  generic iOS build).
- SyncCoordinator owns Check and preview production alongside the approved
  transfer and verification sequence. The ViewModel owns preview approval,
  UI state and cancellation lifetime. Injected-transfer tests cover ordering,
  a new deletion, cancellation before destination writes and cancellation
  before a Check result is published. `./Tools/verify.sh` passed (99 Sync tests,
  MusiCards macOS tests and unsigned generic iOS build).
- Sync index invalidation preserves the destination folder mode and restores
  its timestamps after removing the root manifest. Disposable fixtures
  verified local invalidation and the remote receiver command over a local
  test transport, including an accented path with an apostrophe.
  `./Tools/verify.sh` passed (94 Sync tests, MusiCards macOS tests and unsigned
  generic iOS build).
- Native index generation sorts JSON keys and preserves the existing file
  when the bytes match. A nonempty fixture retained its bytes and timestamp
  across three separate reruns. `./Tools/verify.sh` passed (93 Sync tests,
  MusiCards macOS tests and unsigned generic iOS build).
- The native indexer reports unreadable subfolders by relative path in the
  Sync progress log and MusiCards skipped-item report. A permissions fixture
  verified that a readable sibling still enters the index.
  `./Tools/verify.sh` passed (92 Sync tests, MusiCards macOS tests and unsigned
  generic iOS build).
- Sync SSH pairing distinguishes network, authentication and rsync
  compatibility failures. New host fingerprints require explicit approval
  before password-based setup, which uses strict verification against the
  approved key. An isolated loopback SSH probe checked unknown, wrong and
  accepted fingerprints. `./Tools/verify.sh` passed (91 Sync tests, MusiCards
  macOS tests and unsigned generic iOS build). Password-based key installation
  and the approval dialog were not exercised on a live server.
- Sync rejects mounted volume roots and standard personal folder roots as
  local destinations. Dedicated subfolders remain selectable and remote
  validation is unchanged. The production validator rejected the root of a
  disposable mounted HFS+ image and accepted its Music subfolder.
  `./Tools/verify.sh` passed (89 Sync tests, MusiCards macOS tests and unsigned
  generic iOS build).
- Sync rechecks the approved preview immediately before destination index
  invalidation and requires fresh confirmation for new destructive operations.
  Destination removal and replacement paths are expandable, the Check log
  reopens, and destructive confirmation defaults to Cancel. Sync totals
  come from completed rsync records. Disposable tests covered a changed
  deletion list with the same counts, an unexpected overwrite and protection
  of the destination index. The dry run and execution remain separate.
  `./Tools/verify.sh` passed (84 Sync tests, MusiCards macOS tests and unsigned
  generic iOS build). The confirmation keyboard behavior was not tried live.
- Sync preview and progress distinguish new and modified symbolic links and
  file type replacements. A disposable bundled-rsync fixture matched the
  preview to the actual transfer for all six transitions between files,
  folders and links, then verified that no changes remained.
  `./Tools/verify.sh` passed (81 Sync tests, MusiCards macOS tests and
  unsigned generic iOS build).
- Sync uses a single window and confirms quit during active work. Confirmed
  quit waits for tracked operations and the local rsync/SSH transport processes
  to stop. Disposable regressions covered a stalled metadata worker and a
  TERM-resistant transport child. `./Tools/verify.sh` passed (80 Sync tests,
  MusiCards macOS tests and unsigned generic iOS build). The quit dialog and
  shutdown against a real SSH server were not checked interactively.
- Sync rejects sources with no supported audio at Check and at execution.
  Stopping Sync during indexing cancels its metadata worker before destination
  index invalidation. The standalone index action still accepts empty folders.
  Disposable-folder regressions and `./Tools/verify.sh` passed.

- SOURCE and OUTPUT share the iOS glass picker. Track time formatting, section
  headings, release result rows and Home controls share their implementations.
  The root presents folder selection for connection and index creation. Both
  Mac entry points opened and dismissed the folder picker in a running build.
  The Navidrome partial verification notice uses typed state. The iOS drag
  cleanup timer and post-dismissal presentation handoffs still need device
  verification before changing their timing. `./Tools/verify.sh` passed (375
  MusiCards macOS tests, unsigned generic iOS build, 76 Sync macOS tests).
- MusicBrainz date formatting reuses fixed formatters. Discography category
  grouping avoids per-group sets. Optimized Swift microbenchmarks measured
  both changes with equivalent output. `./Tools/verify.sh` passed (375
  MusiCards macOS tests, unsigned generic iOS build, 76 Sync macOS tests).
- For 76-point search rows, an AppKit microbenchmark on M1 Max with 36
  generated JPEG/PNG image pairs measured 1.64 to 0.74 ms median for first
  load and draw at 2× when switching the source from 500 px to 250 px.
  Encoded fixture size fell by 73%, while cached redraw medians changed
  little. All search results now request 250 px images, including playable
  editions. The release card still requests 500 px artwork. Live CDN latency,
  end-to-end search time and physical iOS performance remain unmeasured.
  The owned and unowned release-version regression and `./Tools/verify.sh`
  passed.
- The navigation spinner allows card changes during loading. Late release and
  artist lookups respect newer card selections. `./Tools/verify.sh` passed
  (374 MusiCards macOS tests, unsigned generic iOS build, 76 Sync macOS tests).
- Tracks renders MusicBrainz annotation wiki formatting and makes HTTP and
  HTTPS links clickable. Formatter regressions and `./Tools/verify.sh` passed
  (372 MusiCards macOS tests, unsigned generic iOS build, 76 Sync macOS tests).
- Small iOS search, track-play and release service buttons have 44-point touch
  targets. The Home setup and expanded cards scroll at accessibility sizes,
  metadata columns stack, and the deck reserves more space for its card labels.
  Layout snapshots used an iPhone 17e simulator at standard and maximum
  accessibility text sizes. `./Tools/verify.sh` passed (370 MusiCards macOS
  tests, unsigned generic iOS build, 76 Sync macOS tests).
- Expanded Tracks rows and the Player title wrap long track names. Service
  buttons announce the service name and any borrowed edition's title and date.
  A Mac fixture verified long titles and the borrowed Spotify label. The
  Tracks and Search playback indicators stay still with Reduce Motion enabled.
- Search supplies VoiceOver labels for Shazam, barcode scanning and clearing the
  query. Track play buttons distinguish local tracks from Navidrome tracks.
- The MusicBrainz logo on iOS and Mac is a labeled Help & support button. The
  running Mac app exposed the button in its accessibility tree and opened the
  About sheet from it.
- The shared Player seek bar exposes VoiceOver adjustments in ten-second steps
  for a prepared item with a known duration and a seek-capable engine. A Mac
  accessibility fixture verified increment and decrement while paused and their
  absence before preparation and after Stop.
- Card headers expose accessibility buttons. Covered iOS card bodies are hidden
  from the accessibility tree. The Mac Cards menu selects cards with ⌘1–⌘6.
  The running Mac app was checked through its accessibility tree and keyboard
  shortcuts. Physical iOS VoiceOver was not tested.
- The expanded Player retains a decoded bitmap for its current artwork payload,
  including late-arriving covers. In a macOS-hosted SwiftUI measurement, 12
  scripted position ticks triggered 12 image loads before and 0 after, both
  with initial artwork and after a late cover arrived. The late cover itself
  decoded once.
- Tracks observes current track identity and playing state. In a macOS-hosted
  SwiftUI measurement with 12 scripted ticks at 10 Hz per scenario, body
  evaluations fell from 12 to 0 for position, signal level and both together.
  Pausing still caused one evaluation.
- My Library discography continues through pages without owned albums and retries
  a failed page at the same offset. Visible groups use first-release dates and
  types from MusicBrainz, with exact group-ID enrichment for missing fields.
- The classical Tracks layout separates same-title works when their composers
  differ, labels unresolved composer credits, and closes work groups before
  standalone tracks. The title heuristic keeps `Live:` tracks standalone,
  even across consecutive tracks or when a title contains a Roman numeral.
  The formatter regression and `./Tools/verify.sh` passed.
- Artist credit links and plain text preserve MusicBrainz join phrases, including
  their spacing. Shazam errors appear below the iOS search field while the
  search text stays visible. Shazam error presentation has yet to be checked
  on a physical iPhone.
- Native indexing enforces a 45-second per-file deadline using bundled metadata
  workers. Timeout stops the worker, reports the path and allows later files
  into the manifest. A FIFO fixture verifies termination and continuation.
  Signed Sync index tests and a signed sandbox smoke test of the embedded
  MusiCards worker passed.
- Navidrome releases with several album candidates play from a single verified
  copy. Track coverage determines the choice, with album ID ordering for
  equivalent copies. Release and Tracks show an issue for conflicting or
  unverified candidates.
- Navidrome track-title search retains known titles when a refresh omits the
  song list for an unchanged album. Supplied song lists replace them, and
  removed or replaced albums lose their old titles.
- A successful Navidrome catalog reload marks existing album details for
  revalidation on next use. Queued library tracks resolve rescanned song IDs
  by exact release-track matching within the same profile. Tests cover new
  IDs and sizes, detail retry and a late response.
- Detailed Navidrome Range request history is DEBUG-only. Aggregate diagnostics
  remain available in all builds. A release-mode fixture verified reads and
  quality counters. Unsigned macOS and iOS Release builds also passed.
- Both native Navidrome decoders use the same 4 MiB seek budget constant.
- The four OpenSubsonic client methods share salt generation, request execution
  and decoding. The previous and current client produced matching results across
  36 local fixture cases, including HTTP, API and transport failures.
- OpenSubsonic API requests and renderer stream URLs share validation and
  `/rest` path construction. A local comparison of 54 request outcomes matched
  the previous builder, including rejection cases.
- Native Navidrome preparation and seeking keep blocking decoder callbacks on
  Dispatch queues. Tests cover Stop during a stalled Range read, the dispatch
  boundary for decoder seeks, and forward/backward FLAC seeking.
- Navidrome Connect and explicit Reconnect verify both configured addresses
  concurrently with short timeouts and prefer local. Tests cover remote
  completing first, mismatched identities and a stalled loopback endpoint.
- Navidrome reachability distinguishes network failures, rejected credentials
  and unsupported server responses in SOURCE and playback connection checks.
  Tests cover fallback, mixed failures and recovery on recheck.
- Native Navidrome playback distinguishes API errors, ignored Range requests
  and mismatched file sizes. A mismatch during preparation triggers one
  `getSong` lookup and, if confirmed, a fresh decoder. Tests cover response
  classification, successful recovery, repeated mismatch and Stop during the
  lookup.
- Native Navidrome Range requests buffer URLSession data blocks within a
  per-request limit on a shared ephemeral session. Loopback tests cover the
  oversize cutoff, independent cancellation, cross-origin rejection and
  connection reuse. In an optimized macOS loopback benchmark, median process
  CPU time fell from 445 ms to 29 ms across five runs per version (64 sequential
  256 KiB responses per run, after four warm-up requests).
- Native Navidrome range reads retry transient failures within the existing
  byte budgets. Stop cancels the shared retry; the Player shows the terminal
  error. A FLAC fixture confirms decoding continues after an injected network
  failure. Physical network interruption during playback remains unverified.
- The native and Python index generators group tracks within a folder by Release
  MBID and report files without that tag. Cache revision 3 rebuilds old grouping
  while retaining the manifest fields. The Python CLI passed a temporary-library
  migration and cache reuse check.
- Native index generation skips files whose audio metadata cannot be read.
  MusiCards and Sync report their relative paths. Cancellation before writing
  preserves the previous manifest.
- Native index regeneration rescans duplicate cached releases or filenames.
  Manifest import collapses identical file entries and rejects conflicting ones
  before replacing library records.
- My Library discography includes owned groups verified by the selected
  artist’s MBID in the edition credits, even if the group is absent from the
  artist browse response. Release Versions promotes the exact owned edition.
  The original Grieg library example remains to be checked in the UI.
- Classical composer credits retry on return to a release or via Tracks’ Retry
  composer credits button. Composer headers and expanded track credits share
  in-flight and successful Work MBID lookups.
- Shazam pauses active system playback after microphone permission. Explicit
  Play restores the iOS playback session with the existing decoder and cursor.
  UPnP transport is independent. Microphone and audible resume still need a
  physical iPhone check.
- Artist search keeps homonyms by MBID and merges library rows only through
  verified release credits. Discography uses secondary types with a stable
  precedence and an Other section. Shazam recording queries escape title and
  artist punctuation.
- SSDP socket waits run on a dedicated dispatch queue. Cancellation wakes the
  current receive window and closes its sockets. A loopback regression covers
  cancellation during a 15-second window. Physical multicast and the OUTPUT
  view lifecycle remain unverified.
- Scrubbing and system seek commands require a prepared current item and a
  seek-capable engine. Local files and native Navidrome FLAC/ALAC use the same
  readiness rule. UPnP keeps its renderer Seek capability check.
- UPnP volume drag updates resume after release. The native libFLAC path rejects
  channel-count and bit-depth mismatches before queuing PCM. Regression tests
  cover the second drag and frame-format rejection. The same change removes an
  unused local artwork loader, a redundant decoder catch and unused XML parser
  state, and clarifies the mono/stereo error shown to listeners.
  A physical renderer check of the slider is pending.
- The Apple Music release lookup owns its notification and request lifetimes.
  A regression covers a late result after the Apple Music item changes. The deck
  observes Search directly for the card label. The audio-format and SOAP request
  builders are shared, and Sync verification and Navidrome activation have
  separate entry points within their existing workflows.
- The workspace contains `MusiCards.xcodeproj` and `MusiCards Sync.xcodeproj`.
  The main app uses platform-specific MusiCards Info.plists and logs under
  `hu.hildgyorgy.musicards`.
- On 2026-12-21, `./Tools/verify.sh` passed locally and in the first
  [GitHub Actions run triggered by a push to `main`](https://github.com/hildgyorgy/musicards/actions/runs/50793142818).
  The hosted run checked `b9bdbe8` with Xcode 27.3 and passed 310 MusiCards
  macOS tests, 69 Sync macOS tests and the unsigned generic iOS build.
  The 10 offline UPnP diagnostic tests passed locally.
- The checkout audit found about 28 MiB in `.git`, including a historical copy
  of `musicards.zip`. The archive was removed from the local and published
  `main` history. A fresh clone verified the archive was absent and used about
  15 MiB for Git objects. The project's 892 MiB Xcode DerivedData cache was
  also removed during cleanup.
- Release streaming links now resolve from Digital Media editions in the same
  release group for physical editions, independently per service. Borrowed
  buttons are blue without source text; Discogs appears first. Own streaming and
  Discogs buttons keep their existing color and release identity. The regression
  for newest edition per service passed in the full suite. Physical navigation
  with the example Kurt Elling releases remains to be checked.
- SOURCE now labels the profile action Save profile / Save changes and explains
  how to save a verified connection after Connect. A targeted macOS regression
  confirms Connect → name → Save works without changing the active connection;
  the unsigned generic iOS build passed.
  The roadmap records metadata-only iCloud profile-list sync as a deferred idea.
- macOS SOURCE and OUTPUT now share a compact glass selector with a softly blue
  sliding capsule. The Navidrome Connect and Disconnect actions use native glass
  buttons. The unavailable UPnP option stays disabled.
  macOS Help & Support starts with the Liquid glass switch on the left and its
  label on the right. The unsigned macOS build passed after this layout change.
- On 2026-12-12, `./Tools/verify.sh` passed after the macOS glass update with
  Xcode 27.2. MusiCards passed 307 macOS tests, the unsigned generic iOS build
  succeeded, and Sync passed 69 macOS tests.
- The iOS OUTPUT sheet now matches SOURCE's sliding glass source picker for
  System audio and UPnP renderer. With System audio selected, dragging toward
  an unavailable renderer leaves the pill in place. Device visual confirmation
  is pending.
- The iOS SOURCE sheet's source picker now has a lightly blue glass pill
  that moves between choices by tap or drag; the
  selected label turns blue. The Connect and Disconnect actions now use native
  glass buttons with their existing tints.
  Visual confirmation on iPhone/iPad is pending.
- Help & support now documents `artist,` as a search for that artist's releases,
  alongside the existing artist and release query examples. The search parser
  already supported this syntax.
- Home uses proportional section labels and a shared monospaced style for the
  source, output and album-count readouts. Unsigned macOS and generic iOS builds
  passed. Visual confirmation is pending.
- Classical Tracks now aligns standalone work titles with work headers and
  indents movements one step farther. The numbering remains a single column
  with a 12 pt leading inset on iOS and macOS to clear the rounded selection
  highlight. The owner approved the 12 pt inset. Unsigned macOS and generic
  iOS builds passed.
- CarPlay presents the active local/Navidrome playable release catalog in Albums
  and Artists tabs, which the user confirmed in CarPlay Simulator. A Search row
  at the top of either tab opens the native iOS 27 search for artist credits and
  release titles, including `artist, album`. The row avoids the navigation bar
  space taken by the MiniPlayer. iOS/macOS deployment remains 26.
  Album selection uses exact release MBIDs and the existing queue builder;
  browsing selection is independent. CarPlay switches to system audio and stops
  an active UPnP session before playback. Pending album starts are scoped to
  the CarPlay connection and cancelled on disconnect. Phone OUTPUT changes
  during the connection save the preference without interrupting system audio.
  The macOS regressions cover a late metadata response after reconnect and a
  renderer selection while metadata is loading. When a newer request owns
  playback, late engine completions from a previous request skip Stop cleanup.
  Two regressions exercise late completion of preparation and start.
  On 2026-12-06, the signed Debug build contained the
  CarPlay scene and both entitlements, and installed successfully on the test
  iPhone. The user confirmed the original album list, album playback and the
  Now Playing cover in CarPlay Simulator. The regression verifies that late
  artwork reaches Now Playing without restarting playback. The tabs and search
  passed `./Tools/verify.sh`, including artist grouping, exact-edition and query
  regressions. The user confirmed the Search row and native search in CarPlay
  Simulator. Before release, catalog updates were separated from network refresh
  with an explicit Retry, pending album starts were tied to SOURCE and verified
  Navidrome activation, and the manifest was set to allow both scenes. Help and
  the separate App Support page document saved profiles and that starting a
  CarPlay album needs MusicBrainz access, even for local files. The full verify
  script passed, including profile-switch versus endpoint-failover regressions.
  A signed iOS Release build (2.5/14) verified both entitlements and the updated
  scene manifest. On 2026-12-07 the owner reported that CarPlay works with a
  physical iPhone and car. Specific scenarios and build identity for that drive
  were not recorded; cold launch with a locked iPhone and iPad scene behavior
  remain unverified here.
- The owner chose MIT for the original app/Sync source code; the root `LICENSE`
  and README now record it. Third-party components keep their own terms.
  The README records setup and third-party notices. Historical docs use
  example LAN hosts and addresses.
- 2026-12-05: UPnP engine queue authority is now explicit: controller-managed,
  renderer playlist, or passive. Current/staged tracks are paired with stream
  URLs; observation, Play verification and observed playback stay orthogonal.
  Polling decisions were split by takeover, playlist progression, staged-next,
  unexpected track and stop handling. Late next-item lookups cannot feed a queue
  after authority is revoked. This is review item 1c. Fresh `./Tools/verify.sh`
  passed: 298 MusiCards macOS tests, generic iOS build, and 69 Sync macOS tests.
  Physical renderer checks after this refactor have not yet been reported.
- 2026-12-05: AVTransport states now parse once into a typed value, preserving
  unknown states; the temporary playlist listener compares parsed IPv4 bytes
  rather than address debug text.
- The earlier 1a/1b verification and two UPnP regressions passed. The user later
  reported that their manual check found no errors and everything worked; the
  specific devices and steps were not recorded, so this is not universal renderer
  or iPhone/DAC coverage.
- Saved Navidrome profiles: selecting, editing, saving, deleting and New profile
  are offline editor actions. Only Connect verifies/activates a server. Failed
  verification preserves the active connection; legacy single connections migrate.
- Latest source changes (2026-12-01) refine SOURCE profile spacing. macOS uses a
  compact LazyVStack in the profile popup; iOS retains 44 pt touch targets.
  Builds passed then; final macOS visual confirmation is not recorded here.
- User confirmed native autonomous AVM albums with apps closed and album-end
  Stop, cross-device takeover/following, and Duo Player spacing. On 2026-12-04
  they also confirmed MusiCards adopts playback started by the separate webapp.
  These observations do not certify every UPnP renderer or sample-level gapless.
- User did not reproduce native audio crackles outside Xcode; debugger involvement
  was suspected, not proven. Listen with Release outside LLDB when investigating.
- See [release verification](RELEASE.md) for what unsigned checks cannot establish.

## Known limits / things not yet established

- UPnP is Navidrome-only and requires a verified active local endpoint. No local
  audio-file hosting, silent speaker fallback or remote-endpoint fallback.
- Whole-album independence requires confirmed DIDL_S support. Current/next fallback
  can outlive an app by only the already staged next item; it is not a whole-album
  guarantee. Multicast discovery can be intermittent; fallback searches remain.
- Local exclusive/hog mode and gapless enhancements are deferred. Output bit
  depth is not invented.
- Sync's UTF-8-MAC → UTF-8 conversion has a recorded emoji-filename limitation;
  Hungarian accented-name copy was tested. Remote symlink/path safety is not a
  full remote filesystem audit. See the Sync guide before changing normalization.
- Comprehensive iPad Stage Manager/Split View sizing, post-profile-migration
  device checks and fresh Store provisioning/acceptance remain separate evidence.
- No new implementation task is automatically authorized by the roadmap.

## Next session / switching Macs

1. Use the regenerated iOS App Store Connect profile for
   `hu.hildgyorgy.musicards` and the matching Apple Distribution identity.
   Verify both entitlements in the actual archive before distribution.
2. Verify App Store Connect's latest accepted build number and choose a new
   version/build for the next submission; do not assume 2.5/14 is reusable.
   The signed archive, upload, submission and Store availability are separate.
3. If preparing a release, verify the exact build on a physical iPhone/car and
   record which scenarios passed. In particular, check cold CarPlay launch with
   a locked phone, local and Navidrome SOURCE, system/car audio routing, and
   disconnect/reconnect. Check iPad scene behavior separately.
4. On another Mac, obtain the matching profiles and signing identities; archives
   and DerivedData do not travel with Git. Run `./Tools/verify.sh` after code or
   signing-project changes and update this snapshot with actual evidence.

Older notes and superseded claims are indexed in
[the migration record](History/2026-12-05-documentation.md).
