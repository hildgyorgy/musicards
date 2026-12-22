# MusiCards Sync — current guide

Checked against source: 2026-12-05. This replaces the earlier cleanup brief;
its requests to add a ViewModel/tests are historical, not unfinished instructions.
Read [AGENTS.md](../../AGENTS.md) and [the current handoff](../codex_handoff.md) first.
Current versions/build evidence belong there; packaging rules are in [Release](../RELEASE.md).

## Purpose and workflow

One source archive produces one destination playback copy at a time: an external
volume, another folder or a remote SSH destination. This is one-way mirroring,
not two-way reconciliation. Files removed from the source can be removed from
the destination. Keep the explicit workflow:

**Choose source/destination → Check → inspect Preview → confirm Sync → Verify.**

Preview distinguishes new/modified files and symbolic links, new folders,
file type replacements, destination deletions and system cleanup. If the
itemized dry run reports new items, a second read-only rsync probe checks
whether any of those paths already exist on the receiver with a different
type. Sync streams real rsync progress, not estimated animation.
The preview shows the paths to remove or replace and keeps the Check log
available to reopen. Confirmation for removals and type replacements defaults
to Cancel. The sync summary counts completed operations reported by rsync.
Deliberate cancellation is a normal stopped state, not a raw rsync failure.
Sleep prevention is released on success, failure and cancellation.
Sync uses a single window. Quitting with an active operation requires
confirmation. After confirmation the app waits for its work to finish stopping,
including the rsync process group and its local SSH transport.
If password-based pairing is already inside its existing setup command, quit
waits for that command to return before closing.

## Actual architecture

| Component under `MusiCards Sync/` | Responsibility |
| --- | --- |
| `MusiCards_SyncApp.swift` / `ContentView.swift` | Native app/window and presentation |
| `SyncViewModel.swift` | Observable state, workflows, selection, confirmation and operation lifetime |
| `SyncEngine.swift` | Validated rsync process invocation, byte-stream output and cancellation |
| `RsyncOutputParser.swift` / `SyncPreview.swift` | Deterministic preview/completion/progress projections |
| `SyncConfiguration.swift` / `SyncConfigurationValidator.swift` | Configuration and conservative source/destination path checks |
| `SyncConfigurationStore.swift` | Persisted settings |
| `DestinationProfile.swift` / `RemoteDestinationStore.swift` | Local/remote destination choices |
| `SSHInvocation.swift` | Shared command/validation boundary for OpenSSH and rsync remote shell |
| `RemoteLocationSetupService.swift` / setup view | Explicit SSH pairing/setup flow |
| `BundledRsync.swift` / `RsyncVersion.swift` | Bundled executable and local/remote capability validation |
| `AppDesign.swift` / `SyncProgressView.swift` | Utility styling and detailed progress |

`Shared/MusicLibraryIndex/` is compiled into both applications. Sync has 69 declared
unit tests, including bundled-rsync fixtures. Do not restart the already completed
ViewModel extraction/test introduction because an old review proposed it.

## Index and transfer ordering

The source library index can be generated explicitly and is updated as part of
Sync. The operation validates rsync, generates the source index, invalidates the
destination index, transfers music, publishes the index and then verifies. A
partially copied library must not be advertised with a complete stale index.
Check `performSync` before changing this sequence. The root manifest is excluded
from ordinary rsync copying and handled by dedicated invalidation/publication.
Check and Sync require at least one supported audio file in the source.
Immediately before invalidating the destination index, Sync compares a fresh
dry run against the approved preview by operation and path. New deletions,
overwrites or type replacements stop the run and require confirmation of the
updated preview. The dry run and execution are separate rsync processes, so
changes in the interval between them are still possible. The standalone
index command can still produce an empty index. Stopping Sync during indexing
cancels the scan and leaves the destination index intact.
Index generation reports unreadable audio metadata by relative path in the
progress log. If a metadata read reaches 45 seconds, the indexer stops that
file's helper process and reports the timeout. Readable tracks continue into
the index. The music transfer still uses the configured rsync rules.

The index contract is in [Data model](../DATA_MODEL.md). Navidrome itself does not
need library.json; its copied files still need their MusicBrainz tags/catalog scan.

## rsync, SSH and Unicode

- Use the separately bundled rsync, currently 3.5.0, with required iconv/secluded
  argument support. Validate remote rsync too; the system Mac rsync is not a silent
  substitute. Preserve [source/provenance](../../ThirdParty/rsync/README.md) and
  [notices](../../ThirdParty/rsync/NOTICE.md), including dependencies and source archive.
- Arguments use explicit separators, validated paths/SSH parameters, literal
  8-bit output and UTF-8-MAC → UTF-8 conversion. Preserve source/destination slash
  semantics, deletion preview and system-file exclusions.
- `RsyncProcessState.start` synchronizes cancellation and process start under its
  lock. Cancellation signals the process group and waits for it to disappear,
  escalating if it remains active.
- Pipe data is accumulated as bytes before decoding incomplete UTF-8 lines;
  preserve CR/LF/EOF handling and release readability handlers on EOF.
- NFC/NFD is a real macOS/Linux compatibility issue. The retained
  [NFD-NFC examples](NFD-NFC.md) explain the original problem, not an instruction
  to run commands against those historical personal destinations.
- Hungarian accented-name copying was verified. The recorded iconv path rejects
  some emoji filenames; do not claim all Unicode transfer is solved or change
  normalization without collision/round-trip and actual-copy regression tests.

## Safety and presentation invariants

Keep conservative rejection of roots/home/system trees and local symlink
resolution. Local destination selection and validation reject mounted volume
roots and standard personal folder roots such as Desktop, Documents, Downloads
and Music. A dedicated subfolder can still be selected. Remote validation keeps
its existing rules. Remote dot normalization is not a full remote symlink audit; a path
guard is not a preview-bound deletion budget. Real destination operations need
explicit scope and confirmation; use disposable folders for tests.

The app is a compact native Mac utility, not the main app's glass/card dashboard.
Keep the Source/Destination/Preview/Sync icon rail, prominent readable names,
secondary monospaced paths, blue action/confirmation styling, thin actual progress,
and the detailed progress sheet. Preserve normal traffic lights and window chrome.
Do not add duplicate action controls or expose rsync internals as product choices.

## Verification

Use `./Tools/verify.sh` from the repository root or the `MusiCards Sync` test scheme.
Before engine/path/normalization changes inspect its tests and bundled-rsync
fixtures. Physical SSH pairing, remote destination permissions, Unicode repair
and full real-library synchronization are separate checks; they are not authorized
by a documentation cleanup or by passing the headless test suite.
