# MusiCards library indexer

`generate_library.py` creates the shared `library.json` used by the MusiCards
web, macOS and iOS apps. It is the Windows/command-line route: it reads Picard
tags from FLAC and M4A files without loading cover art or audio samples and has
no third-party Python dependencies.

## Usage

Run the script on Windows, macOS or another computer where the music collection
is available offline:

```sh
python3 generate_library.py "/path/to/Music"
```

On Windows, the standard Python launcher can be used:

```powershell
py generate_library.py "D:\Music"
```

The default output is `/path/to/Music/library.json`. To write elsewhere:

```sh
python3 generate_library.py "/path/to/Music" --output "/path/to/library.json"
```

The first run reads the metadata of every supported file. Later runs reuse all
release entries in unchanged folders by comparing filenames, sizes and times.
Writing is atomic, so an interrupted run does not damage the previous index.
Files in the same folder are grouped by their MusicBrainz Release MBID. Files
missing that tag are skipped and reported by relative path. The current generator
rebuilds revision-2 caches with the same JSON fields.

Supported containers:

- FLAC
- M4A containing ALAC or AAC

For MusicBrainz matching, files must be tagged with MusicBrainz Picard and have
both a release MBID and recording MBID. The generated JSON deliberately contains
relative paths and no credentials or machine-specific absolute paths.

## Connecting from MusiCards

The intended workflows are:

- Windows: generate `library.json` with this script, then connect the folder in
  the MusiCards web app.
- macOS: use **Create / Update Library Index** to generate and connect in one
  step, or use **Connect Music Folder** for an existing index.
- iPhone/iPad: choose **This device** in **SOURCE**, then select a folder with
  an existing index. iOS does not generate one.

Keep `library.json` in the selected music folder. In MusiCards, open **SOURCE**
on Home, choose **This device**, and select the folder. Selecting the same folder
reloads its index; selecting another replaces the previous connection. The Mac
Home action **Create / update library index** prepares a folder first.

MusiCards for Mac can also create the same manifest without Python. Choose
**Create / Update Library Index**, then select the offline music folder. The app
writes `library.json` and connects it automatically. Later updates reuse albums
whose filenames, sizes and modification dates have not changed.

On iOS, MusiCards reads only `library.json` while connecting. It does not scan or
download the complete music collection, and it never generates the index. An
individual remote audio file is needed only when that track is selected for
playback.

## Project verification

Run the complete local verification from anywhere inside the repository:

```sh
./Tools/verify.sh
```

The script stops at the first failure and performs these checks in order:

1. checks the working-tree diff and any commit range set via `VERIFY_BASE_SHA`;
2. runs the UPnP playlist probe tests with Python 3;
3. runs the MusiCards test suite on macOS;
4. builds MusiCards for a generic iOS device;
5. runs the MusiCards Sync test suite on macOS.

It requires the Xcode version used by the project and does not modify source
files or attempt to fix failures automatically.

## UPnP diagnostic controller

Preserve these tools independently of the native implementation:

- `UPnP/navidrome_avm_didl_playlist_probe.command`: interactive Mac launcher.
- `UPnP/didl_playlist_probe.py`: standalone DIDL_S playlist controller, no
  third-party Python dependencies. Use `--help` for its current options.
- `UPnP/test_didl_playlist_probe.py`: fake-renderer/loopback regression tests.
- [`UPnP/navidrome_avm_setnext_probe.command`](UPnP/navidrome_avm_setnext_probe.command)
  tests current/next playback. Run it in a terminal to enter the Navidrome
  base URL and AVM IPv4 address, or pass them explicitly. The credentials
  are entered interactively with a hidden password.

  ```sh
  ./Tools/UPnP/navidrome_avm_setnext_probe.command \
    --navidrome-url http://navidrome.example:4533 --renderer-ip 192.0.2.10
  ```

  Replace the example addresses with your own. The probe discovers the
  UPnP description over SSDP. If you already have the description URL,
  pass `--description-url` to try it first.

The playlist probe was physically successful on the user's AVM. It briefly
serves XML, verifies transfer, closes the listener before Play and exits; it
installs no permanent server and proxies no audio. Running the interactive probe
can replace real renderer playback; offline tests are the verification route:

```sh
python3 -B -m unittest discover -s Tools/UPnP -p 'test_didl_playlist_probe.py'
```

Do not store supplied passwords, authenticated stream URLs or private LAN addresses
in logs/docs. Native queue ownership and limits are in
[Integrations](../Documentation/INTEGRATIONS.md) and
[playback contracts](../PLAYER_ARCHITECTURE.md).

For new sessions begin at [README](../README.md) and
[AGENTS](../AGENTS.md), not an old experiment's task instructions.
