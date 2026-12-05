# MusiCards — current handoff

Updated: **2026-12-05**. Read [AGENTS.md](../AGENTS.md) and [README.md](../README.md)
first. This file is the current snapshot, not a development diary. Replace stale
statements rather than appending another contradictory checkpoint.

## Checkout and release identity

- The CarPlay implementation is commit `002a576` (`carplay`) on `main`; its
  presence on GitHub was checked directly on 2026-12-05. Confirm the latest
  handoff commit is on GitHub before switching Macs.
- Project settings: **MusiCards 2.5 / build 14**; **Sync 1.0 / build 2**.
  Do not reset these from older screenshots or archive notes.
- Both apps are established working products. Earlier main-app submissions and
  approvals were reported by the user. Availability of the current 2.5/build 14
  in the Store has not been verified; project version is not publication evidence.
- Repository memory is now organized: README/AGENTS entry, this current snapshot,
  focused topic docs and marked history. Local links/configuration are checked;
  see [the migration record](History/2026-12-05-documentation.md) for the audit.
- The iOS CarPlay entitlement was declared in `002a576`. Signing profiles,
  dependencies, versions and release uploads remain as before.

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

- CarPlay audio scene added for the active local/Navidrome playable release
  catalog, with cover/title/artist pages and the system Now Playing template.
  Album selection uses exact release MBIDs and the existing queue builder;
  browsing selection is independent. CarPlay switches to system audio and stops
  an active UPnP session before playback. Pending album starts are scoped to
  the CarPlay connection and cancelled on disconnect. Phone OUTPUT changes
  during the connection save the preference without interrupting system audio.
  The macOS regressions cover a late metadata response after reconnect and a
  renderer selection while metadata is loading. `./Tools/verify.sh` passed
  (MusiCards macOS tests, unsigned iOS build, 69 Sync macOS tests).
  A signed Xcode build failed with “Entitlement
  com.apple.developer.carplay-audio not found and could not be included in
  profile.” The key is valid; the Apple Developer team/profile does not yet
  authorize it. CarPlay Audio approval is pending. No signed
  installation or CarPlay Simulator run has succeeded yet.
- The owner chose MIT for the original app/Sync source code; the root `LICENSE`
  and README now record it. Third-party components keep their own terms.
  CI workflow prepared locally for pull requests and manual runs using the
  `xcode-27` arm64 runner with Xcode 27.2 and `./Tools/verify.sh`. No GitHub-hosted
  run has been observed. The README records setup and third-party notices.
  Historical docs use example LAN hosts/addresses instead of personal ones;
  Git history was not rewritten.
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
- Explicit remote FLAC seeking is unsupported. Local exclusive/hog mode and
  gapless enhancements are deferred. Output bit depth is not invented.
- Sync's UTF-8-MAC → UTF-8 conversion has a recorded emoji-filename limitation;
  Hungarian accented-name copy was tested. Remote symlink/path safety is not a
  full remote filesystem audit. See the Sync guide before changing normalization.
- Comprehensive iPad Stage Manager/Split View sizing, post-profile-migration
  device checks and fresh Store provisioning/acceptance remain separate evidence.
- No new implementation task is automatically authorized by the roadmap.

## Next session / switching Macs

1. Fetch/pull `main` on the other Mac and verify it contains `002a576` and this
   handoff update. This checkout's Archives and DerivedData products do not
   travel with Git.
2. After Apple approves CarPlay Audio, enable that capability on App ID
   `hu.hildgyorgy.musicards` in Certificates, Identifiers & Profiles. Generate
   new development and distribution profiles containing it. In Xcode choose
   manual signing and the matching profile for the iOS app; keep the multicast
   entitlement authorized too. Do not remove the valid CarPlay key to silence
   the current signing error.
3. Build and install on an iPhone connected by USB. In Xcode 27.2 Device Hub,
   open Device → CarPlay Simulator. Check active local/Navidrome album list,
   artwork, paging, album playback/Now Playing, system/car audio routing,
   phone browse independence, disconnect during album startup, phone OUTPUT
   changes during startup and playback, reconnect and source switching. Then
   test in a real CarPlay system; unsigned checks do not cover these behaviors.
4. Run `./Tools/verify.sh` after any fixes and update this snapshot with actual
   signed-device evidence. Check SOURCE profiles separately if preparing release.

Older notes and superseded claims are indexed in
[the migration record](History/2026-12-05-documentation.md).
