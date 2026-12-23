# Playback contracts

Current design, checked against source: 2026-12-05. See
[Architecture](Documentation/ARCHITECTURE.md) for the component map and
[Decisions](Documentation/DECISIONS.md) for rationale. August implementation plans
are historical; local hog mode and gapless are not the current priority.

## Logical state and routing

`PlaybackController` owns the logical queue, selected item, transport state and
latest-intent generations. Source resolution is separate from display metadata.
`OutputRoutingPlaybackEngine` routes explicitly to the system engine or selected
UPnP renderer. SOURCE and OUTPUT are configured on Home. An unavailable renderer
must not fall back silently to the device's speakers.

Browsing selection is independent of playback. A new Play request can replace
transport; opening a release, loading artwork or observing a remote session cannot.
Stop/replacement invalidate late operations. Pause changes intent immediately;
a seek must not auto-resume after a newer Pause. A replay's implicit rewind must
yield to a newer explicit seek. Only the latest valid operation may start output.
After preparation, start or a resume seek, only the request that still owns
the current item may stop the engine for cleanup.

Seeking requires the current track to be prepared or adopted and the active
engine to support it. Pausing keeps the session ready to seek. Stop, track
replacement and foreign renderer takeover disable seeking until the current
session is prepared again. Queue metadata does not determine seek availability.

## Native decoder/render lifecycle

- Platform engines share `AudioUnitPlaybackCore` and its operation coordinator.
  The controller facade remains MainActor; decoding/feeder mutations serialize
  within the session's queue. UI and platform/session policy stay out of C.
- Native Navidrome preparation runs on a concurrent Dispatch queue so a
  replacement can prepare while cancelled work unwinds. During playback, seek
  and feeder reads run on the decoder's serial Dispatch queue. Swift tasks
  suspend while those synchronous decoder callbacks wait for HTTP ranges.
  Both native remote decoders use the same 4 MiB additional network budget
  for each seek.
- Play waits for mutations requested during preparation and already pending at
  entry. Multiple pending Play requests must not start hardware twice.
- Stop detaches logical ownership, cancels I/O, stops/disposes output, then drops
  the decoder reference. In-flight work retains the old session until it returns;
  it cannot delay or control a replacement session. Do not free its buffers early.
- `DecodedPCM` cancels before draining its feeder queue. Queue identity is per
  decoder, not a shared marker that mistakes another feeder for the same queue.
- Local playback primes synchronously, then schedules periodic refills while
  audio output runs. Paused seeks fill the buffer on the feeder queue.
  Remote playback keeps its periodic buffering schedule.
- The C FLAC bridge requires every callback plus a live context before initial
  creation, rejects repeated initialization and retains context until destruction.
- The libFLAC callback checks frame channels and bit depth against STREAMINFO
  before queuing PCM. A format mismatch follows the decoder error path.
- The realtime PCM callback must not allocate, log, block or enter Swift actors.
  A reset collision emits silence using the non-waiting access guard. Preserve
  feeder/reset serialization; never turn that guard into a realtime blocking lock.
- Audio-output driving is injectable: lifecycle tests use the real core/feeder/C
  renderer with an inert hardware driver and controlled stalled/failing decoders.
- System output follows OS routing. Sample-rate/decoded format display must not
  imply universal bit-perfect output or report unmeasured hardware bit depth.
- After microphone permission is granted, Shazam pauses active system playback
  through the controller. Capture temporarily prevents the system engine from
  starting or reconfiguring its output. Explicit Play restores the playback
  session and rebuilds RemoteIO as needed, retaining the decoder and PCM cursor.
  The selected UPnP renderer keeps its independent transport state.

## Observation-only metering

Visible views hold independent leases. Scene inactivity, Reduce Motion and external
renderer routing suppress measurement. Observation samples are bounded; overflow
loses observations, never playback samples. Accelerate FFT work runs outside the
realtime callback using the existing observation/progress cadence. Collapsed RMS
and side spectrum are distinct presentations of actual local PCM. They are not
an audio proxy or evidence of remote renderer signal quality.

## UPnP preparation and ownership

A verified active local Navidrome endpoint supplies authenticated raw stream URLs.
The renderer retrieves audio itself. Local-file hosting, remote-URL fallback and
an additional permanent server are not part of this architecture.

On explicit HTTP DIDL_S support, prepare the selected playable track through the
end of its contiguous MusicBrainz release. A renderer-IP-restricted, random-path,
bounded in-memory XML listener uses literal `text/xml` and expires independently.
Require completed GET, exact NrTracks/CurrentURI, empty NextURI and verified NORMAL
mode, closing the listener before Play. Failure closes resources and uses the
current/next fallback with a notice. Cancellation cannot start an obsolete list.

A confirmed playlist owns progression. Never replenish its NextURI. STOPPED may
reset TrackURI to the first song: keep the last displayed item and stop without
ordinary controller `.finished` auto-advance or album restart. Current/next fallback
holds at most one following item without a scheduled controller; it cannot promise
full-album independence. Different renderers need separate validation.

The engine's queue authority has three reachable modes:

| Mode | Entry | Current/staged track | `SetNext` authority |
| --- | --- | --- | --- |
| Controller queue | Explicit prepare, or adoption without observation and without a renderer playlist | Current; optional staged next | Yes, for a legacy queue only |
| Renderer playlist | Confirmed DIDL_S handoff, or adoption when media/renderer indicates a playlist | Current; known playlist entries may be empty during adoption | No |
| Passive | Foreign track detected, stopped session, or failed observed adoption | Current may be retained until replacement | No |

Renderer observation, pending Play verification and whether playing was observed
are independent of these modes. A new explicit prepare restores controller
authority; merely observing another session never does.

## Following another controller

Observation starts for the selected renderer, including an idle selection, and
persists through local Pause/Stop. Switching to system output disables it and
filters old events. The existing loop uses capped timeout backoff; failure to
contact a controller endpoint is not proof the renderer stopped playing.

An unknown active Navidrome song immediately revokes the old feeder's authority.
AVTransport state is parsed once at the client boundary into `UPnPTransportState`;
unrecognized renderer values remain distinct from Stop. The short-lived playlist
listener compares the renderer's parsed IPv4 address by bytes.
Catalog resolution is deduplicated and checked against a fresh snapshot; queue,
output or newer command generations cancel stale work. Adoption is read-only:
no SetURI, SetNext, Play or Stop, even for an adopted single-track session. Failed
adoption must leave observation alive. The controller that explicitly prepared a
legacy queue may feed it; passive observers may not compete with it.

Known-track polling updates track, position, Pause/Resume and volume. A rejected
Play counts as success only if the matching stream is actually confirmed playing
without an error; matching includes server origin/path, not song ID alone.
AVTransport rejects invalid seek positions before sending a request and treats
a SOAP Fault as a renderer error even when the response has HTTP status 200.
The volume slider coalesces live updates during a drag and sends the final level
on release. A canceled update cannot clear a newer update's task.
Late artwork fills missing queue artwork for the current release and updates
Now Playing's image cache without re-preparing audio. Lazy card loads preserve
unrelated browsing selection.

## Verification boundaries

Regressions cover operation ordering/lifetimes, exact MBID matching, hybrid media,
HTTP redirects, renderer recovery, album EOS, read-only takeover and stale catalog
lookups. See [Release](Documentation/RELEASE.md) for commands and physical checks.
A prior sanitizer run or fake renderer is not proof of current device timing,
background scheduling, all-format compatibility or sample-level gapless output.
