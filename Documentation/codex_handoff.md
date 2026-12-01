# MusiCards — Codex handoff

Living handoff for continuing on another Mac. Git and the user's latest
instructions take precedence. Never commit passwords, tokens, authenticated
media URLs, private server addresses or signing material here.

## macOS SOURCE profile layout fix — 2026-12-01

- Fixed the follow-up build regression: listRowSpacing is iOS-only and is now
  confined to that platform. macOS uses a zero-spacing LazyVStack in the profile
  popover's ScrollView, sharing the same selection/New/delete row content.
- Mac profile name/Save and popover rows use a compact 28 pt minimum height;
  connection/profile form rows have no extra vertical list insets. iOS retains
  its confirmed 44 pt touch targets and compact List presentation.
- Native macOS and generic iOS builds both passed, as did Git whitespace
  checks. Mac visual confirmation remains for the user.

## SOURCE profile spacing polish — 2026-12-01

- Following the user's successful profile test, reduced iOS Navidrome Form
  section spacing to 12 pt and removed the connection buttons' vertical row
  insets. Profile name and Save rows both use a 44 pt minimum height with zero
  vertical row insets, making the group shorter and its two halves equal at
  standard text sizes. Larger accessibility text can still expand naturally.
- Follow-up: tightened saved-profile popover rows by removing vertical row
  insets/spacing and scroll-content margins; popup height now follows 44 pt rows
  plus 8 pt allowance. Selection and delete controls retain their touch targets.
- The main form’s macOS spacing and all connection/profile behavior are unchanged. Generic iOS
  build and Git whitespace checks passed; user visual confirmation pending.

## Saved Navidrome SOURCE profiles — 2026-11-30

- Implemented the user's mockup in shared LibraryConnectionView: addresses and
  credentials in one group, side-by-side Connect/Disconnect, editable inline
  profile name with Save, double-chevron popover, independent red delete buttons,
  and New profile as the last list item. No naming or rename dialog.
- NavidromeConnectionProfile stores metadata in defaults; each saved profile has
  its own Keychain password. Its UUID is deliberately separate from the verified
  active connection credential UUID. Selecting/New/Save/Delete are editor-only;
  Connect verifies and activates, triggering the existing immediate catalog load.
  Disconnect preserves saved profiles. Failed draft verification preserves the
  active connection. Existing single connections migrate once, retaining active
  credentials; malformed profile data is preserved rather than overwritten.
- Added five regression tests for offline save/rename, field clearing, credential
  isolation, password-only Connect-before-Save, switching saved servers, restart,
  legacy migration, deletion while active, disconnect retention, corrupt data,
  failed verification and cancellation. Full Tools/verify.sh passed with 293
  main-app tests, iOS device build and 69 Sync tests; the additional server-switch
  regression subsequently passed separately (294 main-app tests covered total).
  Signed Debug iOS Simulator build also passed.
- Native iPhone simulator UI check confirmed Save, saved list/checkmark/red x,
  New profile clearing all fields and selecting the saved profile restoring them.
  Used a separate disposable simulator and dummy values, without network Connect
  or modifying the user's existing simulator/server configuration. Physical
  device and macOS visual checks remain for the user.
- The pre-existing project.pbxproj version bump to 2.5 / build 14 belongs to the
  user and was preserved. No commit, push or Store upload performed.

## Shared Player source/output typography — 2026-11-25

- User requested both footer information lines scale together, with the longer
  line determining their common visible font size. PlayerCardContentView now
  uses a single footnote Text block with an explicit newline, two-line limit and
  the existing 0.75 minimum scale factor. Top/bottom padding is retained.
- Applies to the expanded Player on both platforms. No playback changes.
  Generic iOS and macOS builds passed; user visual check pending.

## Duo Player top spacing — 2026-11-25

- User physically confirmed the live cross-controller following works well, then
  requested the Player content begin directly below its label on iPhone Duo,
  matching Release and recovering scarce vertical space.
- Player's DeckCard opts into usesTightHeaderSpacing. iOS DeckCardView applies it
  only with the phone idiom + side meter layout: removes the regular 20 pt top
  gap, uses the Release side-rail -16 pt content start, and removes the trailing
  24 pt header/content spacer (Player is entirely in the header).
- Ordinary iPhone, iPad and macOS spacing remain unchanged. No transport changes.
  Generic iOS and macOS builds passed; user visual confirmation pending.

## Live renderer following across controllers — 2026-11-25

- User requested all open controllers' Player cards follow the selected renderer,
  including another device replacing the album. Browsing remains independent;
  only explicit transport commands should change what is playing.
- OutputRoutingPlaybackEngine enables observation for the selected UPnP output,
  including idle selection. It keeps observing after local Pause/Stop; deselecting
  or changing to system output disables polling and filters old renderer events.
  This reuses the existing poll loop/backoff, not another polling timer.
- A previously unknown active Navidrome TrackURI relinquishes the old queue feeder
  immediately, then emits rendererSessionChanged. PlaybackController resolves the
  album via its injected resolver, deduplicates pending song lookups, checks the
  latest renderer snapshot again, then adopts without transport setters. Startup
  takeover uses this same path. Observer adoption never sends SetNext, even for
  single-track/current-next transport, preventing competing controllers' feeders.
- Lookup cancellation/generations protect explicit Play, queue/source/output
  changes. Failed lookups back off; changed songs are rechecked before adoption.
  Adoption failures must leave observation alive. Old deferred cleanup cannot
  remove a newer pending lookup. Loading queues ignore observation state events.
- Live known-track polling confirms Pause/Resume state every cycle. Album EOS
  stays stopped, preserving reset-to-first handling and autonomous DIDL albums.
- Successful takeover invokes the existing artwork + lazy card preloads, including
  the independent Player artwork update. A browsed different release is preserved.
- New tests cover foreign-album adoption without transport commands, subsequent
  track/Pause/Resume/Stop, persistent observation after Pause/Stop, disabling it,
  stale lookup vs explicit queue replacement, song changing during lookup, and
  idle selected output vs system-output event filtering.
