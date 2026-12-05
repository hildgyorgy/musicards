# Durable decisions

This records intent and reasons, not every debugging attempt. The decisions below
were consolidated against current source on 2026-12-05. Revisit them for a concrete
new requirement/evidence, not because an old plan or a new framework suggests it.

## Product, data and UI

| Decision | Why / rejected alternative | Revisit when |
| --- | --- | --- |
| Release-first browser with optional playback | Rich MusicBrainz editions/credits/artwork are the distinguishing purpose; a generic player/library-manager identity would displace it | The user changes the product's purpose |
| MusicBrainz semantic identity, files as separate assets | Title matching confuses editions and CD/SACD layers; recording and track occurrence are different | A new provider exposes better identity, with ambiguity tests |
| Shared relative-path index, Mac/Sync/CLI generation, iOS import | Avoid whole-library scanning/downloading on phone and preserve interoperable files; no private parallel index contract | A migration/compatibility plan justifies a format change |
| Native sheets and platform deck/accordion | Keep setup and technical detail out of album exploration; blanket cross-platform visual equality loses native behavior | A tested platform-specific usability need |
| Browsing and playback selection are independent | Another controller changing music must update Player without stealing the user's browsing context | Explicit navigation/product requirement |
| Actual PCM observation only | UPnP supplies no local samples; simulated meters would misrepresent signal activity | A renderer offers genuine measured telemetry |

## Networking and queue ownership

- **Local and remote addresses belong in SOURCE.** One verified connection can
  choose a reachable local endpoint or remote fallback; OUTPUT should not ask for
  a second account/address setup. Local-only users do not need Tailscale. Remote
  endpoint HTTPS is deliberate; local HTTP has a validated-host boundary.
- **Verified local Navidrome is required for UPnP.** The renderer must reach the
  stream directly. No remote fallback or automatic phone-speaker route. This is a
  product/reachability policy, not a statement that all HTTPS is incompatible.
  Revisit only with an explicit design for other routable endpoints and tests.
- **Saved profiles are editor snapshots, not active credential identities.** Save
  must work offline and not mutate a connected password. Connect verifies and
  activates; failed Connect retains the working connection. Revisit with a clear
  migration if supporting simultaneous servers, not by sharing Keychain IDs.
- **DIDL_S album handoff, capability-gated.** SetNext holds one following item and
  cannot guarantee an album with apps closed. A verified in-memory full-list load
  lets supported renderers own progression without a permanent helper service.
  Literal `text/xml` fixed the tested Rygel detector; charset in that header failed.
  Do not revive the failed QPlay queue experiment from old briefs. Revisit per
  device/protocol evidence, never advertise universal compatibility.
- **Passive controllers do not feed NextURI.** Read actual transport and adopt new
  albums with revalidation; otherwise two devices can overwrite each other's
  queue or restart an old album. Explicit Play may establish a new session.
- **Transport failure is not playback failure.** AVM can keep playing while SOAP
  times out. Preserve state, retry and reconcile; a failed Play is accepted only
  after same-stream playing confirmation. Unrelated song IDs/origins cannot
  establish success. Do not log authenticated URLs to diagnose this.

## Audio, tools and maintenance

- **Release outside LLDB is the listening baseline.** User observed crackles under
  Xcode but not Release. Debugger involvement is suspected, not a proven mechanism;
  do not "fix" audio quality based solely on debug timing or ignore Release faults.
- **Keep the existing lifecycle seams.** Retained canceled decoders/feeder draining
  prevent use-after-free; newest-intent serialization prevents stale auto-resume.
  Rewriting the engine or freeing old buffers early is not routine cleanup.
- **Defer local exclusive/hog and gapless work.** The user prioritized Navidrome →
  renderer control. Keep the ideas in the roadmap without treating them as tasks.
- **Keep the independent command-line UPnP controller.** The user explicitly values
  it; it also validates playlist behavior independently of native UI/lifecycle.
- **One-way Sync with previewed deletions and safe index publication.** The source
  archive is authoritative; bidirectional conflict management is a different product.
  Preserve Unicode behavior and rsync/source licensing rather than swapping binaries.
- **Repository memory with one current owner per fact.** A long append-only handoff
  accumulated contradictory states. Current snapshot + focused topic docs + Git
  history make a new session viable without old chats. Do not duplicate the tree
  under `docs/` or turn every test run into a permanent progress paragraph.

For implementation details follow [the architecture map](ARCHITECTURE.md),
[playback contracts](../PLAYER_ARCHITECTURE.md) and [the Sync guide](<MusiCards Sync/MusiCards-Sync_base_info.md>).
