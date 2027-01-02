# Build, verification and release

Configuration checked: 2026-12-21. Current development versions and latest results
are owned by [the handoff](HANDOFF.md); Store availability is separate.

## Workspace and targets

| Scheme | Project | Platforms | Bundle ID |
| --- | --- | --- | --- |
| MusiCards | `MusiCards.xcodeproj` | iOS/iPadOS 26.0+, macOS 26.0+ | `hu.hildgyorgy.musicards` |
| MusiCards Watch | `MusiCards.xcodeproj` | watchOS 26.0+ | `hu.hildgyorgy.musicards.watchkitapp` |
| MusiCards Sync | `MusiCards Sync.xcodeproj` | macOS 26.0+ | `hu.hildgyorgy.MusiCards-Sync` |

Open `MusiCards.xcworkspace` for both. Main tests are `MusiCardsTests`; Sync tests
are `MusiCards SyncTests`, both macOS-hosted. App targets use Swift 6, approachable
concurrency and MainActor default isolation; test-target isolation differs.
Project and app-target deployment settings use 26.0. The main app
sets `ARCHS[sdk=macosx*] = arm64`; Sync excludes x86_64. Preserve Apple-silicon-only
distribution.
MusiCards builds the `AppIcon` set from
[`MusiCards/Resources/Assets.xcassets`](../MusiCards/Resources/Assets.xcassets) for
iOS and [`MusiCards/MusiCardsMac/Assets.xcassets`](../MusiCards/MusiCardsMac/Assets.xcassets)
for macOS.

The installed toolchain inspected for this guide is Xcode 27.3 (27C47). Source
uses availability-gated iOS 27.1 fold APIs; an older SDK is not guaranteed to
compile it merely because runtime deployment is 26.0. Use the known toolchain
or validate another explicitly. Do not raise deployment targets speculatively.

The main Run scheme uses Debug without LLDB for iPhone development signing.
Test and Sync Run use Debug. Both Archive actions use Release. Use an explicit
Release build outside LLDB for audio listening checks.

The iOS build embeds the Watch companion in `MusiCards.app/Watch`.
For a paired-device development check, run the iOS app and then choose the
`MusiCards Watch` scheme and its paired watch in Xcode. Use the same team
for both targets and keep their version and build number aligned.
Check the Watch bundle and its signing when validating a signed iOS archive.
For an App Store archive, use a Watch App Store provisioning profile for
`hu.hildgyorgy.musicards.watchkitapp` issued with the same Apple Distribution
certificate as the iOS profile. The Watch Debug configuration uses automatic
development signing. With the current project settings, select the Watch
distribution profile for the local archive using an Xcode configuration file
outside the repository:

```xcconfig
CODE_SIGN_STYLE[sdk=watchos*] = Manual
CODE_SIGN_IDENTITY[sdk=watchos*] = Apple Distribution
PROVISIONING_PROFILE_SPECIFIER[sdk=watchos*] = MusiCards Watch App Store
```

Set `XCODE_XCCONFIG_FILE` to that file when running
`xcodebuild -workspace MusiCards.xcworkspace -scheme MusiCards -configuration Release -destination 'generic/platform=iOS' -archivePath <path> archive`.
Verify the version, build number, companion bundle ID and distribution
signatures of both apps inside the archive.

