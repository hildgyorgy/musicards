# Design intent and presentation rules

Verified against source and retained user decisions: 2026-12-05.

## Character

MusiCards is a calm, release-first way to explore music. The cover and meaningful
metadata lead; playback and setup serve them. Preserve the five content cards and
Home setup instead of adding a competing navigation/dashboard vocabulary. Show
missing data honestly. The blue play symbol conveys actual active-source
availability, not a recommendation or guessed edition match.

## Hierarchy and typography

Release artwork/title/artist lead, followed by readable medium/track/work detail.
In classical track lists, track numbers sit 12 pt inside the leading edge. Composer names,
work headings and standalone track titles share the next alignment. Movement
titles sit one step farther in, so a standalone work represented by one track
needs only one row for its number, title and duration.
Works with missing composer credits have an Unknown composer header. Standalone
tracks close the preceding work group and are visually separated from it.
Tracks prefixed with `Live:` keep their full titles and do not trigger the
classical layout on their own.
Creator, performer and technical credits are structured views of actual relations.
Artist search shows MusicBrainz disambiguation alongside names and life dates.
Artist credits preserve MusicBrainz join phrases and their spacing. Shazam errors
appear below the iOS search field so the current search text and error can both
be read.
Release artist credits use the full content width below the title and play row.
Discography sections prefer specific secondary types over the album/single/EP
type. Soundtrack takes precedence over Compilation when both apply; supported
categories keep their live variants, and unrecognized combinations go in Other.
My Library discography continues through pages with no owned albums. If a page
fails to load, its retry preserves the groups already displayed.
Metadata labels are quieter than titles; a long technical string should not win
visual hierarchy. System fonts, restrained tracking and secondary colors support
this. Help uses semibold inline control/option names and code styling for filenames.
Links/actions remain recognizable; do not color ordinary prose like a control.

Home uses proportional system type for the Playback Setup and To Explore section
labels. The source, output and album-count readouts share regular monospaced type
with the same size and tracking.

Expanded Player source/output information is one explicit two-line footnote block
with a shared minimum scale factor: the longer line determines both lines' size.
Player artwork can arrive after adoption without rebuilding the transport queue.
The collapsed transport belongs to the Player card; do not introduce a dominant
floating player merely to add another control surface.

## Shared components and constants

| Owner | Purpose |
| --- | --- |
| `MusiCards/Styles/AppStyle.swift` | Shared content typography, spacing and animation conventions |
| `MusiCards/Deck/iOS/iOSDeckStyle.swift` | Touch deck labels, geometry, surfaces, shadows and active outlines |
| `MusiCards/Deck/macOS/MacDeckStyle.swift` | Mac accordion geometry/material conventions |
| `MusiCards/Deck/macOS/MacWindowMetrics.swift` | Mac content/window sizing |
| `MusiCards/Deck/iOS/SideMeterDeckLayout.swift` | Shared iPad/fold side presentation and meter placement |
| `MusiCards/Playback/CollapsedPlayerBar.swift` | Compact transport, seek and route presentation |
| `MusiCards/Playback/PlayerCardContentView.swift` | Artwork, credits and expanded source/output/volume |
| `MusiCards/Cards/LibraryConnectionView.swift` / `Playback/UPnP/RendererDiscoveryView.swift` | Native SOURCE/OUTPUT sheets |
| `MusiCards Sync/AppDesign.swift` | Sync utility presentation; distinct from main-app glass/deck |

Read these owners before introducing duplicate sizes/colors or one-off replacements.

## Platforms and interaction

- CarPlay offers Albums and Artists tabs on iOS 26 and later. Albums show cover,
  title, credit and available edition details. Artists are grouped by catalog
  credit, and tapping a name opens its playable releases. On iOS 27 and later,
  a Search row with a magnifying glass opens the same native search from the
  top of either tab. It matches artist names and release titles, including
  `artist, album` queries. Keep SOURCE setup on the phone.
- The Watch companion places the front cover at the top left, beside the
  system clock. A compact title and artist sit above the spaced circular
  Previous, Play/Pause and Next buttons. The title and artist each use up to
  two lines at standard text sizes. Accessibility text sizes can expand.
  Tapping the blue track title opens Track Details on Performers, with Creators to the
  left and Tech Credits to the right. The uppercase blue heading sits to the
  left of the clock, shares its baseline and returns to the player when tapped.
  The heading and the scrolling credits share a leading inset. Creators
  includes work names and Tech Credits includes recording notes. When the duration is known, the seek bar below
  the controls exposes the time to VoiceOver, previews taps or drags locally,
  and seeks on release when the iPhone's active output supports seeking.
- iOS uses directly selectable/draggable stacked cards; macOS keeps its accordion,
  native traffic lights and optional Liquid glass setting. The Mac Help & Support
  sheet starts with the switch on the left and its label on the right.
  SOURCE/OUTPUT/help remain native sheets.
