<p align="center">
  <img src="docs/images/cinema-lights-on.webp" width="100%" alt="A film with lantern-lit airships over a turquoise sea on the screen of VPStudio Cinema, with blue ceiling light, rows of seats and the control panel in front">
</p>

<h1 align="center">VPStudio</h1>

<p align="center">A native media player and library for Apple Vision Pro, with cinema rooms to watch in.</p>

<p align="center">
  <a href="#build-it"><strong>Build it</strong></a> &nbsp;·&nbsp;
  <a href="docs/GALLERY.md">Gallery</a> &nbsp;·&nbsp;
  <a href="docs/USER_MANUAL.md">Manual</a> &nbsp;·&nbsp;
  <a href="docs/FEATURE_STATUS.md">What works</a> &nbsp;·&nbsp;
  <a href="docs/KNOWN_ISSUES.md">Known issues</a>
</p>

<p align="center"><sub>VPStudio Cinema, captured on Apple Vision Pro. The film on the screen was replaced and the control panel redrawn. <a href="#about-these-pictures">About these pictures</a></sub></p>

Pick a film from your own files, your home server or a service you already use. Watch it in a window, or sit down in a cinema, a lakeside cabin or a deck in space. VPStudio keeps your place, your lists and your subtitles in one visionOS app.

> [!IMPORTANT]
> VPStudio 3.0 is a **source release**. You build it yourself with Xcode; there is no App Store or TestFlight version. Nearly all testing has been in the visionOS simulator, and much less on a headset. [See what works](docs/FEATURE_STATUS.md).

## Find something to watch

Search by title, or start from a genre, a mood or a filter. Home brings back whatever you left half finished.

<img src="docs/images/home-redraw.webp" width="100%" alt="Redrawn Home: a large banner for The Lantern Fleet, a Continue Watching row and the side bar">

Every title has a page with its versions, your rating and the cast.

<img src="docs/images/title-page-redraw.webp" width="100%" alt="Redrawn film page for The Glass Orchard with Play, Watchlist, Sources, Trailer and Rate, and a row of painted cast portraits">

<sub>Both are drawings with invented titles, not screenshots.</sub>

## Settle in

Eight built-in rooms replace the space around you, with the screen ahead and the controls within reach. VPStudio Cinema has four seats to choose from and house lights you can dim. You can import rooms of your own too.

<img src="docs/images/cinema-lights-down.webp" width="100%" alt="VPStudio Cinema with the house lights down: only the film, a glowing forest at night, lights the room">

<sub>Captured on a headset. The film on the screen was replaced.</sub>

| VPStudio Cinema | Space |
| :---: | :---: |
| ![VPStudio Cinema: rows of leather seats, blue ceiling light and warm wall lamps](VPStudio/Resources/Environments/AsterCinemaSeats.jpg) | ![Space: an observation deck under a metal arch with a planet outside](docs/images/room-space-render.webp) |
| **Skyline Loft** | **Sky Dome** |
| ![Skyline Loft: a dark wood room with bookshelves and city towers at night](docs/images/room-skyline-loft-render.webp) | ![Sky Dome: an open stone terrace above the clouds at dusk](docs/images/room-sky-dome-render.webp) |

<sub>These four are renders of the empty rooms, not captures.</sub>

## Stay in control

In a window, the picture stays clear and the controls sit below it. Subtitles, chapters, speed and other versions of the film are one tap away.

<img src="docs/images/player-window-redraw.webp" width="100%" alt="Redrawn player window: a red glider over a valley of crystals and flowers, with the title bar above and the controls below the picture">

<sub>A drawing of the player, not a screenshot.</sub>

[Open the full gallery](docs/GALLERY.md) for the library, calendar, downloads, more rooms and settings.

### About these pictures

- **Headset captures, edited:** the two of VPStudio Cinema. The room is as the app showed it on Apple Vision Pro, straightened and brightened. The films on the screen are AI-generated pictures, and the control panel was drawn again so that its text can be read.
- **Redrawn:** Home, the film page and the player window. They follow the app's real layout, with invented titles and AI-generated artwork. Home and the film page show the optional side bar; the app starts with a tab bar below the window.
- **Renders:** the four empty rooms, made in Blender from the app's own room models. They look a little different inside the app.

The [gallery](docs/GALLERY.md) also has unedited captures from the simulator.

[Where each picture comes from](docs/images/README.md)

## What you can do

