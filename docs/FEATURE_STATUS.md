# Feature status

What VPStudio 3.0 can do, and how far each part has been tested. Written for version 3.0.0, build 110.

| Mark | Meaning |
| --- | --- |
| **Simulator** | Used in the running app in the visionOS simulator, with silent test films. It worked. |
| **Stand-in** | The same, but against a pretend server on the test Mac. No real account or service. |
| **Partly** | Built, with automated tests or some steps seen. The whole flow has not been shown. |
| **Not available** | No working feature. |

Most of these checks were made on builds between 31 and 102, not all again on build 110. **None of these marks means "tested on a headset".** Earlier 3.0 builds have been used on a headset, but there is no feature-by-feature record from one.

## Watching

| Feature | Status | Still open |
| --- | --- | --- |
| Play, pause, seek, skip, volume, frame step | Simulator | Smoothness on a headset, where some films have skipped |
| VPStudio Player (MKV, MP4 and other containers) and Apple's player | Simulator | Wide range of real files |
| Playing over a network, skipping, reading ahead | Simulator, with a test server | Slow connections, and any connection on a headset |
| Resume after closing the app | Simulator | A film opened from Sources resumes from Sources only, see [known issues](KNOWN_ISSUES.md). One slow resume was seen on a headset and has not been measured again |
| Chapters, Skip Intro, Up Next, automatic next episode | Simulator | |
| Speed from 0.25× to 3×, remembered per title | Simulator | How sound at speed is heard |
| Audio track choice and memory | Simulator | Listening tests |
| Subtitles: text, image and external files, two languages | Simulator | |
| Subtitle size, color, background, timing | Simulator | |
| Subtitle translation | Stand-in | A real translation provider |
| Online subtitle search (OpenSubtitles) | Partly | A real account |
| Choosing between versions by resolution, codec or name | Simulator | Real providers |
| Side by side and over under 3D | Simulator | Depth and comfort on a headset |
| MV-HEVC and frame-packed 3D | Partly | Depth on a headset |
| 180° and 360° video | Simulator | Comfort on a headset |
| HDR, Dolby Vision and surround or Atmos sound | Partly | Seeing and hearing it on a headset. Results depend on the file, the player and the system |
| Protected discs (AACS, BD+, CSS) | Not available | Refused on purpose |

## Rooms

| Feature | Status | Still open |
| --- | --- | --- |
| VPStudio Cinema: four seats, house lights | Simulator | Scale and comfort on a headset |
| Christmas Room, Game Room, Lakeside Cabin, Sky Dome, Skyline Loft, Space, Void | Simulator | Realism and comfort on a headset |
| Changing rooms during a film | Simulator | |
| Importing, renaming and deleting rooms | Simulator | The system file picker |
| Room sound coming from the screen | Partly | A headset check of the 3.0 correction |
| Apple's own Environments with Apple's player | Partly | A headset check |

## Finding and keeping

| Feature | Status | Still open |
| --- | --- | --- |
| Home, title pages, seasons and cast | Simulator | Episode lists of airing seasons, see [known issues](KNOWN_ISSUES.md) |
| Search with filters, Quick Jump | Simulator | |
| Watchlist, Favorites, nested folders | Simulator | |
| History, progress, viewing stats, ratings | Simulator | |
| Release calendar and new-release badges | Simulator | Time zones |
| CSV import and export, list backup | Partly | The system file pickers |
| Downloads: pause, resume, storage, offline play | Stand-in | Real providers and poor networks |
| AI recommendations with Ollama | Stand-in | A real model |
| AI recommendations with a hosted provider | Partly | A real account |

## Sources and services

| Feature | Status | Still open |
| --- | --- | --- |
| TMDB and OMDb catalogs | Simulator, with the live services | |
| WebDAV | Stand-in | Real servers |
| SMB | Not available | Not part of this source release |
| Files, FTP, NFS, UPnP, Jellyfin, Emby, Plex | Partly | Real servers |
| Google Drive, Dropbox, OneDrive | Partly | Each needs an app registration that this repository does not include |
| Debrid: Real-Debrid, AllDebrid, Premiumize, TorBox, Debrid-Link, Offcloud, EasyNews | Stand-in for the shared screens | Real accounts, each service |
| Search providers, custom Torznab and Stremio sources | Stand-in | Real providers |
| YAWF Stream server: sign-in, profiles, accounts, reports | Stand-in | A real server |
| Trakt sync | Partly | A real account. You supply your own API app |
| Simkl | Not available | The page only shows or clears an old sign-in |

## The app itself

| Feature | Status | Still open |
| --- | --- | --- |
| Themes, accents, density, corners, motion, text size | Simulator | How glass and motion look on a headset |
| Navigation order, position and start page | Simulator | |
| Player layout, pinned controls, keyboard shortcuts | Simulator | |
| Standard, Full Local and Offline connection modes | Stand-in | |
| Reset all data | Simulator | Cleanup of signed-in accounts |
| Navigation in other languages, including Arabic layout | Partly | Most page text is English |
| Largest text size | Simulator | |
| VoiceOver, Switch Control, gaze | Partly | A full pass on a headset |
| SharePlay | Not available | Groundwork only, with no way to start or join |
| Picture in Picture, Siri | Not available | |
