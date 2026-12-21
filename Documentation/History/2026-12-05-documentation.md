# Continuity documentation migration — 2026-12-05

The previous documentation was consolidated against source at Git commit
`3ce7988` (`profiles`). Application source, assets, project settings and dependencies
are not changed by this documentation task. No app build or hardware test is
implied by reorganizing prose.

## What changed and where to look

| Former document/content | Current owner |
| --- | --- |
| Append-only 817-line codex_handoff | `Documentation/codex_handoff.md`: current state/evidence/next start only |
| Product/UI/platform details mixed into PLAYER_ARCHITECTURE | README, Architecture, Design and Decisions; playback invariants remain in PLAYER_ARCHITECTURE |
| Old implementation milestones and versions | Git history; current release identity in handoff |
| Roadmap with already completed tasks and local-audio-first priority | Existing roadmap path, now separating agreed direction, deferred proposals and investigations |
| Sync cleanup brief saying ViewModel/tests were missing | Existing Sync guide path, checked against current ViewModel, engine and 69 tests |
| [Old UPnP task brief](UPnP-renderer-implementation-brief.md) / AVM experiment | Retained with explicit historical notices; current behavior in Integrations/playback contracts |

No duplicate archive of every old progress paragraph was added. The original
committed documents remain recoverable, for example:

```sh
git show '3ce7988:Documentation/codex_handoff.md'
git show '3ce7988:PLAYER_ARCHITECTURE.md'
git show '3ce7988:Documentation/MusiCards_Roadmap.md'
git show '3ce7988:Documentation/MusiCards Sync/MusiCards-Sync_base_info.md'
```

This works without any prior chat. The revision is a historical recovery point,
not a rule to reset a newer checkout to it. Do not reintroduce superseded claims
(e.g. no native DIDL_S support, no Sync tests, one SOURCE profile or local hog work
being the immediate priority) from those old versions.

## Preserved lessons

Current decision/playback/Sync guides retain exact identity matching and hybrid
media, literal text/xml compatibility, SetNext's one-item limit, passive queue
ownership, timeout recovery, independent browsing, credential isolation, decoder
lifetime/realtime rules, debug-audio uncertainty, Unicode caveats and licensing.
The independent command-line controller and historical normalization examples
remain in their existing locations. Personal screenshots or server configuration
were not imported as a new reference collection.

## Continuing the system

README is the document map; AGENTS is the stable workflow; the handoff owns current
state. There is intentionally no parallel docs/ tree or duplicate STATUS file.
Platform architecture is covered in Architecture and release configuration in
Release, rather than a second overlapping platform document. Future updates
replace stale facts in their owning document and link instead of copying them.

## Validation performed in this documentation task

- Checked 70 local Markdown links and referenced heading targets.
- Starting only with README/AGENTS links reaches all 12 current guides; checked
  the core entry points, component paths and retained rsync source archive.
- Checked both app configurations, runtime deployment targets, bundle IDs,
  dependency pins, arm64 policy, scheme Run/Archive configuration, entitlements
  and privacy declarations against files, without changing them.
- Reviewed the entry documents for checkout-specific paths/authenticated query
  values. Confirmed all 17 changed/new files are Markdown; whitespace checks pass.
- No application tests, build, archive, hardware commands, commit or push were
  run for this prose-only task. Historical test results remain labeled historical.

The entry-path audit asks and answers these without a prior chat:

| New-session question | Read |
| --- | --- |
| What is the product and where do I start? | README, then AGENTS |
| What is implemented, tested or still unknown? | Current handoff |
| Where is the code and what must not regress? | Architecture, topic guide and playback/Sync contracts |
| Why were important choices made? | Decisions |
| What is agreed next versus merely an idea? | Roadmap and current user request |
| How do I verify, release and switch Macs? | Release, AGENTS and current handoff |

This is a repository-only navigation/content audit, not a claim that a separate
model, another Mac or a fresh App Store build was tested.
