# MusiCards

MusiCards is an album-first MusicBrainz release browser and personal music player
for iPhone, iPad and Apple-silicon Mac. Artwork, credits, classical works and
release editions are central; playback connects the metadata to the listener's
own music. MusicBrainz browsing works without a music library or MusiCards account.

The Apple Watch companion prototype controls the iPhone's Player and shows
the current track's MusicBrainz credits.

The five content cards are Search, Release, Tracks, Artist & Discography and
Player. Home contains SOURCE and OUTPUT setup. Playback can use an indexed local
folder or Navidrome; output is system audio or a compatible UPnP renderer.

**MusiCards Sync** is a separate macOS utility in the same workspace. It makes
one-way destination copies of a music archive and generates/transfers the shared
`library.json` index. It is not a requirement for Navidrome browsing or playback.

## Start here

Read [AGENTS.md](AGENTS.md), then [the current handoff](Documentation/HANDOFF.md).
The handoff records the development version, recent evidence, limitations and the
next starting point. Source is authoritative for implementation; decision records
preserve intent that cannot be reconstructed reliably from code alone.

| Document | Responsibility |
| --- | --- |
| [Architecture & platform boundaries](Documentation/ARCHITECTURE.md) | Composition, state, concurrency and code map |
| [Data model](Documentation/DATA_MODEL.md) | MusicBrainz identity, matching, indexing and persistence |
| [Integrations](Documentation/INTEGRATIONS.md) | MusicBrainz, artwork, Navidrome, UPnP and Apple services |
| [Design](Documentation/DESIGN.md) | Visual intent, shared components and platform behavior |
| [Playback contracts](PLAYER_ARCHITECTURE.md) | Audio lifecycle, queue ownership and renderer safety |
| [Build & release](Documentation/RELEASE.md) | Schemes, dependencies, verification and distribution |
| [Decisions](Documentation/DECISIONS.md) | Important choices, rejected approaches and revisit conditions |
| [Roadmap](Documentation/MusiCards_Roadmap.md) | Agreed priorities, deferred work and uncommitted ideas |
| [Sync guide](<Documentation/MusiCards Sync/MusiCards-Sync_base_info.md>) | Utility architecture, workflow and regressions |
| [Tools](Tools/README.md) | Indexer, verification and UPnP diagnostic controller |

## Development

Use `MusiCards.xcworkspace`; it contains both Xcode projects. The `MusiCards`
and `MusiCards Sync` schemes each have a macOS-hosted test target. The
`MusiCards Watch` scheme runs the companion on watchOS 26.0+.
The main app targets iOS/iPadOS 26.0+ and macOS 26.0+. Mac products are Apple silicon
only. Fold/rail APIs are availability-gated. See [Build & release](Documentation/RELEASE.md).

```sh
open MusiCards.xcworkspace
./Tools/verify.sh
```

The main app's Run action uses Debug without LLDB for iPhone development signing.
See the release guide for explicit Release builds and listening outside Xcode.

## Music sources and output

For a local library, tag releases with MusicBrainz identifiers (Picard is the
supported tagging workflow). Create `library.json` with the Mac app's generator,
MusiCards Sync, or [`Tools/generate_library.py`](Tools/generate_library.py), then
select that folder in SOURCE. iOS imports an existing index; it does not scan a
folder to generate one. Navidrome requires no `library.json`: add its address
and account in SOURCE, then use Connect to verify the active connection. Choose
system audio or a discovered compatible UPnP renderer in OUTPUT. UPnP playback
requires a verified local Navidrome endpoint reachable by the renderer.

Implementation: Swift 6, SwiftUI, SwiftData, Apple audio/media frameworks, a C PCM
renderer and FLAC bridge, Accelerate and Network. Swift packages provide libFLAC
and libogg binaries. Sync uses a separately bundled rsync executable and OpenSSH.
Dependency pins, licensing and signing boundaries are documented in the release
and Sync guides; no package update is implied by opening the workspace.

## Licensing and status

The original MusiCards and MusiCards Sync source code is licensed under the
[MIT License](LICENSE), copyright © 2026 György Hild. No registration is needed.
This license does not replace third-party licenses or grant rights to third-party
artwork and music.
The bundled components retain their own licenses: [libFLAC](MusiCards/Resources/ThirdPartyLicenses/libFLAC-LICENSE.txt),
[libogg](MusiCards/Resources/ThirdPartyLicenses/libogg-LICENSE.txt), and the
separate rsync executable ([GPLv3 and source provenance](ThirdParty/rsync/README.md),
[notices](ThirdParty/rsync/NOTICE.md)).

Both apps are working products. The current development versions, verification
results and limits are recorded in [the handoff](Documentation/HANDOFF.md);
a local version number does not establish Store availability.

## Scope and history

MusicBrainz Explorer (webapp), MusiRenderer and the app-support website are separate
projects. This repository documents interoperability, not their implementations.
Superseded briefs and experiment notes are available in the Git history.
