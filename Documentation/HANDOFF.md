# MusiCards handoff

Updated **2027-01-02**. Start at [README](../README.md) and [AGENTS.md](../AGENTS.md).

## Current checkout

- The Watch companion is on `origin/main` at `b5bcf1c`.
- Project versions are **MusiCards 2.6 (15)** and **MusiCards Sync 1.1 (3)**.
  The iOS (with watchOS) and macOS 2.6 (15) builds were uploaded on 2026-12-29.
  The owner reported submitting both versions and receiving iOS approval.
  The macOS review and storefront availability have not been verified.
- The watchOS companion shows the current front cover, track title and artist
  with circular Previous, Play/Pause and Next buttons,
  a seek bar for tracks with a known duration, and tap-to-open credits for
  the current recording. Run it with the
  [Watch scheme](RELEASE.md#workspace-and-targets).
- Apple approved CarPlay Audio and the owner enabled it on the iOS App ID.

## Latest verification

- The Apple-silicon MusiCards Sync **1.1 (3)** Release DMG was signed with
  Developer ID and accepted by Apple's notary service on 2026-12-31.
  The stapled ticket validated, and Gatekeeper accepted both the DMG and
  its mounted app. Apple submission ID `45ee0d39-ca91-4db3-a708-30b510da8ce8`.
  The [support page](https://hildgyorgy.github.io/app-support/musicards-sync/)
  published the DMG on 2027-01-02 from `app-support` at `ae32958`. The public
  download matched the release SHA-256 and its notarization ticket validated.
- The macOS Sync suite passed all 113 tests on 2026-12-31. The Syncthing
  regression covers Check, approved Sync and Verify in disposable folders,
  including index publication and destinations without Syncthing. A local
  remote-shell fixture also verified the filters with bundled rsync 3.5.0 on
  both ends. See the [Sync guide](<MusiCards Sync/MusiCards-Sync_base_info.md#syncthing-on-a-mirror-destination>).
- The local iOS Release archive **2.6 (15)** from source commit `b5bcf1c`
  passed strict signature verification on 2026-12-29. Its embedded Watch app
  also reports 2.6 (15) and has a matching iPhone companion ID. Both bundles
  use the same Apple Distribution certificate with their own App Store
  profiles. The iOS app and profile include CarPlay Audio and multicast.
- The macOS Release archive **2.6 (15)** from source commit `b5bcf1c` was
  archived and exported locally as a signed Mac App Store package on 2026-12-29.
  The Apple-silicon app and metadata worker passed strict signature verification.
  The app is sandboxed and the worker inherits its sandbox. The build includes
  the Liquid Glass SOURCE and OUTPUT selectors.
- The Watch companion built for watchOS Simulator and is embedded in the unsigned
  iOS build. Checks with fixture data on 42 mm and 46 mm simulators covered the
  player layout, tap-to-open credits, page swipes, heading alignment and seeking.
- Signed MusiCards 2.6 (15) Debug builds installed and launched on an iPhone 18 Pro
  and Apple Watch Series 11, both on 27.3.1. The owner confirmed playback
  controls and seeking with the iPhone locked. The Watch also followed the
  active recording’s Performers page and replaced the Grieg/Schumann cover
  with the Kurt Elling cover on album change. The owner confirmed that tapping
  a credit heading returns to the player. The final blue-title build installed
  and launched on the physical Watch.
- Watch regressions cover progress projection, seek messages, bounded artwork
  thumbnails and decoding older messages.
- Full verification passed on 2026-12-31 for both macOS suites, the unsigned
  iOS build and the Python UPnP tests. The Sync cancellation regression
  previously passed 15 consecutive runs after the fixture fix.
- Search regressions simulate a later artist or release page failing and retry
  the same offset with the previous results still visible.
- Sync tests introduce a destination-only file after preview and verify that
  rsync preserves it when zero deletions were allowed. The coordinator keeps
  the index unpublished when the deletion cap is reached. The cancellation
  fixture publishes the child PID atomically before the test reads it.
- Earlier checks covered artwork compatibility and delayed loading, MusicBrainz
  request fields and composer fallback, test-storage isolation and local
  playback and credential-store changes. Details are in the topic docs and Git
  history.

## Open manual verification

Record the app build, OS and device or destination for each run, together with
steps, expected behavior and the observed result. Start with the app and renderer
flows, use a disposable destination for destructive Sync checks, and run the
CarPlay scenarios on the signed release candidate.

- Finish the Watch test with tracks with distinct credits and recovery after
  disconnect. Check seeking across both system audio and a selected UPnP renderer.
- On iPhone and iPad, check deck drag cleanup, post-dismissal presentation,
  SOURCE/OUTPUT picker layout and VoiceOver. Include iPad Split View and Stage
  Manager sizing and SOURCE profile migration. On iOS and macOS, use a temporary
  Navidrome profile to check that Cancel keeps it and Delete removes only the
  named profile.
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
  disposable directories and isolated transport fixtures. Live Umbrel SSH and
  Syncthing replication remain manual checks. See the [Sync guide](<MusiCards Sync/MusiCards-Sync_base_info.md>).
- Before release, check the exact signed build on a physical iPhone and car.
  Include cold launch while locked, local and Navidrome SOURCE, routing and
  reconnect. A prior drive was reported successful without a recorded build ID
  or scenario list. Follow the [release checklist](RELEASE.md#before-distributing-the-main-app)
  for signing, version availability and Store verification.

## Where to continue

Use the [documentation map](../README.md#start-here) for current behavior and
the [roadmap](MusiCards_Roadmap.md) for priorities. Superseded briefs and earlier
verification details are available in the Git history.