- Verification passed: 288 main-app tests in the full run, generic iOS build,
  and 69 Sync tests. The subsequently added idle/system-routing test also passed
  with the whole UPnP test group (289 main-app tests covered in total). Physical
  two-device testing was subsequently confirmed successful by the user. No AVM
  commands were sent by the agent. No commit,
  Store upload, signing change or version bump was performed.

## Help typography polish — 2026-11-25

- User requested a trailing Liquid glass switch on macOS and subtle inline
  emphasis throughout Help & support. AboutView now separates the accessible
  toggle from its visible label with a spacer, retaining its preference key.
- Feature/control names, source/output choices and troubleshooting cues use
  semibold inline text. Existing sections, body size, links and spacing remain;
  library.json retains code styling. Shared copy changes apply on iOS too.
- macOS and generic iOS device builds passed.
  No playback/signing/version changes were made for this UI polish.

## UPnP takeover artwork — 2026-11-25

- User reported successful cross-device transport/position adoption but no cover
  on the receiving controller. Navidrome's adopted queue has nil artwork; the
  subsequent release-card cover load never updated playback's immutable tracks.
- After adoption, preloadPlaybackArtwork runs alongside the existing card preload,
  using the shared releaseCoverLoader/CoverArtCache. It is independent of the
  browsed release and never delays transport adoption or sends renderer commands.
- PlaybackController.updateArtwork patches only missing images on all queue items
  matching the still-current release, preserving identities, sources, selection,
  position and prepared engine state. A late result for another album is ignored.
- Now Playing's artwork cache now compares image data as well as item ID, allowing
  a formerly missing image to appear without waiting for the next track.
- 284 main-app macOS tests passed, including actual injected-image loading while
  browsing another release and a no-transport-change/whole-album metadata test.
  Generic iOS device build also passed. No version bump or commit.

## Release readiness — 2026-11-22

- User explicitly confirmed completion of both previously requested physical
  checks: native AVM album handoff (apps closed, autonomous transitions, album
  end and control takeover) and real-device system playback with the spectrum
  meter outside Xcode. These confirmations supersede older pending-hardware
  notes below. No numerical CPU/battery profile was supplied.
- Final verification on committed source **10013ba** (`vu meter`) passed:
  **282 main-app macOS tests**, generic iOS build, **69 Sync tests**.
- A fresh signed iOS Release archive for **2.3/build 12** was produced in the
  normal local Xcode Archives/2026-11-22 directory. Strict recursive signature
  verification passed; application identifier matches the embedded provisioning
  profile, and multicast entitlement is present in both app and profile.
- Fresh signed macOS Release archive also succeeded; strict recursive signature
  verification passed, and the executable remains arm64. Both archives are
  available in Xcode Organizer.
- No source changes, commit, version/build bump or upload were performed by
  this final check. This handoff update is documentation only. Store-side
  Organizer validation/export/distribution signing and acceptance of build 12
  have not been verified; local archive success does not prove Store acceptance.

## Stereo spectrum prototype — 2026-11-22

- User requested L/R labels BELOW the Duo side meter, then authorized a real
  frequency-band prototype for system-audio playback (local files/Navidrome),
  explicitly accepting no UPnP spectrum. Shared iPad/Duo rail now draws 48
  logarithmic bands from low at bottom to high at top, with L/R bars extending
  outwards. The ordinary collapsed player's horizontal RMS meter is retained.
- MCPPCMRenderer captures finite stereo samples (mono mirrored) in a bounded
  8192-frame SPSC observation ring only while metering is enabled. Full ring
  drops observation samples, never waits or alters audio output. One consumer
  copies the latest available 2048-frame window. Accelerate real FFT + Hann
  window runs outside the realtime callback in the existing 10 Hz observation
  task; band display spans 60 Hz to min(16 kHz, Nyquist), with a -60 dB floor.
  This is a visual prototype, not a calibrated measurement instrument.
- Existing view leases, Reduce Motion, scene inactivity and external-renderer
  suppression still apply. No synthetic spectrum or parallel audio stream.
- All 282 main-app macOS tests passed, including separate low/high stereo tones,
  silence and observation-ring overflow/wrap with unchanged output samples.
  Generic iOS Release build also passed.
  User visually approved the initial 24-band prototype, then requested 48 bands
  with half-thickness bars, then refined to maximum 1.0 pt with full-length
  accent-blue tracks at 12% opacity and measured bars at 90%. The upper rail
  offset was reduced from 236 to 200 pt (still limited by occlusions), making
  the field taller; its width is now 90% of the initial spectrum prototype.
  Duo meter and L/R labels align to the narrowest top system occlusion frame
  (the actual camera), rather than the full-column bounding rectangle also
  reported by SwiftUI. Measured closed-Duo layout: 466x678 pt, trailing inset
  84, rail midpoint 424, precise camera center 418.167. Regions are empty on
  first layout and populate afterward; a -6 pt fallback covers that initial
  frame. Field width shrinks if needed instead of clamping the axis back to
  center. iPad stays centered. Temporary geometry prints were removed.
  Final Release simulator build was installed and tested with real Navidrome
  system playback: in the 1398-pixel closed-display screenshot both Wi-Fi and
  the full spectrum field have horizontal midpoint x=1254. Playback paused
  after the check. No credentials or renderer settings changed.
  FFT size/update rate are unchanged;
  extra low bands share FFT bins where the fixed window cannot resolve them.
  No AVM commands sent.

## Native autonomous UPnP albums — 2026-11-20 (working tree)

- User explicitly requested integration of the physically successful DIDL_S
  command-line trial into the native app for 2.3. No version/build bump, commit,
  Store upload or physical AVM command has been performed by this integration.
- Discovery optionally reads ConnectionManager.GetProtocolInfo. Only explicit
  HTTP text/xml DIDL_S support enables the new path; other renderers keep the
  existing controller-managed current/next behavior.
- PlaybackController resolves the contiguous current MusicBrainz release without
  changing its selection. A handoff contains the selected playable track through
  the end of that release, in queue order, including any subsequent media.
- DIDLPlaylistDocument makes escaped, bounded XML (1 MiB / 1,000 tracks).
  RendererPlaylistHTTPServer temporarily serves that document from memory on
  the routed IPv4 interface, using a random path and allowing only the renderer's
  IP. Exact text/xml and DIDL_S response headers preserve the tested Rygel fix.
  It expires after 15 seconds and is closed before Play. It serves no music,
  filesystem content or permanent endpoint. Audio comes directly from Navidrome.