| In VPStudio | How it helps |
| --- | --- |
| **Play your files** | MKV, MP4 and many other containers in VPStudio's own player, built on FFmpeg. Apple's player is one setting away. |
| **Watch in 3D** | Side by side, over under and MV-HEVC films, plus 180° and 360° video. |
| **Read along** | Text and image subtitles, two at once, with your own timing and style. [Online search and translation](docs/GALLERY.md#subtitles) are optional. |
| **Use your own servers** | Files, WebDAV, FTP, NFS, UPnP, Jellyfin, Emby, Plex and YAWF Stream. |
| **Pick up where you stopped** | Resume points, Continue Watching, Up Next, and speed and tracks remembered for each title. |
| **Keep a library** | Watchlist, Favorites, nested folders, history, a [release calendar](docs/GALLERY.md#library-and-calendar), and CSV import and export. |
| **Take films with you** | [Downloads](docs/GALLERY.md#library-and-calendar) that pause, resume and play offline. |
| **Connect only what you want** | Debrid services, Trakt, and AI recommendations from a hosted provider or your own Ollama server. All optional. |

Some of these have only been tested against stand-in servers. [Feature status](docs/FEATURE_STATUS.md) says which.

## Build it

You need a Mac with Apple silicon, Xcode 27 with the visionOS platform, and several gigabytes of free space.

```bash
git clone https://github.com/Tgk-30/VPStudio.git
cd VPStudio
open VPStudio.xcodeproj
```

Choose the **VPStudio** scheme and an **Apple Vision Pro** simulator, then press <kbd>⌘R</kbd>. The first build downloads its Swift packages and can take a quarter of an hour or more.

**On a headset**, you need visionOS 26 or later and your own signing team. Set the team and a bundle identifier of your own under **Signing & Capabilities** first.

### First launch

1. **Your own files:** open **Library → Sources**. No account or key is needed.
2. **Films and series in Home and Search:** add a free [TMDB](https://www.themoviedb.org/settings/api) API key in **Settings → Movie & TV Metadata**. An [OMDb](https://www.omdbapi.com/apikey.aspx) key is optional and adds ratings.
3. **Other services:** connect them later in Settings, only if you use them. Debrid services and hosted AI usually cost money, paid to those companies. VPStudio itself is free.

Stuck? See [building and troubleshooting](docs/BUILDING.md).

## Before you rely on it

This is version 3.0.1, build 111. The main limits today:

- Some films have shown small, regular skips on a headset. The cause is not confirmed.
- Sound direction in rooms, HDR, Dolby Vision and 3D depth still need checking on a headset.
- Episode lists of a season that is still airing can be late, incomplete or show an episode twice.
- Few online services have been tested with real accounts.
- SMB network shares are not part of this source release.
- SharePlay, Picture in Picture, Siri and Simkl sync are not available. Protected discs are refused on purpose.

[Known issues](docs/KNOWN_ISSUES.md) has the details and what helps.

## Privacy

VPStudio has no servers of its own for your library and needs no VPStudio account. Library, history and settings are stored on the device, and keys and sign-ins go in the system keychain.

Services you connect receive what they need to work. Subtitle translation sends the subtitle lines, and AI recommendations send titles and taste signals, to the provider you choose. When you look for versions of a title, the search providers that are switched on receive its ID or name. The Watch Orders pages ask an outside guide, Watch Order, for the page you open. Trailers play from YouTube.

**Full Local** turns off AI, sync, trailers and room downloads. It still uses the internet for the catalog, search providers, debrid, subtitles and streaming. **Offline** turns off internet services too, and only a YAWF Stream server or media on your local network can connect.

## Documentation

- [User manual](docs/USER_MANUAL.md)
- [Gallery](docs/GALLERY.md)
- [Building and troubleshooting](docs/BUILDING.md)
- [Feature status](docs/FEATURE_STATUS.md) and [known issues](docs/KNOWN_ISSUES.md)
- [Changelog](CHANGELOG.md)

## Contributing

Bug reports from real headsets are especially useful. Read [CONTRIBUTING.md](CONTRIBUTING.md) first, and report security problems privately as described in [SECURITY.md](SECURITY.md).

## Lawful use

Play only media you have the right to use. VPStudio hosts and supplies no films or series.

The app can search public, third-party release indexes, including torrent indexes, and a new install has some of them switched on. The project does not run them, check their listings or vouch for them, and they may list works that are not legal to download where you live. You can turn each one off in **Settings → Search Providers** and use only your own files and servers. You are responsible for how you use any source or service.

VPStudio is an independent project. It is not affiliated with or endorsed by Apple, TMDB, OMDb, Trakt, Simkl, OpenSubtitles, or any streaming, debrid, server or AI provider. Names belong to their owners.

This application uses TMDB and the TMDB APIs but is not endorsed, certified, or otherwise approved by TMDB. Streaming listings come from JustWatch via TMDB.

## License

VPStudio's own code is under the [MIT License](LICENSE). It bundles components with their own terms, including FFmpeg under the LGPL. Its source, changes and [build steps](tools/native-engine/README.md) are here too. [Where the artwork comes from](docs/ASSETS.md) lists the icon, rooms and pictures. Read the [third-party notices](VPStudio/Resources/Licenses/ThirdPartyNotices.txt) before you redistribute it.
