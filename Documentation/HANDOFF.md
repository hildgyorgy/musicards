# MusiCards handoff

Updated **2026-12-24**. Start at [README](../README.md) and [AGENTS.md](../AGENTS.md).

## Current checkout

- The release artwork and search updates build on local commit `9f16958`.
  Check the working tree and branch before switching Macs or preparing a release.
- The merged window-drag branch was removed locally. The UPnP prototype branch
  was removed locally and on origin after the seek and SOAP Fault regressions
  passed.
- Project versions are **MusiCards 2.6 (15)** and **MusiCards Sync 1.0 (2)**.
  These are development versions. The current Store build and submission status
  have not been verified.
- Apple approved CarPlay Audio and the owner enabled it on the iOS App ID.
  The signed iOS Release archive 2.5 (14) from 2026-12-07 verified the CarPlay
  Audio and multicast entitlements in the app and embedded profile. A signed
  macOS Release archive for 2.5 (14) passed strict signature verification on
  2026-12-12. Store validation and upload were outside those checks.

## Latest verification

- A live MusicBrainz comparison for Become Desert preserved the edition
  fields used by the app with `artist-credits+labels+media`. The expanded release
  and recording responses contained the same composer credit as the separate
  work lookup. Tests cover request parameters, embedded credits and fallbacks.
- In a macOS harness, 100 repeated reads of the two Navidrome editor properties
  went from 200 credential-store calls to zero in each tested profile state.
  Three half-second local decoder pauses went from 50 timer callbacks to zero
  each. Playback and resume each delivered about 50 callbacks per half-second.
  The measurements used test credentials and an inert audio driver.
- Round 7 separates artist, release, recents, discovery and playback-start
  responsibilities from deck navigation. The Release card bounds borrowed
  streaming lookups, version pagination can retry, and Sync asks twice before
  deleting more than 100 files. Automated tests cover the visibility and request
  limit, retry and playback entry points, and the Sync deletion threshold.
  An unchanged local manifest entry leaves its SwiftData audio record clean.
  Full verification passed for both macOS suites, the unsigned iOS build and
  the Python UPnP tests. Physical view and confirmation checks remain open.
- The release card and search results publish metadata independently of
  artwork. Gated-cover regressions cover cached TIFF decoding, failed and
  stale cover responses, PNG output and preserving artwork in the queue.
  Full verification passed on 2026-12-24 after a retry. The previous run
  failed in the Sync rsync cancellation test while reading the child PID.
- Removed three unused legacy icon assets. The macOS and iOS app icon files,
  compiled asset catalogs and icon plist entries matched before and after.
- The standalone AVM SetNext probe accepts addresses interactively or as
  arguments. Offline fixtures checked argument forwarding, SSDP fallback and
  the playback confirmation. The updated probe has yet to run on hardware.
- Round 6 finishes with checked `Sendable` for the recent-content snapshots,
  a 26.0 deployment baseline and one iOS source for each plist key. The
  generated macOS and iOS app plists matched their baseline. Sync added
  its copyright entry.
- [`Tools/verify.sh`](../Tools/verify.sh) includes the offline UPnP playlist
  tests. CI supplies the base commit for the whitespace check. On 2026-12-23
  verification passed from fresh DerivedData on macOS and iOS, including both
  macOS test suites and all ten Python tests. Xcode reported skipped App
  Intents metadata extraction for targets without the framework.
- The test hosts skip live startup. During the isolation check, both production
  preferences domains and the readable storage paths matched before and after
  the run. The comparison could not access five protected entries.
- The deadline-based wait and gated-response changes passed 20 repetitions of
  132 MusiCards tests and 27 Sync view-model tests. See [Release](RELEASE.md)
  for fixture conventions and verification commands.

## Open manual verification

- On iPhone and iPad, check deck drag cleanup, post-dismissal presentation,
  SOURCE/OUTPUT picker layout and VoiceOver. Include iPad Split View and Stage
  Manager sizing, plus SOURCE profile migration on a device.
- On iPhone, check Shazam permission, recognition, failure, cancellation or
  timeout, then explicit Play to verify audible resume. In Apple Music, change
  tracks within an album and then switch albums to check the Now Playing offer.
  Check Navidrome playback through a brief network interruption and recovery.
- On a physical UPnP renderer, check repeated volume drags, multicast discovery,
  OUTPUT switching and cross-device album takeover. Whole-album independence
  depends on confirmed DIDL_S support. See [playback contracts](../PLAYER_ARCHITECTURE.md).
- Recheck My Library discography with the original Grieg release and borrowed
  streaming links with the Kurt Elling editions.
- For Sync, check live SSH pairing and host fingerprint approval, quit during
  transfer, confirmation keyboard behavior and the second deletion prompt.
  Also check a repeated dry run with accented names on HFS+ or exFAT, and
  remaining changes caused by NAS system directories. Automated coverage used
  disposable directories and isolated transport fixtures. See the [Sync guide](<MusiCards Sync/MusiCards-Sync_base_info.md>).
- Before release, check the exact signed build on a physical iPhone and car.
  Include cold launch while locked, local and Navidrome SOURCE, routing and
  reconnect. A prior drive was reported successful without a recorded build ID
  or scenario list. Follow the [release checklist](RELEASE.md#before-distributing-the-main-app)
  for signing, version availability and Store verification.

## Where to continue

Use the [documentation map](../README.md#start-here) for current behavior and
the [roadmap](MusiCards_Roadmap.md) for priorities. Superseded briefs and earlier
verification details are available in the Git history.
