# MusiCards Sync — current guide

Read [AGENTS.md](../../AGENTS.md) and [the current handoff](../HANDOFF.md) first.
Current versions/build evidence belong there; packaging rules are in [Release](../RELEASE.md).

## Purpose and workflow

One source archive produces one destination playback copy at a time: an external
volume, another folder or a remote SSH destination. This is one-way mirroring,
not two-way reconciliation. Files removed from the source can be removed from
the destination. Keep the explicit workflow:

**Choose source/destination → Check → inspect Preview → confirm Sync → Verify.**

When the preview lists more than 100 files for deletion, Sync asks for a second
confirmation with the file count before starting. Cancel leaves the preview
available for review.

Preview distinguishes new/modified files and symbolic links, new folders,
file type replacements, destination deletions and system cleanup. If the
itemized dry run reports new items, a second read-only rsync probe checks
whether any of those paths already exist on the receiver with a different
type. Sync streams real rsync progress, not estimated animation.
The preview shows the paths to remove or replace and keeps the Check log
available to reopen. Confirmation for removals and type replacements defaults
to Cancel. The sync summary counts completed operations reported by rsync.
The progress and saved Check logs each retain the newest 2,000 lines and
show how many earlier lines were omitted. Preview and progress calculations
use the operation output before log truncation.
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
| `MusiCards_SyncApp.swift` / `ContentView.swift` | Native window, view composition and modal presentation |
| `SyncSourceViews.swift`, `SyncDestinationView.swift`, `SyncPreviewView.swift`, `SyncTransferView.swift` | Main window sections |
| `SyncSummaryView.swift` / `SyncWindowViews.swift` | Shared summary, window header, rsync status and window appearance |
| `SyncViewModel.swift` | Observable state, selection, confirmation and operation lifetime |
| `SyncCoordinator.swift` | Check and preview production, approved Sync and Verify |
| `RsyncStatusModel.swift` | Local and remote version probes, status text and background probe lifetime |
| `SyncProgressModel.swift` | Operation log, saved Check log, transfer counts and index progress |
| `SyncEngine.swift` | Validated rsync process invocation, byte-stream output and cancellation |
| `RsyncOutputParser.swift` / `SyncPreview.swift` | Deterministic preview/completion/progress projections |
| `SyncConfiguration.swift` / `SyncConfigurationValidator.swift` | Configuration and conservative source/destination path checks |
| `SyncConfigurationStore.swift` | Persisted settings |
| `DestinationProfile.swift` / `RemoteDestinationStore.swift` | Local/remote destination choices |
| `SSHInvocation.swift` | Shared command/validation boundary for OpenSSH and rsync remote shell |
| `RemoteLocationSetupService.swift` / setup view | Explicit SSH pairing/setup flow |
| `BundledRsync.swift` / `RsyncVersion.swift` | Bundled executable and local/remote capability validation |
| `AppDesign.swift` / `SyncProgressView.swift` | Utility styling and detailed progress |

`Shared/MusicLibraryIndex/` is compiled into both applications. Sync has
coordinator tests with an injected transfer and bundled-rsync fixtures for
filesystem behavior.
Both apps use `Shared/Licenses/LicenseSheet.swift` for their license sheets.
Sync supplies its own bundled notices, dividers and window dimensions.

## Index and transfer ordering

The source library index can be generated explicitly and is updated as part of
Sync. The operation validates rsync, generates the source index, invalidates the
destination index, transfers music, publishes the index and then verifies. A
partially copied library must not be advertised with a complete stale index.
Check `performSync` before changing this sequence. The root manifest is excluded
from ordinary rsync copying and handled by dedicated invalidation/publication.
Index invalidation targets the root `library.json` and restores the destination
folder's access and modification times after removal. The folder's permissions
are preserved. The receiver must permit restoring those timestamps before the
old manifest is removed.
Check and Sync require at least one supported audio file in the source.
Immediately before invalidating the destination index, Sync compares a fresh
dry run against the approved preview by operation and path. New deletions,
overwrites or type replacements stop the run and require confirmation of the
updated preview. The dry run and execution are separate rsync processes, so
changes in the interval between them are still possible. The standalone
index command can still produce an empty index. Stopping Sync during indexing
cancels the scan and leaves the destination index intact.
Index generation reports unreadable subfolders and unreadable audio metadata
by relative path in the progress log. It continues scanning accessible folders.
If a metadata read reaches 45 seconds, the indexer stops that
file's helper process and reports the timeout. Readable tracks continue into
the index. The music transfer still uses the configured rsync rules.