- In the iOS SOURCE sheet, a lightly blue-tinted glass pill moves between
  the two source labels by tap or drag; the
  selected label turns blue. The connection actions use matching 42-point
  glass capsules and picker-sized labels, with blue and destructive red tints.
  Home SOURCE/OUTPUT
  capsules are 36 points high and keep a 44-point touch target.
- The iOS OUTPUT sheet uses the same sliding glass pill for System audio and
  UPnP renderer. The renderer choice stays unavailable without a usable local
  Navidrome connection. When System audio is selected, the pill stays in place
  during a drag toward an unavailable renderer choice.
- The macOS SOURCE and OUTPUT sheets share a compact Liquid Glass selector. A
  click moves the lightly blue-tinted capsule to the selected option. Reduce
  Motion suppresses the slide, and an unavailable renderer option is disabled.
  The Navidrome Connect and Disconnect actions use native glass buttons.
- Deleting a saved Navidrome profile requires confirmation that names the profile.
- After a verified Navidrome connection without a saved profile, SOURCE explains
  that the connection can be named and saved. The action says Save profile for a
  new entry and Save changes for an existing entry.
- The side layout is shared by sufficiently large iPad windows and supported
  fold/rail phones. Ordinary phones and smaller tablet windows keep their fallback.
  Do not force every iPad window into the side layout or identify hardware by name.
- iPad/fold layouts use supported geometry/occlusion information and rotate;
  conventional phone orientation behavior remains separate. Keyboard appearance
  must not destroy the root layout branch and dismiss SOURCE.
- On Duo only, Player content begins at the Release card's content position below
  the card label. Its tight-spacing opt-in must not change iPad, ordinary iPhone
  or Mac. Home's two-line playable-album report must remain visible above the deck.
- User-initiated transitions remain; the removed automatic Search onboarding nudge
  must not be reintroduced by view recreation, rotation or foregrounding.
- Dark active-card treatment uses a continuous blue edge/glow, not multiple
  overlapping rim effects that make corners look heavier.

## Measurements and accessibility

Side-rail spectrum uses actual system-decoded PCM, not simulated activity. It is
an observation-only visual prototype, not a calibrated analyzer. Keep existing
view leases, scene activity and Reduce Motion suppression; UPnP has no local PCM.
Reserve geometry even before samples arrive to avoid a meter-start dependency.

Preserve Dynamic Type, readable contrast and accessible control names. Hidden
switch labels still need an accessible label. iOS profile actions retain 44 pt
minimum touch targets and can expand for accessibility text; Mac uses denser rows.
Evaluate clipping, long titles, missing artwork and narrow/rotated windows.

Card headers are accessibility buttons with an expanded or collapsed state.
Only the expanded card exposes its body, and the visible compact Player controls
remain independently accessible. On Mac, the Cards menu offers ⌘1 through ⌘6
for Home, Search, Release, Tracks, Artist & Discography and Player.
The compact and expanded Player seek bars expose the current playback position
to VoiceOver. Increment and decrement seek in ten-second steps when the current
item is prepared and its duration and seek support are available.
The home screen MusicBrainz logo is a labeled button that opens Help & support
on iOS and macOS.
Search identifies the Shazam, barcode scanner and clear-search buttons for
VoiceOver. Track play buttons name the active music source.
The Player title wraps long track names and has no background pill. Tracks card
titles stay on one line with truncation, including the selected row; its
selection pill is 30 points high at the default text size, scales with Dynamic
Type, and playable rows keep the duration close to the trailing play action.
Release service
buttons announce the service and, for links from another edition, the edition
title and available date. The Tracks now-playing indicator and Search waveform
remain still when Reduce Motion is on.
On iOS, small search buttons have 44-point touch targets; Release and Tracks
play actions, including the now-playing indicator, use 36-point targets. Release
service buttons use 20-point logos in 36-point controls on both iOS and macOS.
Accessibility text sizes use scrolling for the Home setup and expanded card
content. Release metadata, discography dates and track credits stack where
fixed columns would leave too little room for their text.
Release annotations display MusicBrainz wiki formatting in Tracks and open
web links on activation.
Loading indicators leave card navigation available. A pending release or artist
lookup can open a card only while the selection that started it is still current.

## Visual reference policy

No authoritative screenshot set is checked in yet. The code and the above design
intent are the current baseline. When capturing references, use a small deliberate
set (phone, iPad/Duo, Mac; light/dark where it changes assessment), note app/build
and viewport, and omit personal paths, server details and credentials. Do not
import the user's Desktop/screenshots wholesale. Visual approval in chat is
useful evidence, not a substitute for checking the next changed layout.