- Handoff stops old transport, clears NextURI, supplies the playlist, verifies
  complete GET + exact NrTracks/CurrentURI/empty NextURI, and sets/verifies NORMAL
  mode. Failures close the listener and return to the old approach with a notice
  to keep the app open. Cancellation cannot start a stale queue.
- Once handed off, the app never feeds SetNext for that playlist. Polling tracks
  any matching queue item even after multiple autonomous transitions. Album EOS
  or external Stop does not use ordinary .finished auto-advance and does not
  follow Rygel's reset-to-first URI into an unintended album restart.
- Adoption inspects GetMediaInfo and suppresses SetNext for renderer-owned
  playlists, preserving cross-device control without replacing the stream.
- Tests exercise the real loopback HTTP listener, closure before Play, canceled
  preparation, failure fallback, selected-track offset, XML escaping/limits,
  release boundaries, skipped tracks, album stop and playlist adoption.
- Verification passed: 278 MusiCards macOS tests, 69 Sync tests, generic iOS
  device build, and all 10 preserved Python controller tests. The macOS Release
  build also passes. Version remains 2.3/build 12 and macOS remains arm64.
  Native hardware integration still needs a fresh user test: start an album, quit both apps,
  observe at least two transitions and end-of-album Stop, reopen on another
  device. The command-line hardware result alone does not prove native success.
- PRESERVE Tools/UPnP/navidrome_avm_didl_playlist_probe.command, its Python
  implementation and offline tests as an independent diagnostic controller.

## Duo home spacing — 2026-11-20 (working tree)

- Only side-rail iPhone/Duo home layouts: top padding 52 -> 32 pt; extra
  compatibility-report padding 32 -> 8 pt. The home group moves up 20 pt and
  the playable-album report 44 pt, away from the collapsed card stack.
- Follow-up from the user's closed-Duo screenshot: the bottom TO EXPLORE
  prompt still competed for height and compressed the report to one ellipsized
  line. That prompt is now hidden on Duo only. The report keeps its full vertical
  size and higher layout priority, preserving its explicit two-line wording.
  The updated iOS Simulator Release build passed; no library data was fabricated
  or credentials imported for the visual check.
- Scope is usesSideSignalMeter + phone idiom, preserving iPad, ordinary iPhone
  and macOS values. No playback behavior or playlist integration changed.
- iOS Simulator Release build passed. Installed/launched on the booted Duo;
  open-display home visually checked. That simulator has no connected library,
  so the reported-count/closed-display combination still needs the user's check.

## DIDL_S playlist controller — 2026-11-20 (historical experiment)

- User committed the working UPnP recovery checkpoint, confirmed one autonomous
  SetNext transition after quitting, and declined an additional server component.
  Their ConnectionManager Sink response advertises http-get text/xml DIDL_S.
- Added Tools/UPnP/navidrome_avm_didl_playlist_probe.command and its Python
  implementation. This is a manually run experiment, NOT a new app code path.
  It asks for renderer IP and local Navidrome credentials, searches an album,
  and defaults to its first three tracks (0 selects the full album).
- Fresh unicast SSDP finds current service endpoints; --description-url is a
  fallback and --status is read-only. No machine-specific addresses are embedded.
  No dependencies, daemons, credential files, audio forwarding or transcoding.
- After explicit confirmation it stops previous playback, clears NextURI, briefly
  serves one random-path DIDL_S resource only to the selected renderer, and sends
  SetAVTransportURI. Requires an actual GET and matching NrTracks, then closes
  the HTTP listener BEFORE Play. NORMAL mode is set and verified. Afterwards
  the process exits with no Next, Seek, polling or queue feeder remaining.
- Quit both MusiCards apps before the trial: their current two-item queue logic
  could otherwise interfere. Observe two autonomous transitions and end-of-list
  Stop before reopening any controller. A successful Play alone proves nothing.
- Ten offline tests passed using a fake renderer and loopback HTTP, including
  server shutdown before Play, matching headers, ordered/escaped XML, access
  restrictions, and refusing incomplete downloads/counts or repeat mode.
  Shell syntax and --help also passed. No physical renderer commands were sent
  by the agent. User subsequently reported the experiment worked cleanly after
  the MIME-header fix. Main app sources were not changed by this experiment.
- Basis: upstream GNOME Rygel AVTransport.handle_playlist fetches the full XML
  via send_and_read_async; DefaultPlayerController.set_playlist_uri stores
  collection.get_items(). AVM may contain a modified/older implementation:
  the user's successful physical AVM experiment now supports this route for
  that renderer. Do not infer support on every other UPnP device.
- First user hardware attempt found AVM and Navidrome, selected a 13-track album,
  then SetAVTransportURI returned HTTP 500 before Play. Fixed a probe-specific
  compatibility issue: upstream Rygel compares the literal HEAD Content-Type
  against text/xml; our charset parameter prevented playlist detection. The
  header is now exactly text/xml (UTF-8 remains in the XML declaration), with
  an exact-header regression assertion. Added safe numeric UPnP fault summaries
  and HEAD/GET/denied/download counts. No raw fault text or token URLs are logged.
  The retry started playback, and the user then explicitly reported that the
  experiment worked cleanly. No second-run transcript or exact playlist length
  was supplied; retain that distinction from the first 13-track attempt.
- PRESERVE the command-line controller, Python implementation and tests as a
  useful standalone tool and hardware reference, even after app integration.
  The user explicitly requested that this code not be discarded. These new files
  must be included in the next commit, not treated as temporary cleanup debris.
- Future native integration must detect DIDL_S support, hand off the selected
  release's playable remainder as one playlist, and avoid the existing SetNext
  feeder interfering with renderer-owned playlists. Keep the current proven
  app behavior until that integration is explicitly requested and tested.

## UPnP control recovery — 2026-11-20 (working tree)

