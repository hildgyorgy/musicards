# Working on MusiCards

The repository is the project's durable memory; chat history is optional.
These are standing development rules, not a backlog. User instructions for the
current task take precedence. Read from the actual Git root, not a machine-specific
checkout path remembered from another session.

## Start a session

1. Read [README.md](README.md) for the product and documentation map.
2. Read [the current handoff](Documentation/codex_handoff.md) and inspect
   `git status --short --branch` and `git log -5 --oneline`.
3. Read the topic documents linked there, then inspect the affected code/tests.
   For playback read [PLAYER_ARCHITECTURE.md](PLAYER_ARCHITECTURE.md); for Sync
   read [its current guide](<Documentation/MusiCards Sync/MusiCards-Sync_base_info.md>).
4. Identify existing edits and preserve them. A recorded remote-tracking ref is
   not proof of a fresh fetch or successful push.

## Product and change boundaries

- MusiCards is an album/release-first MusicBrainz browser with optional playback.
  Preserve release identity, rich credits, classical work structure and prominent
  artwork. Do not turn it into a generic library manager or DSP dashboard.
- Browsing selection and the actual Player session are independent. Browsing
  must not change playback; the selected renderer is authoritative for UPnP state.
- Keep shared state/models/services shared; respect iOS deck and macOS accordion
  conventions. Use the existing design parameters and public platform APIs.
- Make changes within the task. Avoid unrelated refactors, speculative capability
  changes and replacement architectures merely because a file is long.
- The native apps and Sync live here. MusicBrainz Explorer and MusiRenderer are
  separate projects; shared protocols do not make their code part of this repo.

## Implementation safeguards

- App targets use Swift 6 with MainActor default isolation. Keep UI state on the
  main actor; mark independent parsing/value types deliberately `nonisolated`.
  Cancellation and generations must prevent old async work overriding new intent.
- Keep MBIDs distinct: release, release group, recording and release-track IDs
  are not interchangeable. Never infer ownership from fuzzy title/artist matches.
- Preserve persisted schemas, bookmarks, preference keys, Keychain identities and
  profile migrations. Investigate upgrade effects before changing storage.
- Preserve authenticated redirect/endpoint policy. Never log passwords, tokens,
  authenticated media URLs, SOAP bodies or personal server/path configuration.
- UPnP audio goes directly from Navidrome to the renderer. Observers do not feed
  queues or send transport commands while identifying/adopting another session.
- The realtime C audio callback must not allocate, block, log or enter Swift
  actors. Preserve decoder cancellation, retained lifetimes and feeder draining.
- Sync is one-way and can delete destination extras. Preserve Check → Preview →
  confirmed Sync → Verify, Unicode handling, cancellation and index publication
  order. Do not run real sync/repair or renderer commands as a documentation check.
- Keep third-party licenses, bundled rsync source/provenance and the independently
  useful UPnP command-line controller. Do not remove them as apparent clutter.

## Verification and finishing

- Use checks relevant to the change. Small prose/UI edits do not need new tests
  mirroring the implementation. Behavioral fixes need meaningful regressions.
- Shared app changes should build for both platforms. For substantial playback,
  matching, networking or release changes run `./Tools/verify.sh`.
- Unsigned builds, simulator checks, sanitizers, physical playback, signed archives
  and Store acceptance are different evidence. Report only checks actually run.
- Do not commit, push, bump versions, upload, publish or alter signing implicitly.
  Before changing machines, help the user identify what needs an authorized commit
  and push; do not assume uncommitted changes traveled to the other Mac.
- On completion update the relevant topic docs and replace outdated state in the
  handoff. Keep the handoff a short current snapshot, not an accumulating log.
  Update the roadmap only when priorities change; document an idea as an idea.

## Documentation ownership

[README.md](README.md) is the map. The handoff owns current state and verification;
[architecture](Documentation/ARCHITECTURE.md) owns component responsibilities;
[data model](Documentation/DATA_MODEL.md) owns identity/persistence;
[integrations](Documentation/INTEGRATIONS.md) owns external boundaries;
[design](Documentation/DESIGN.md) owns presentation intent;
[release](Documentation/RELEASE.md) owns build/platform/distribution procedure;
[decisions](Documentation/DECISIONS.md) owns rationale;
[roadmap](Documentation/MusiCards_Roadmap.md) owns future priorities.

Do not create a parallel `docs/` tree or duplicate current state across documents.
Historical experiment briefs are evidence, not standing implementation orders.
