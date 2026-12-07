# Build, verification and release

Configuration checked: 2026-12-05. Current development versions and latest results
are owned by [the handoff](codex_handoff.md); Store availability is separate.

## Workspace and targets

| Scheme | Project | Platforms | Bundle ID |
| --- | --- | --- | --- |
| MusiCards | `MusiCards Release Viewer.xcodeproj` | iOS/iPadOS 26.0+, macOS 26.0+ | `hu.hildgyorgy.musicards` |
| MusiCards Sync | `MusiCardsSync.xcodeproj` | macOS 26.0+ | `hu.hildgyorgy.MusiCards-Sync` |

Open `MusiCards.xcworkspace` for both. Main tests are `MusiCardsTests`; Sync tests
are `MusiCards SyncTests`, both macOS-hosted. App targets use Swift 6, approachable
concurrency and MainActor default isolation; test-target isolation differs.
App-target deployment settings override higher project-level defaults. The main app
sets `ARCHS[sdk=macosx*] = arm64`; Sync excludes x86_64. Preserve Apple-silicon-only
distribution.

The installed toolchain inspected for this guide is Xcode 27.2 (27B52). Source
uses availability-gated iOS 27.1 fold APIs; an older SDK is not guaranteed to
compile it merely because runtime deployment is 26.0. Use the known toolchain
or validate another explicitly. Do not raise deployment targets speculatively.

The main Run scheme uses Debug without LLDB for iPhone development signing.
Test and Sync Run use Debug. Both Archive actions use Release. Use an explicit
Release build outside LLDB for audio listening checks.

## Dependencies and signing boundaries

- The original app and Sync source code uses the root [MIT license](../LICENSE).
  This does not change third-party component terms or prove that a packaged
  binary contains every required notice; inspect the actual distribution.
- Workspace Package.resolved pins sbooth `flac-binary-xcframework` 0.2.0 and
  `ogg-binary-xcframework` 0.1.3. These package versions are not upstream codec
  release numbers. An update requires explicit compatibility review/testing.
- Sync bundles rsync 3.5.0 separately. Preserve its executable, official source
  archive, build script, checksums and licenses under `ThirdParty/rsync/`.
  [The provenance guide](../ThirdParty/rsync/README.md) owns exact build details.
- Main macOS entitlement file enables sandbox, outgoing/incoming networking,
  user-selected read/write files and app-scope bookmarks. Incoming networking
  serves SSDP responses and the short-lived playlist handoff, not a general server.
- iOS declares multicast and CarPlay audio entitlements; the distribution
  profile must authorize both. CarPlay audio requires Apple's entitlement
  approval and regenerated matching development/distribution profiles before
  signed device testing or distribution. This project uses manual signing for
  the iPhone SDK. Debug uses `MusiCards dev` with Apple Development and a
  registered iPhone. Release uses `MusiCards App Store` with Apple Distribution
  for archiving. macOS uses automatic signing. Verify the scene manifest and
  entitlements in the built product; an unsigned build only checks compilation.
  On 2026-12-07, this Mac's installed `MusiCards App Store` profile lacked both
  CarPlay Audio and multicast, while its certificate matched a valid local
  Apple Distribution identity. Regenerate the distribution profile with both
  App ID capabilities and install it before the next signed iOS archive.
  Info/config declares local networking, camera/microphone/Apple Music usage and
  background audio. Inspect the built app's merged plist/profile for a release.
- Sync has hardened runtime and App Sandbox disabled in its project settings;
  it is a separate SSH/rsync utility. Do not assume it follows the main app's
  App Store distribution/signing path or turn sandboxing on as cleanup.
- Both products have PrivacyInfo.xcprivacy. Main declares no tracking/collected
  data and required-reason entries for defaults/timestamps; Sync currently declares
  no tracking/collected data. These files are declarations, not a completed privacy
  audit or proof that a future API addition needs no review.

## Reproducible local checks

From the Git root:

```sh
./Tools/verify.sh
```

It checks the diff, runs main macOS tests, builds a generic iOS device app and runs
Sync macOS tests with signing disabled. It stops on failure. It does not run iOS
unit tests, physical playback, archives or Store validation.

The [GitHub Actions verification workflow](../.github/workflows/verify.yml) runs
the same script for pull requests and manual dispatch. It uses GitHub's arm64
`xcode-27` runner and selects Xcode 27.2 explicitly; the runner image currently
lists that toolchain, but a successful hosted run has not yet been observed.
It caches Xcode's Swift package downloads keyed by the committed workspace
`Package.resolved`. No signing or distribution credentials are used. Private-repo
macOS runner usage can consume paid GitHub Actions capacity; check the account's
plan and usage before enabling frequent runs.

For explicit Release products:

```sh
xcodebuild -workspace MusiCards.xcworkspace -scheme MusiCards -configuration Release -destination 'platform=macOS' build
xcodebuild -workspace MusiCards.xcworkspace -scheme MusiCards -configuration Release -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
```

To listen on Mac outside Xcode, use Xcode's Products → MusiCards.app → Show in
Finder, then launch that app directly. The path is machine-specific DerivedData,
not necessarily /Applications. Duplicate Debug/Release/archive products can exist;
identify them before removing any. Do not delete user library/settings/Keychain.

Offline diagnostic tests (loopback networking permission may be needed):

```sh
python3 -B -m unittest discover -s Tools/UPnP -p 'test_didl_playlist_probe.py'
```

## Before distributing the main app

1. Confirm intended version/build in both configurations and availability of that
   build number in App Store Connect. Do not bump automatically or reset user edits.
2. Run current automated checks. Review relevant storage/profile upgrade behavior,
   privacy declarations, dependency licenses and platform availability.
3. Physically smoke-test native playback and the affected SOURCE/OUTPUT/UI paths.
   For UPnP: change albums from two devices, Pause/Resume/Stop/volume, close both
   apps across multiple transitions, album-end Stop and later rejoin with artwork.
   Include endpoint changes and no silent speaker fallback; no universal claims.
4. Archive each intended platform in Release. Validate the built architectures,
   signature, merged entitlements and provisioning (especially iOS multicast).
5. Review Organizer validation and export/distribution signing separately from a
   successful local archive. TestFlight/Store upload and submission require user
   authorization; do not infer they happened from a local product or old chat.
6. Update What's New, description/reviewer notes and screenshots only as needed.
   Explain optional local/Navidrome/renderer setup and provide an actionable demo
   when required. Never place personal server credentials in repository docs.
7. Record the actual tested/submitted/approved version and date in the handoff.
   A signed archive, submitted build and live Store version are different states.

For Sync packaging preserve the separate-component license/source material in
[ThirdParty/rsync](../ThirdParty/rsync/README.md). Historical packaging intentions
are not evidence that a distributable DMG or notarization has been completed.