- User reported the App Store app losing track of an AVM that kept playing;
  macOS screenshot showed a stale play button and a volume-control timeout.
  Local AVTransport logs confirmed GetPositionInfo timeout (-1001), successful
  SetAVTransportURI/SetNextAVTransportURI, and later HTTP 500 Play responses.
  User confirmed AVM independently advanced to the staged next track. We have
  not identified the underlying cause of the intermittent renderer responses.
- Fixed a confirmed control-recovery flaw: three failed snapshots used to stop
  polling permanently and report playback failure. Polling now retries with
  capped backoff (1–8 seconds between requests), preserving the prepared item
  and queue. The expanded player shows a separate reconnecting notice. Successful
  matching-stream snapshots restore the confirmed playing/paused state and can
  adopt the staged next track, preparing the following item without SetURI/Play.
- A rejected/timed-out Play is accepted only if a snapshot confirms that the
  matching stream is actually playing without ERROR_OCCURRED. If verification
  also fails, the original error remains visible while polling continues; a
  later matching state can restore the prepared identity without reloading.
  Wrong-stream/stopped snapshots do not turn a rejected Play into success.
- Explicit Stop cancels retries. Existing early-Stop and natural-end rules are
  unchanged. Next-track preparation failures now produce a safe diagnostic
  code, never SOAP bodies or authenticated URLs.
- Tools/verify.sh passed: **268 main-app macOS tests**, generic iOS build,
  **69 Sync tests**. The macOS Release build also passed. New tests exercise
  timeout recovery through PlaybackController and a three-item queue, rejected
  Play verification, recovery after failed verification, and Stop during retries.
- Physical AVM validation of the new build remains pending. No app was launched
  on the user's renderer, no version/build bump, commit, upload or install into
  /Applications was performed. The Release app is in the usual DerivedData
  Build/Products/Release folder for testing outside Xcode.
- Separate unresolved limitation: on iOS, SetNext holds only one following item;
  the app must remain scheduled to slide that window across a whole album.
  App Store background suspension can expose this, while Xcode's debugger can
  mask it. Do not claim guaranteed whole-album playback with a suspended app.

## Targeted review fixes — 2026-11-18 (working tree)

- Reviewed Claude's release review against current code; implemented only the
  agreed small fixes. No audio transport rewrite, Keychain migration, SSH pairing
  redesign, commit, version bump or upload was performed.
- Authenticated OpenSubsonic API and HTTP range requests now use a per-task
  NavidromeRedirectPolicy: same scheme/host/effective port only, no embedded URL
  credentials. HTTPS downgrade and cross-origin redirects are rejected. CAA and
  other unrelated sessions are unchanged. Loopback tests exercise real 307/308
  responses through both API and range-loader production paths.
- Sync retains incomplete output lines as bytes until CR/LF or EOF, preserving
  UTF-8 scalars split between pipe reads. Tests cover every split boundary and
  one-byte reads, CRLF, unterminated lines and recent-only output. EOF disables
  the pipe readability handler. All three rsync argument builders use literal
  8-bit output and an explicit option terminator before source/destination.
- Sync rejects filesystem/container roots, user home roots and system trees;
  local symlinks are resolved, remote dot components normalized without using
  this Mac's symlinks. Dedicated music folders and external volume destinations
  remain allowed. Validation also runs immediately before starting rsync.
  This is a conservative path guard, not remote symlink verification or a
  preview-bound deletion budget; those remain separate work.
- Verification passed: **264 main-app macOS tests**, generic unsigned iOS build,
  **69 Sync tests** including a real bundled-rsync preview/copy of a Hungarian
  accented filename into a disposable destination. No physical Navidrome/AVM
  smoke test or signing/archive validation was performed in this pass. Existing
  test compiler warnings are unchanged.
- Additional pre-existing limitation discovered by the new copy fixture: this
  Mac's UTF-8-MAC -> UTF-8 iconv rejects a musical emoji in a filename (also
  reproduced directly with /usr/bin/iconv). The existing rsync --iconv setting
  was retained; Hungarian accented names copy successfully. Decoder tests
  include emoji, but actual emoji filename transfer needs a separate solution.

## Release cleanup — 2026-11-18 (working tree)

- Cleanup was performed on top of `73d041c`. Existing edits to the expanded
  player's UPnP prefix and workspace formatting were preserved. No commit,
  push, version bump or App Store upload was performed.
- Removed 609 redundant tracked files (6,499,781 bytes). This includes the 590
  files of the extracted rsync 3.5.0 tree, verified byte-for-byte against the
  retained source archive before removal, plus 19 loose/duplicate asset files.
  Removed files were moved to Trash. The rsync executable, source archive,
  checksum, build script, provenance and license texts remain unchanged.
  The build script already extracts the archive into a temporary directory;
  it does not depend on the removed tree.
- App-icon 1x/2x slots now share the same byte-identical PNG where possible.
  All 30 referenced image filenames across both apps were validated. The
  six loose SVGs in the main asset catalog and seven loose Sync icon PNGs
  were not asset entries; their live imagesets/appicon entries remain.
- Renderer selection now commits directly. Removed the obsolete draft/OK/Cancel
  API, unused discovery descriptions and old CHECK TRANSPORT panel state/code.
  The regression test now checks the production immediate-selection flow,
  exclusive selection, callback count, persistence and return to System audio.
  Descriptor-refresh/port-change tests and playback polling remain intact.
- Removed unused search helpers, refresh/queue/seek wrappers, an unused popup
  divider and obsolete styling values. The active audio operation coordinator,
  PCM feeder, audio quality diagnostics, endpoint routing, migration support
  and Sync workflow were preserved. No broad state-model refactor was attempted.
- Sync sets ALWAYS_SEARCH_USER_PATHS=NO, removing its legacy headermap warning.
- Full Tools/verify.sh passed: **262 main-app macOS tests**, generic iOS device
  build and **62 Sync tests**. Both macOS Release builds also passed. Remaining
  test-compiler warnings concern pre-existing actor annotations in
  ArtistSectionErrorTests and weak-reference mutability in the lifecycle test;
  Xcode also emits its usual no-AppIntents metadata notice.