The index contract is in [Data model](../DATA_MODEL.md). Navidrome itself does not
need library.json; its copied files still need their MusicBrainz tags/catalog scan.

## rsync, SSH and Unicode

- Remote pairing reports network and rsync compatibility failures separately.
  An unknown SSH host shows a SHA-256 fingerprint for approval before any
  password is sent. OpenSSH verifies the approved fingerprint. Password-based
  setup for that host uses a temporary known-hosts file containing the approved
  key and strict verification. Changed or revoked known host keys are rejected.
- Use the separately bundled rsync, currently 3.5.0, with required iconv/secluded
  argument support. Validate remote rsync too; the system Mac rsync is not a silent
  substitute. Preserve [source/provenance](../../ThirdParty/rsync/README.md) and
  [notices](../../ThirdParty/rsync/NOTICE.md), including dependencies and source archive.
- Arguments use explicit separators, validated paths/SSH parameters, literal
  8-bit output and UTF-8-MAC → UTF-8 conversion. Preserve source/destination slash
  semantics, deletion preview and system-file exclusions.
  The engine shares the transport options and executable check across rsync
  operations. Each operation supplies its own filters and output format.
- `RsyncProcessState.start` synchronizes cancellation and process start under its
  lock. Cancellation signals the process group and waits for it to disappear,
  escalating if it remains active.
- Pipe data is accumulated as bytes before decoding incomplete UTF-8 lines;
  preserve CR/LF/EOF handling and release readability handlers on EOF.
- macOS and Linux can represent the same filename with different Unicode
  normalization. Preserve conversion and collision handling across both forms.
- Hungarian accented-name copying was verified. The recorded iconv path rejects
  some emoji filenames; do not claim all Unicode transfer is solved or change
  normalization without collision/round-trip and actual-copy regression tests.

## Syncthing on a mirror destination

Dropbox can remain the source of truth while MusiCards Sync mirrors it to a
Syncthing Send Only destination and Syncthing replicates that copy to a Receive
Only destination.

The shared music-transfer arguments include `--filter=-sr /.stfolder`,
`--filter=-sr /.stignore` and `--filter=-sr /.stversions`. Each rule hides the
root entry on the sender and protects it on the receiver, including directory
contents, even with `--delete-excluded`. Check, the type-change probe, the main
transfer and Verify share these rules for local and SSH destinations. A plain
destination gets no marker directories. Nested names still follow ordinary
mirror rules. In the Send Only → Receive Only setup, Syncthing's download
temporary files belong to the downstream destination.

rsync uses temporary files and renames them into place as each transfer
completes. Syncthing can observe changes during the full mirror operation.
The existing index invalidation and publication steps can leave
`library.json` temporarily absent on both the rsync destination and the
downstream replica. After publication, Syncthing can replicate the new index
as an ordinary library file.

## Safety and presentation invariants

Keep conservative rejection of roots/home/system trees and local symlink
resolution. Local destination selection and validation reject mounted volume
roots and standard personal folder roots such as Desktop, Documents, Downloads
and Music. A dedicated subfolder can still be selected. Remote validation keeps
its existing rules. Remote dot normalization is not a full remote symlink audit.
The main transfer caps extraneous deletions at the count in the rechecked preview,
including folders and system cleanup. If rsync skips any deletions because of the
cap, Sync leaves the index unpublished and requires a fresh Check. Transfers can
already have made partial changes at that point. The cap covers counts only and
does not constrain which paths are removed or prevent replacements and overwrites.
Use disposable folders for tests.

The app is a compact native Mac utility, not the main app's glass/card dashboard.
Keep the Source/Destination/Preview/Sync icon rail, prominent readable names,
secondary monospaced paths, blue action/confirmation styling, thin actual progress,
and the detailed progress sheet. Preserve normal traffic lights and window chrome.
Icon-only actions have VoiceOver labels. Check uses a magnifying glass and the
Sync action uses circular arrows. Hover help exposes full paths and status text.
Do not add duplicate action controls or expose rsync internals as product choices.

## Verification

Use `./Tools/verify.sh` from the repository root or the `MusiCards Sync` test scheme.
The Sync tests use disposable folders for the full Check, approved Sync and
Verify workflow, including destination deletion, index publication and Unicode
convergence on repeat. Controlled transfer failures and cancellation verify that
the invalidated destination index stays unpublished. Pairing tests inject the
remote probe and setup service to check approval and error routing.
Before engine/path/normalization changes inspect its tests and bundled-rsync
fixtures. Physical SSH pairing, remote destination permissions, Unicode repair
and full real-library synchronization are separate checks; they are not authorized
by a documentation cleanup or by passing the headless test suite.
