# Integration boundaries

Verified against source: 2026-12-05. These describe implemented behavior, not
universal compatibility promises. See [Decisions](DECISIONS.md) for rationale.

## MusicBrainz, artwork and biographies

- `MusicBrainzService` uses public MusicBrainz requests with an application/version
  User-Agent and a shared actor limiter (minimum admission interval 1.05 seconds).
  Retries are bounded and distinguish cancellation, timeout, rate limiting,
  server unavailability and no-results. Reuse that service for new background
  metadata requests; do not bypass the limiter with independent URLSession calls.
- When a later page of artist or release search fails, the visible rows remain.
  Retry requests the same offset. A new search discards the old retry state.
- Cover Art Archive requests use `front-250` thumbnails for all search result
  rows, including playable editions, and `front-500` artwork for release details.
  `CoverArtCache` bounds memory and coalesces identical requests. Artwork can be
  absent; the viewer and playback must still work. Do not apply Navidrome's
  authenticated redirect restrictions blindly to public cover-image redirects.
- Artist biography resolution uses MusicBrainz/Wikidata/Wikipedia information.
  English is preferred; otherwise choose an appropriate available language and
  display the actual language in the link. Details live in `MusicBrainzService`.
- Third-party service links belong to release exploration; an external link is
  not proof that MusiCards implements that service as an audio provider.
- Shazam resolves recognition results through recording search. Title and artist
  text are escaped for Lucene before the query is URL-encoded.
  Microphone capture ends on a match, failure, cancellation or a 20-second
  timeout. Local playback resumes on explicit Play from its paused position.
- A Digital Media release shows its own Spotify, Apple Music, Tidal and Qobuz
  relations. Other formats can show links from Digital Media editions in the same
  release group, choosing the newest dated edition separately for each service.
  Borrowed buttons are blue and do not display source edition metadata. Discogs
  appears first and, like any own streaming relation, remains attached to the
  browsed release. The Release card requests details for at most the five newest
  Digital Media candidates and stops when all services have a link. Leaving
  the card cancels the lookup. Related edition requests use the shared limiter
  and retry policy.
- Release-group browse requests media formats, artist credits and labels.
  Release lookups include work relationships and their composer credits.
  Classical headers read embedded credits when present and fall back to
  the recording and work requests when the credit is missing.

## Local library

The user selects a folder containing `library.json`; access uses bookmarks and
security scopes. Mac/Sync/CLI can generate it; iOS only imports it. No silent
whole-computer scan, tag editing or automatic file relocation. Supported indexer
containers are FLAC and M4A; consult decoder capabilities separately rather than
claiming every format is indexed or seekable. See [Data model](DATA_MODEL.md).

## Navidrome / OpenSubsonic

`OpenSubsonicClient`, request/authentication builders and `NavidromeConnectionStore`
form the API boundary. Product support is Navidrome identified during verification,
not an untested promise for every old Subsonic server.
The client uses a shared request and decoding path for ping, album list, album
and song. Each endpoint interprets its own response.

SOURCE holds local and/or remote addresses (at least one), an account, and saved
editor profiles. Local reachability is preferred; remote is the fallback for
system playback. API requests and renderer stream URLs share the request builder's
host validation and `/rest` path construction. HTTP is allowed for validated
local hosts. Remote endpoints require HTTPS. Tailscale is one deployment option.
Connect and Reconnect probe configured addresses concurrently, using an ephemeral
session with a 2.5-second inactivity timeout and a four-second resource timeout
per request. Results are evaluated in local-first order. Activating a connection
still requires the two successful responses to report matching server identities.
Automatic reachability checks try the local address first and use the remote
address as needed.
Connection state tracks configuration, checking, local and remote availability.
When no configured route verifies successfully, SOURCE distinguishes network
failure, rejected credentials and an address that does not identify a supported
Navidrome server.
A verified fallback remains usable. A specific server response takes precedence
over an unreachable address when selecting the failure to display. Playback
connection checks report the same diagnosis. Credentials persist in Keychain.
API/media authentication uses salted tokens.

After a successful catalog reload, album details are fetched again when the
release's Tracks card is opened or a queued track is next prepared. A catalog
summary that omits the track list retains searchable titles for the same album
and profile. A supplied track list, including an empty one, replaces those
titles. A failed detail request can be retried on the next access.
When several Navidrome albums share a MusicBrainz release ID, the Release and
Tracks cards explain conflicting track tags or a failed album verification.

Authenticated API and range requests permit redirects only within the same scheme,
host and effective port, without embedded credentials. Never relax this to support
an unrelated image host. A selected renderer receives a reusable stream token by
protocol design; neither LAN discovery nor DNS is cryptographic device identity.

`HTTPRandomAccessByteSource` provides ranged data for native playback. Library
catalog access and audio byte access are separate. The native decoder supports
seeking in prepared remote FLAC sessions. UPnP seeking uses the selected
renderer’s advertised Seek action.