- Comparable unsigned local macOS Release bundle measurements (sum of regular
  files, excluding symlink duplicates): MusiCards 13,029,276 -> 13,006,332 bytes
  (22,944 bytes smaller); Sync remains 3,071,078 bytes. Asset catalog sizes are
  unchanged: the compiler already omitted/deduplicated the redundant inputs.
  Repository savings are therefore much larger than shipped-app savings.
  These are not App Store compressed download sizes or Organizer validation.
- User confirmed current office AVM playback works. A new physical playback
  smoke test and Sync Check/Preview/Sync/Verify on a disposable destination,
  followed by archive/signing review, remain the release follow-up after cleanup.

## Previous checkpoint — 2026-11-11

- Machine-switch checkpoint: branch `main`, latest app/UI commit **15bfd20**
  (`ui`), preceded by **0a2064b** (`ui polish`) and **877184b**
  (`iphone duo  & ipad ui polish`). Working tree was clean before this handoff
  refresh. HEAD matched the locally recorded origin/main (0 ahead / 0 behind);
  no fetch was performed, so this does not independently verify the live remote.
  This handoff refresh still needs committing/pushing before switching Macs.
  On the other Mac, pull and inspect Git before editing; continue from this
  checkpoint rather than repeating the completed UI fixes.

- Portrait iPad/Duo home now shares landscape's spacious setup
  spacing: 24-point name/logo/setup group gaps, 16-point setup item gaps and
  32-point extra spacing before album statistics. Uses the existing side-meter
  environment; conventional iPhone home retains its existing spacing. Generic
  iOS Release build succeeded after this final spacing change.

- Dark-mode active card outline now uses one uniform 0.7-point blue core
  (opacity 0.92) and a soft blue shadow (opacity 0.38, radius 8) around the
  whole perimeter. Removed the separate masked top-rim stroke and its extra
  glow, which made the top corners appear heavier than the vertical edges.
  Applies to the shared iOS/iPadOS/Duo card view. Generic iOS Release build
  succeeded; the user visually approved the neon effect ("Nagyon szép!").

- Removed automatic Search-card onboarding nudge from the shared iOS/iPadOS
  deck, including its task, sleeps, offset state and onAppear trigger. View
  recreation after rotation/reactivation must not restart automatic motion.
  User-initiated tap/pan animations remain unchanged.

- Immediate Navidrome catalog refresh fixed: the connection store publishes a
  catalog-connection revision only after verified credentials/profile/endpoint
  updates are complete, after endpoint changes, and after full removal. The
  provider invalidates and automatically reloads configured snapshots, with a
  generation guard against queued refreshes surviving disconnect/replacement.
  A successful same-profile/password-only re-verification also triggers refresh.
  Previously savedProfile observation only invalidated the cache, leaving a
  first connection's catalog unknown until another lifecycle refresh/restart.
  Regression coverage exercises initial unconfigured failure → verify → ready
  summary/availability through LibraryManager, password-only re-verification,
  and disconnect clearing the catalog. No real credentials were used in tests.
  Full Tools/verify.sh passed afterward: 262 main-app tests, iOS build and
  62 Sync tests. User confirmed the catalog refresh fix ("Perfekt").

- SOURCE keyboard regression fixed: the iOS root GeometryReader now ignores
  the keyboard bottom safe area, so keyboard appearance cannot alter the
  orientation/size branch and destroy DeckBackgroundView's sheet state. SOURCE
  retains its native form/keyboard avoidance in its separate presentation.
  Reproduced before the fix on the iPad Air simulator by focusing the local
  address and showing the software keyboard (SOURCE disappeared). Afterward,
  a Release simulator build kept the sheet open in portrait and landscape;
  local address typing/deletion and remote/username/password focus were checked.
  No credentials or connection changes were saved. User confirmed this fix
  ("Szupi!") and later confirmed removal of the automatic nudge ("Works!!!").

- The iPad/Duo production redesign below is committed in **877184b**, with
  subsequent fixes/UI polish included through **15bfd20**.
- iPad at available sizes of at least 700x520 now uses the shared
  `SideMeterDeckLayout.swift` in Debug and Release, without the Duo debug flag.
  Portrait: wide left deck, full-content-width Release cover and whole-card
  scrolling, right-side real stereo meter with L/R labels. Landscape: existing
  home/settings on the left, deck and meter in the right half. The deck's left
  edge starts beyond the window centerline by its normal outer/inner margin.
  Smaller windows retain the former single-deck fallback.
  Ordinary iPhone presentation stays unchanged; Duo is now enabled in Release too.
- Landscape home/settings spacing is expanded on both iPad and Duo, through
  the existing `showsExplorePrompt == false` panel mode. Portrait side-meter
  home views now share that spacing as described above. Side-meter decks allow 24 pt around their outer clipping bounds
  for the shadow halo; individual card content remains clipped to its shape.
  This avoids cutting off shadows at the 8 pt inner deck margin. Visually checked
  in landscape on the iPad Air simulator; no test audio was started for this pass.
- The shared side layout replaces iPad's former 100 pt internal deck margins
  with 8 pt internal margins and explicit outer margins. iPad adds 32 pt top
  space and 24 pt bottom space. Only localized active system occlusion bounds
  constrain the meter; bottom obstructions constrain its bottom, not its top.
- Visually checked on the iPad Air 11-inch (M4) simulator using real Navidrome
  playback in portrait and landscape, including rotation during playback and
  live L/R meters. Playback was paused afterward. Comprehensive Stage Manager,
  Split View, iPad mini and 13-inch interactive checks remain outstanding.
- Validation for this redesign: iPad simulator Debug build, generic iOS Release
  build and macOS arm64 Debug build all succeeded; `git diff --check` passed.
- Production promotion: removed the Duo flag and Debug branches, renamed the
  orientation delegate, and unified tablet/foldable selection in ContentView.
  Scheme Run is Release without LLDB. Full Tools/verify.sh passed: 261 main-app
  tests, generic iOS build and 62 Sync tests. SearchErrorSemanticsTests now has
  @MainActor to match the UI value construction; its targeted rerun passed.
  A signed Release simulator build was launched without flags and visually
  checked on Duo closed/open portrait and open landscape. Archive/Organizer
  signing validation and a fresh physical-device/AVM smoke test remain separate.
  Conventional iPhone 18 Pro was also launched from the same Release simulator
  product with no flag; the original full-width home/deck presentation remains.

