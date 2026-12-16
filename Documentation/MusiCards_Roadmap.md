# Roadmap

Reviewed: 2026-12-16. [The handoff](codex_handoff.md) owns current implementation
and verification. A recorded idea is not authorization to implement it.

## Agreed current direction

Preserve the MusicBrainz/release-first identity and strengthen reliable Navidrome
playback/control without adding infrastructure users must maintain. The user
explicitly moved local hog/exclusive and gapless work behind renderer usability.
Current UPnP control, live adoption, DIDL_S album handoff and search-scope switching
are implemented; do not re-plan them as missing features.

The repository-memory system is established; maintain it with future work. This
reorganization changes documentation/workflow only, not application architecture
or version settings. The next application feature has not been selected.

## Release and maintenance follow-up

- Validate the current saved Navidrome SOURCE profiles/spacing on physical iOS and
  Mac; preserve editor/active-connection separation and upgrade behavior.
- Before the next submission, refresh the automated/physical evidence described
  in [Release](RELEASE.md), rather than relying on an old successful build.
- Investigate concrete renderer/connection failures with capability and transport
  evidence; keep fallback discovery and no-speaker-fallback semantics.
- Maintain these docs with material changes and keep the handoff short.

These are follow-up directions, not a standing order to alter stable code.

## Deferred implementation proposals

| Proposal | Status and boundary |
| --- | --- |
| macOS exclusive/hog and direct DAC selection | Deferred by user priority. Needs explicit hardware binding, safe release/hot-plug and clear hardware-dependent quality claims; evolve the existing engine rather than add a competing pipeline |
| Native local gapless | Deferred. Requires decoder/render continuity and tests; no current guarantee from ordinary track progression |
| Navidrome native gapless | Separate from local: request timing, buffering and decoder continuity also matter |
| UPnP gapless | Renderer/protocol dependent; SetNext or a DIDL list alone does not prove sample-level continuity |
| Broader library/discography filtering | Search scope is already implemented. Additional filtering semantics need a product decision, not a second catalog/matcher |
| Mac mini-player | Optional UI idea, not approved scope; must preserve existing visual identity |
| iCloud sync for saved SOURCE profiles | Deferred convenience idea. Sync only profile ID, name, local/remote server addresses and username across iOS/macOS; keep passwords, verified active connections, local folder bookmarks and OUTPUT choices device-local. Preserve existing profiles and define conflict/deletion behavior before implementation. |

## Investigations, not commitments

- Independent deeper decoder/C-bridge memory-safety review beyond the existing
  lifecycle tests and historical sanitizer runs.
- Robust emoji filename transfer in Sync's normalization path. Preserve the
  successful Hungarian Unicode behavior and add a concrete safe alternative.
- More complete iPad/Stage Manager/Split View and narrow-window evaluation.
- Curated, non-sensitive visual reference screenshots for the design baseline.
- Richer artist/work/relationship exploration only when a specific listener-facing
  need is defined; the general idea does not authorize an API/state rewrite.

## External dependencies and project boundaries

MusicBrainz Explorer, MusiRenderer and the support website are separate projects.
Interoperability can be tested against their actual outputs; their features and
roadmaps should not be copied here as native-app promises. An extra always-on
queue helper was not desired for the album problem; DIDL_S was chosen instead.
Any future infrastructure dependency needs a fresh explicit product decision.

## Changing priorities

When the user chooses a next feature, state its user-visible result, platform
scope, compatibility risks and acceptance evidence. Promote only that item to
agreed work; move completed behavior back to the handoff/topic docs. Preserve
rejected-approach reasons in [Decisions](DECISIONS.md), not a permanent task diary.