Native Navidrome range reads retry transient URL transport failures and HTTP
502/503/504 twice, with 250 ms and 750 ms delays and a five-second request
inactivity timeout. Readers share one retry sequence per chunk. Stopping or
replacing playback cancels pending requests and delays. Attempts count toward the
range budget, and a response still needs a matching Content-Range before PCM can
use it. The Player reports exhausted retries and allows an explicit Play retry.
Range requests share a dedicated ephemeral session across songs. Its HTTP cache,
cookie storage and credential storage are disabled. The session delegate checks
redirects against each task's original URL. It receives response bodies in blocks
and buffers at most the requested length plus one byte. Reaching that extra byte
terminates the oversized response. Source cancellation affects only that
source's tasks.
Detailed Range request history is collected in DEBUG builds. Aggregate transfer
and playback quality diagnostics are available in all builds.

The Player distinguishes a failed Subsonic JSON response, an HTTP 200 response
that ignored Range, and a file length that disagrees with the catalog. A size
mismatch during native preparation triggers one `getSong` lookup by Navidrome
song ID. If the lookup confirms the stream length, preparation restarts once
with a new byte source and decoder using the refreshed size and format. Stop and
replacement cancel the lookup. A mismatch after preparation is reported by the
active session and the next explicit Play can perform the same recovery.

## UPnP / DLNA renderer

- Discovery has multicast SSDP, bounded local /24 deep search, stored and manual
  addresses. Passive advertisements supplement searches while the UPnP OUTPUT
  view is open. Cancelling discovery wakes the socket wait and releases the
  sockets. A successful discovery can vary by LAN/device. No response alone
  proves noncompliance. Do not embed a user IP.
- Device LOCATION must be local HTTP(S); URLBase/service endpoints remain on the
  discovered host (ports may differ). Discovery and SOAP reject redirects.
- An active verified local Navidrome endpoint is required. Streams go straight to
  the renderer. Local-file hosting and remote-endpoint fallback are not implemented.
- AVTransport controls playback; RenderingControl provides advertised volume/mute.
  The initial control value comes from the renderer, not a saved app default.
- Explicit ConnectionManager HTTP DIDL_S support permits a bounded full remaining
  release list. Literal playlist `Content-Type: text/xml` matters for tested Rygel
  behavior. Complete GET, exact track count/current URI, empty NextURI and verified
  NORMAL mode are required; the temporary renderer-only IPv4 XML listener closes
  before Play. No permanent auxiliary server or audio proxy is installed.
- Others use current/next fallback. SetNext represents one following track, not an
  autonomous full-album queue. On a confirmed playlist, album EOS never requeues
  its reset-to-first URI. See [playback contracts](../PLAYER_ARCHITECTURE.md).
- Selected-renderer observation persists through Pause/Stop, retries control
  timeouts with capped backoff and follows new albums started elsewhere. Adoption
  is read-only and observers never replenish NextURI. Browsing stays independent.
- User tests cover AVM and some Macast scenarios, including webapp-started playback
  adoption. This is not a certification of all renderers, formats or gapless output.

The independent [UPnP tools](../Tools/README.md#upnp-diagnostic-controller) must be
preserved. Their experimental commands can replace real playback; tests use fakes
or loopback and should not be confused with a hardware experiment.

## Apple services and external projects

CarPlay audio uses Apple's tab bar, list and Now Playing templates. Browsing and
the iOS 27 native search use only the active local or Navidrome catalog. Artist
results represent album credits, and playback selects releases by exact MBID. Track
availability and the queue remain with the existing library and playback
services. Connecting CarPlay selects system audio and stops any active UPnP
renderer session before offering albums. Album taps do not change browsing
selection. Now Playing artwork loads independently of transport and uses the
exact playing release ID. A pending album start belongs to its CarPlay
connection and active SOURCE. Disconnect, a SOURCE change or explicit Navidrome
activation cancels it. Switching between LOCAL and REMOTE for the same verified
connection does not cancel it. A failed catalog load offers Retry, and provider
notifications redraw the current snapshot without initiating more requests.
While connected, phone OUTPUT changes save the user's selection for later.
Starting an album requires internet access to MusicBrainz even for indexed
local audio. Navidrome playback also requires access to the configured server.
A signed CarPlay build needs Apple's audio-app entitlement and a matching
provisioning profile; an unsigned build does not verify this.

iOS exposes optional barcode scanning, Shazam recognition and Apple Music Now
Playing lookup, subject to permissions/availability. Native system playback uses
Apple audio/session and Now Playing controls. AirPlay/Bluetooth/DAC are OS routes,
not additional cloud providers. No fabricated PCM spectrum is shown for UPnP.

MusiCards Sync shares the index format and copies files by rsync/SSH; it is not a
Navidrome server or a background component required by MusiCards. MusicBrainz
Explorer and MusiRenderer are separate projects. Standard renderer protocols and
the shared index are interoperability boundaries; their internals belong there.