- Historical release-cleanup checkpoint: main, **7cb3185**
  (`server settings refine`). The user subsequently removed the source-export
  archive in **d9bb868** (`Delete musicards.zip`). Playback safety changes are
  already committed in **84d52c7** (`polish`); they are not pending work.
- The working tree was clean before this small release cleanup. The cleanup
  updates this handoff, removes macOS-only plist noise and adds a narrow ignore
  rule for future root-level `musicards.zip` exports. Read Git for its eventual
  commit. No fetch was performed; this does not assert the live remote/push state.
- Main project: **2.2, build 11**. The user submitted 2.1; current App Store
  availability has not been rechecked. Project version does not prove publication.
- **iPad now intentionally supports all four orientations.** This supersedes
  the November 6 portrait-only decision. Do not restore that restriction or add
  UIRequiresFullScreen. iPhone keeps its existing portrait orientations.
- The full `Tools/verify.sh` passed on the committed November 9 application:
  **261 main-app macOS tests, generic iOS device build and 62 Sync tests**.
  Organizer archive/signing validation and a physical AVM retest remain pending.
- Shared scheme Run uses Release without LLDB intentionally. The user did not
  reproduce crackles outside Xcode. Audio System Trace showed deadline misses
  with debugger involvement; the exact mechanism was not proven. Temporary
  traces/exports were deleted at the user's request.

Start with `git status --short --branch` and `git log -5 --oneline`.

### November 9 application changes — committed in 7cb3185

- Navidrome has explicit not-configured/checking/local/remote/unavailable states.
  Prefer a reachable local address, otherwise remote. A saved profile alone
  does not authorize renderer playback. Startup, foregrounding, SOURCE opening
  and NWPathMonitor network changes recheck reachability; concurrent checks
  share work and late/cancelled responses cannot restore old state.
- Playback reuses a verified endpoint between network/foreground checks instead
  of probing a failed local address before every remote track. On an endpoint
  change, the next explicit Play rebuilds the remote preparation and preserves
  the current seek position when supported. No automatic speaker fallback.
- **UPnP requires an active verified local Navidrome connection.** Remote-only
  setup supports system audio only. The renderer never receives the remote URL
  as fallback. Loss of local connectivity pauses active renderer playback;
  explicitly choose System audio to play on the controlling device instead.
  This is a deliberate product policy, not a claim that HTTPS is unsafe.
- SOURCE shows blue **ACTIVE** beside the actual local or remote address's
  heading. No active badge is shown while checking, unavailable or when that
  address has unsaved edits. Reconnect is available after failed reachability.
- A combined library artist credit resolves the searched credited artist using
  MusicBrainz release credits/artist IDs, never comma splitting or the first
  fuzzy artist result. The user confirmed the Steve Khan example works.
- Discography arrows use verified Release-to-Release-group MBID membership,
  not album-title equality. Metadata requests cover the selected artist's owned
  candidates in batches of 25, share the MusicBrainz rate limiter, and cache
  successful results in memory. Ownership always follows the active provider.
- iPad landscape/short windows keep a centered deck whose width is also bounded
  by viewport height. Compact Release artwork is height-limited, and its header
  and metadata scroll together. Home spacing is smaller in compact layouts.
  Real SwiftUI/UIKit release views were rendered on an iPad simulator at
  1180x820, 1133x744 and 820x1180 with a synthetic cover. The temporary rendering
  harness was removed. This was not a full interactive iPad/Stage Manager test.
  The user found landscape much improved. Superseded at larger window sizes by
  the November 10 shared iPad/Duo design above.

### Next session — office AVM check before 2.2 submission

The side-meter presentation is now production code shared by Debug and Release.
The former Duo environment flag and preview-only delegate were removed. Run uses
Release without LLDB again. `SideMeterDeviceLayout` selects phone side layouts
from the system rail/fold geometry; conventional phones keep the original deck.
`DeviceOrientationDelegate` allows all orientations on iPads and on windows with
an iOS 27.1+ fold division (including inactive divisions), keeping conventional
phones portrait-only. No private device names or display APIs are used.

The implementation is shared by iPad and Duo in SideMeterDeckLayout.swift:
- Portrait has a deck and a right-side stereo meter. iPad has explicit outer
  margins and L/R labels. Release cover fills content width; header and metadata
  scroll together. Open portrait Duo uses an 8 pt top inset and public system
  concentric corner radii; closed Duo keeps its 12 pt inset.
- Landscape uses one full-window background, the existing home/settings on the
  left, and the deck/meter on the right. iPad reserves the right half plus normal
  deck margins; Duo keeps its phone-sized deck. Left settings spacing is expanded.
  The right deck omits a duplicate home view. Smaller iPad windows fall back to
  the former single-deck layout.
- The meter uses existing measured PCM RMS, observer leases and Reduce Motion;
  it has no fabricated renderer data and no extra audio/UI timer. A stable empty
  container allows metering to start before the first sample or Player opening.
  Localized active system occlusions constrain the top/bottom separately;
  container-sized bounding frames cannot locate an obstruction and are ignored.
- Card shadows have 24 pt of additional outer clipping room in side layouts;
  individual card content is still clipped to its rounded shape.

Prior Debug simulator checks covered closed/open portrait Duo and open landscape
Duo with real Navidrome playback. iPad Air 11-inch simulator checks covered both
orientations and rotation during playback with live L/R meters. These do not
constitute physical hardware or comprehensive Stage Manager certification.
No synthetic fixture/sample levels remain in app code. Keep normal simulator
signing when installing builds so existing connections retain Keychain access.

Use the normal Release run without LLDB for listening. Do not put real server
addresses, credentials, authenticated stream URLs or SOAP bodies in this log.

1. On the office LAN, open SOURCE: the local address should show ACTIVE with
   local-only or dual-address setup. Select the AVM in OUTPUT and start an album.
2. Check Play/Pause/resume, seek, volume/mute, previous/next and natural track
   transitions. Confirm the displayed track/output follows the actual playback.
3. Lock the iPhone and let several tracks finish. Earlier AVM/Macast successes
   predate November 9 endpoint changes and do not certify the new build.