The macOS Release archive uses Apple Development with the project's automatic
signing. To produce a local Mac App Store package, export the archive with
`method=app-store-connect` and `destination=export` in the export options.
Set `manageAppVersionAndBuildNumber=false` to preserve the chosen build number.
Verify the installer signature and the exported app's Apple Distribution
signature, including its embedded metadata worker.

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
  approval and matching development/distribution profiles before signed device
  testing or distribution. iOS Debug uses automatic signing with Apple
  Development: Xcode registers a connected test device and maintains its
  development profile. Keep the approved CarPlay Audio and multicast capabilities
  enabled on the App ID. iOS Release uses `MusiCards App Store` and the
  `iPhone Distribution` signing identity setting for archiving. macOS uses
  automatic signing in Debug and Release. Verify the scene manifest and
  entitlements in the signed product.
  The macOS metadata worker inherits the MusiCards app sandbox. Keep
  `CODE_SIGN_INJECT_BASE_ENTITLEMENTS` disabled on the worker target.
  See [Apple's helper tool signing guide](https://developer.apple.com/documentation/xcode/embedding-a-helper-tool-in-a-sandboxed-app).
  If Xcode reports missing CarPlay Audio or multicast, inspect the installed
  distribution profile. Regenerate it with both App ID capabilities and verify
  that the archived app embeds the updated profile.
  For a new iPhone or iPad, select the device in Xcode and Run the Debug scheme;
  sign in to the correct team and accept device registration if prompted. Do not
  add test devices to the App Store profile. If automatic signing fails, inspect
  whether the App ID's approved capabilities are enabled for development and
  whether the account can register devices before creating profiles manually.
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

It checks the diff, runs the Python 3 UPnP probe tests and runs the two macOS
test suites and generic iOS build with signing disabled. It stops on failure.
It does not run iOS unit tests, physical playback, archives or Store validation.

The macOS XCTest hosts suppress live app startup. Use the MusiCards test model
factory for isolated defaults, library, credentials and recents. Sync test
fixtures use unique defaults suites.

Both test targets share `eventually` in `TestSupport` for observable state
changes. Use a five-second deadline for polling and let tests explicitly
release and await delayed fixture responses when checking async ordering.
MusiCards test doubles share catalog lookup, playback call counting and
byte-range fixture responses through `MusiCardsTests/Support`. Keep
scenario-specific tracking and injected failures beside their tests.

The [GitHub Actions verification workflow](../.github/workflows/verify.yml) runs
the same script for pushes to `main`, pull requests and manual dispatch. It uses
GitHub's arm64 `xcode-27` runner and selects Xcode 27.3 explicitly. The first
push-triggered run passed on 2026-12-21 at `b9bdbe8`. See the
[verification run](https://github.com/hildgyorgy/musicards/actions/runs/50793142818).
It caches Xcode's Swift package downloads keyed by the committed workspace
`Package.resolved`. No signing or distribution credentials are used. Private-repo
macOS runner usage can consume paid GitHub Actions capacity; check the account's
plan and usage before enabling frequent runs.

The workflow checks whitespace from the pull request base or the branch tip
before a push to the checked-out commit. Local runs check working-tree changes
and accept `VERIFY_BASE_SHA` to check a committed range as well.

For explicit Release products:

```sh
xcodebuild -workspace MusiCards.xcworkspace -scheme MusiCards -configuration Release -destination 'platform=macOS' build
xcodebuild -workspace MusiCards.xcworkspace -scheme MusiCards -configuration Release -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
```

To listen on Mac outside Xcode, use Xcode's Products → MusiCards.app → Show in
Finder, then launch that app directly. The path is machine-specific DerivedData,
not necessarily /Applications. Duplicate Debug/Release/archive products can exist;
identify them before removing any. Do not delete user library/settings/Keychain.

Repository verification includes the offline UPnP diagnostic tests. To run
them separately (loopback networking permission may be needed):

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

## Distributing MusiCards Sync

Archive the `MusiCards Sync` scheme in Release for macOS. Sign the bundled rsync
and metadata worker before signing the app. Use Developer ID Application,
hardened runtime and secure timestamps for all three executables. Verify their
arm64 architecture and the app's product version, build number and signature.

Create a compressed, read-only DMG with the signed app, an Applications link
and the [rsync license and corresponding source](../ThirdParty/rsync/README.md).
Keep the source archive under `source/` alongside the provenance and build
script so the packaged build instructions work.

Sign the DMG with Developer ID Application, submit it with `notarytool` and
review the Apple result and log. After acceptance, staple and validate the
ticket on the DMG. Check its signature, mount it read-only and assess the
app's signature and Gatekeeper status from the mounted copy.

The [MusiCards Sync support page](https://hildgyorgy.github.io/app-support/musicards-sync/)
is published from the `musicards-sync/` directory on `app-support`'s `main`
branch. Replace the previous DMG and update its link together. After GitHub
Pages deploys, compare the public download's SHA-256 with the verified local
artifact and validate the downloaded ticket.