4. With remote-only setup, verify remote ACTIVE and System audio playback;
   UPnP selection/playback must be unavailable. With both addresses, test
   local -> remote -> local as network/VPN reachability changes. A lost AVM
   connection must not start playback on the phone/Mac speakers automatically.
5. If neither address is reachable, neither address gets ACTIVE. Reconnect
   should recover after connectivity returns. Test a restart away from the LAN.
6. If possible, check iPad landscape and reduced window sizes for reachable
   controls/content. Visual perfection is deferred; inaccessible controls are not.

After these checks, confirm build 11 is unused for App Store version 2.2 (raise
it if already uploaded), archive Release, and validate signing/provisioning in
Organizer. The unsigned verification script cannot perform Store validation.

### Player UI update — 2026-11-06

Expanded source/output metadata now uses one line per source/output, without
SOURCE/OUTPUT headings. The expanded player's reserved row below the seek bar
shows two fine dotted RMS signal meters for native system playback only.
The C callback measures the rendered PCM without modifying it and publishes a
single atomic stereo-energy snapshot. The main actor reads it using existing
10 Hz progress updates; the view adds short interpolation, with no new timer.
Mono is mirrored. The scale is logarithmic (-50 to 0 dBFS), before OS/DAC volume.
UPnP has no local PCM and never displays a fabricated meter. Pause/failure/queue
changes clear the level; route changes clear old system data. Reduce Motion hides
the decorative animation. Collapsed players retain their output-name row.
Tests check stereo RMS, mono/underrun silence, unchanged output samples, the
display scale and pause/renderer/queue transitions. This update is in cba4d7c.
The full `Tools/verify.sh` run passed on 2026-11-06: main macOS tests, generic
iOS device build and all 62 Sync tests.

### Playback safety and testability update — 2026-11-06 (committed in 84d52c7)

- FLAC bridge initialization requires all callbacks and a live context, rejects
  repeat initialization before changing callback/context pointers, and leaves
  rejected wrappers reusable. Tests cover every missing argument and repeat init.
- The common playback coordinator explicitly tracks user intent and session
  lifetime. It skips superseded queued seeks, waits for seeks arriving during
  Play preparation, preserves Play when a newer user seek supersedes an implicit
  replay rewind, and prevents duplicate starts. Reset detaches old-session I/O
  logically: retained old decoders can finish but cannot delay or control new
  output. Pause is immediate; a later Play waits for same-session mutations.
- AudioUnitOutputDriving is an internal start/stop/dispose seam. The default
  driver calls the same Apple APIs; headless tests use the real core, DecodedPCM,
  feeder and C renderer with an inert output driver and controllably blocked
  decoder. They cover Pause, Play, replacement, start failure, non-finite seek,
  stop-before-dispose and release after in-flight cancellation.
- DecodedPCM still cancels before draining the feeder queue. In-flight work
  retains the session until it exits; tests verify Stop can return while old
  seek I/O stays blocked and that the session is freed once that seek returns.
  Do not remove the drain or free the renderer eagerly. Queue identity is now
  per decoder, so another decoder's feeder is not mistaken for this one.
- VU measurement is opt-in at the C boundary, disabled by default. Visible,
  active expanded-player views hold independent UUID leases; backgrounding,
  closing the player or Reduce Motion releases the view's lease. Routing enables
  it only for system playback and preserves that preference for new decoders.
  No signal scan or meter events occur without a request. PCM remains unchanged.
- A local optimized C microbenchmark (five median runs, 512 stereo frames,
  write plus render) measured about 0.124 microseconds/block disabled and 1.124
  enabled. This is a Mac microbenchmark, not an iPhone deadline certification.
  Full-sample double precision was retained; visibility gating saves the work
  entirely when unused. No extra timer was added.
- SearchViewModel accepts an injected coverArtLoader, defaulting to the existing
  shared cache. Library-first search tests now inject no network artwork loader.
  This removes real Cover Art Archive traffic from the barcode pagination test,
  which had exceeded its one-second polling allowance in a full run.

Historical verification: complete Tools/verify.sh passed (main macOS suite, generic iOS
device build, 62 Sync tests). All 23 targeted core/renderer/FLAC tests passed
with Address Sanitizer, including the final per-session feeder identity.
All 36 focused core/renderer/controller tests also passed with Thread Sanitizer;
no data races were reported in that run. A subsequent complete verify.sh run
passed with the additional actual-core replay-versus-explicit-seek regression.
Manual follow-up remains: real iPhone/Mac pause/seek/replay/route changes and
VU visibility/background transitions; no physical AVM was used in this session.

## Current product

- MusicBrainz Search, Release, Tracks, Artist & Discography and Player use the
  iOS/iPadOS card deck and macOS accordion. SOURCE, OUTPUT and help use native
  sheets. Share code except for actual platform differences.
- Home is the deliberate source/output setup; players display the active output.
  macOS has a small library-index creation link on Home.
- This device selects a folder containing library.json, generated by MusiCards
  for Mac or Sync from Picard-tagged files. This is intentional. Display readable
  provider/volume paths; original URLs and security-scoped bookmarks govern access.
  Folder restore avoids blocking startup. Source switching cancels pending
  connection work; sheet dismissal alone does not.
- Navidrome supplies catalog and MBIDs without library.json. SOURCE holds one
  account with optional local-network and remote HTTPS addresses, at least one
  required. Prefer reachable local, otherwise remote; renderers require an
  active verified local connection, with no remote fallback. One unverified
  endpoint can be retained if the other verifies.
- System audio follows OS-selected speakers, USB DAC, Bluetooth or AirPlay.
  Route display is reactive. Names use normal case consistently; expanded
  source/output metadata use one line each. Never fabricate output bit depth.
- UPnP playback is functional for **Navidrome tracks only**, with direct
  server-to-renderer audio, AVTransport/DIDL-Lite, polling, optional volume/mute,
  SetNext staging and existing-renderer-session adoption.
- Discovery: multicast SSDP, bounded local /24 deep search, stored and manual
  address. Passive advertisements are an invisible helper. Tap selects immediately.
- User tests confirmed AVM playback and Macast deep-search discovery, seek,
  volume, transitions, output switching and five tracks with iPhone locked.
  Home multicast discovery remained unreliable. Do not infer certification of
  all renderers or sample-level gapless from these observations.
- Search scope, consolidated resets and origin-preserving barcode/Shazam retries
  are implemented. Availability is strictly Release-MBID based, not fuzzy names.
- Wikipedia prefers English, otherwise an artist-appropriate available language;
  the link displays the actual language code.

## Review fixes committed in 673e02a — 2026-11-02

1. Local-HTTP validation parses complete IPv4 and explicit local IPv6 ranges.
   Public, malformed and numeric-disguised hosts are rejected. Stream URL building
   independently checks local-only HTTP; the legacy ping bypass cannot permit
   public HTTP. Remote HTTPS remains supported.
2. Shared AudioPlaybackOperationCoordinator preserves latest user intent:
   Pause cancels seek auto-resume; Stop/replacement invalidates late results.
3. Play waits for decoder mutations; seeks serialize and only the latest resumes.
   C reset takes an atomic render-access flag while changing cursors. The callback
   never waits: it emits silence if reset holds the flag. Feeder writes/reset
   stay on the serial feeder queue. Seek UI publication checks queue generation.
4. UPnP STOPPED/NO_MEDIA_PRESENT advances only with known end-of-track evidence,
   within at most two seconds. Early/unknown-duration stops pause without consuming
   the queue; ERROR_OCCURRED reports failure. Last position/duration cover devices
   that reset position on Stop. Stale polls are invalidated.
5. SSDP LOCATION must be local HTTP(S). URLBase and service endpoints stay on the
   discovered host; different ports are allowed. Discovery and SOAP refuse HTTP
   redirects, including ones that could forward a token-bearing SOAP body.

Cross-host descriptions and redirecting renderers are intentionally rejected.
Retest AVM/Macast compatibility. A selected renderer still receives a reusable
Navidrome token by protocol design. This does not authenticate devices or secure
an untrusted LAN; DNS identity is not cryptographic. Never log authenticated
stream URLs or SOAP bodies. Do not loosen endpoint policy without a concrete,
documented compatibility requirement.

Regression tests cover disguised/public hosts, renderer stream validation,
hostile device/service URLs, same-host different ports, real loopback redirects,
Pause/Play/Stop during suspended seek, superseded seeks, concurrent C reset/render
and early renderer Stop. Existing natural-end/SetNext tests must remain green.
These five fixes and the later playback safety changes above are committed.

## Verification

Run `./Tools/verify.sh`: whitespace, main macOS tests, generic iOS device build
without signing, then Sync macOS tests. It does not run iOS tests or validate
Store provisioning. The latest full run on 2026-11-09 passed all 261 main-app
macOS tests, the generic iOS device build and all 62 Sync tests. The earlier
November 6 sanitizer results are historical; sanitizers were not rerun for the
November 9 UI/endpoint changes. iPad simulator build/render validation worked
on November 9; do not confuse the limited size fixtures with a full interactive
landscape, Split View or Stage Manager test.

Manual follow-up: seek → Pause, paused seek → Play, rapid seeks, output switching,
early renderer Stop and normal track transitions on physical Apple devices and
AVM/Macast. No physical renderer was used by the agent for the November fixes.
Keep audio quality checks separate from sanitizer/debugger timing.

## Architecture and next work

Read PLAYER_ARCHITECTURE.md for product decisions; current code and this handoff
supersede its historical placeholders. Relevant files under MusiCards/:

- App/MusiCardsAppModel.swift: composition and selection/load coordination.
- Playback/PlaybackController.swift: queue, commands and generations.
- Playback/AudioUnitPlaybackCore.swift: shared lifecycle and operation coordination.
- Playback/MacSystemPlaybackEngine.swift and IOSSystemPlaybackEngine.swift:
  platform device/session policy.
- Playback/MCPPCMRenderer.c: realtime consumer; no blocking, allocation, logging
  or Swift actor entry in the callback.
- Playback/LocalAudioFileDecoder.swift, RemoteAudioFileDecoder.swift,
  LibFLACRemoteAudioDecoder.swift, MCPFLACDecoderBridge.c: decoder/feeder path.
- RemoteLibrary/HTTPRandomAccessByteSource.swift: remote range reads.
- Playback/UPnP/: discovery, endpoint policy, SOAP and renderer transport.
- LibraryAccess/ and RemoteLibrary/: providers, Navidrome and credentials.
- ViewModels/SearchViewModel.swift: search and progressive merging.

See Documentation/MusiCards_Roadmap.md. Current priority is hardening/release
verification of existing UPnP playback. Local hog/exclusive mode and local gapless
remain deferred. Broader filtering and mini-player are optional decisions.
Do not start broad AppModel/SearchViewModel refactoring from line counts alone.
An independent decoder/C-bridge memory-safety audit remains worthwhile and was
not completed by this review.

Historical references:
- Documentation/Experiments/MusiCards_Navidrome_AVM_handoff.md
- Documentation/MusiCards_Roadmap_No_3_ UPnP_Renderer_Task.md
- Tools/UPnP/navidrome_avm_setnext_probe.command

## Sync and collaboration

Sync is a separate macOS Apple-silicon app (project 1.0/build 2). Preserve one-way
Check → Preview → Sync → Verify, real rsync progress, deletion previews and NFC/NFD.
Before editing read Documentation/MusiCards Sync/MusiCards-Sync_base_info.md,
NFD-NFC.md there, and ThirdParty/rsync/README.md and NOTICE.md. Preserve third-party
licensing/provenance and its dedicated UI.

Main app targets Apple-silicon macOS and iOS/iPadOS 26+. Multicast approval was
enabled by the user; macOS UDP discovery uses client/server sandbox capabilities.
Do not change signing/capabilities speculatively or rename Keychain services and
preference keys without migration.

MetaBrainz 2.0 announcement was published. Prepared Reddit/other promotional copy
was not confirmed published. Do not infer Store or announcement publication.

Preserve unrelated edits, explain consequential work and stay within approved
scope. Do not commit, push or publish implicitly. Update this file after material
sessions; commit/push intended changes before switching Macs and inspect Git on
the destination machine.
