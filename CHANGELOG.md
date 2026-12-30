# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## 3.0.1 (build 111)

Playing and resuming:

- Resume on Home and in Library → History opens a film from Library → Sources again, from the same folder or server and at its saved position. A film in a folder or on a server that was last watched in 3.0.0 has to be opened in Sources once more first. If a location was forgotten or a file is gone, the message says so. The saved position stays.
- Subtitles that come on after Resume or a skip show the line that is up at that moment, for local files too.
- In a room, choosing another seat puts the controls where you are looking from now. Before, they could cover the subtitles if you had moved.

Library and settings:

- Sources: canceling a refresh keeps the files on the page. **Retry** repeats what failed, for example opening the film, and not only the folder's list.
- Setting up the metadata key while importing a list of titles keeps the list you typed.
- Quick Jump: Return opens the row that is highlighted.
- Privacy & Data: the message about a saved or failed change stays in view, at the largest text size too.
- The main window has a smallest size. Before, it could be made so low that Back and the last rows were cut off.

Tests: three movie session tests that failed in 3.0.0 expected older behavior. They now check what the app does.

## 3.0.0 (build 110)

- Privacy & Data: the three choices stay where they are when one is saved. Before, a second press in the same place could choose another mode. One line above them says which mode is on, that a choice is being saved, or that it could not be saved and which mode stays on.
- The X on the card for a video that cannot be played closes it. Before, it could not be pressed.
- With Motion set to Reduced, VPStudio could quit when a row in Player Tools was dragged to scroll and then pressed. Fixed for the rows that close the menu or open Jump to Time or Zoom.

## 3.0.0 (build 109)

- This source release has no SMB network shares. Files, WebDAV, FTP, NFS, UPnP, media servers and cloud drives are unchanged. A share saved with another build isn't listed, but stays saved with its sign-in until all data is reset.

## 3.0.0 (build 107)

Reading that had no end after a skip now has one:

- A film that cannot be shown also ends its search for earlier subtitle lines. Before, that search could run on until the app was closed.
- The search for earlier subtitle lines stops within about 1 MB of film once it is no longer wanted, also where a film has no sound or subtitles for a long time. All film it reads while searching counts toward its limit.
- In recordings that do not mark their key pictures, a skip has one limit for the whole search (256 MB or 18 seconds) and in most recordings no longer reads the same part again for each try. HLS streams are an exception, see [known issues](docs/KNOWN_ISSUES.md). When the limit is reached, the film goes on from the next key picture.

## 3.0.0 (build 106)

- History scrolls more evenly: its cards no longer have a gradient edge.
- A film over a network starts and skips on a small first piece, and later pieces are no longer than the film in hand allows.
- Apple's player: a heavy film's opening is read in growing pieces, so it starts sooner.
- With subtitles on, a skip shows its picture first and finds earlier subtitle lines afterwards.
- Skips in transport and program streams find the right key picture in long groups. Picture times are even for FLV, Windows Media and RealMedia too.
- Closing a film lets go of its file or connection at once.
- The mark at launch is the app icon.
- This source release uses its own light map for movie reflections in VPStudio Cinema, so they can look different from earlier builds, most of all close to the screen.
- With both a TMDB and an OMDb key, a season also lists the released episodes only TMDB has, once TMDB confirms it is the same series and the numbering matches. Rows OMDb already lists keep their identity, so history and downloads stay with them.
- The episode list of a season that is still airing is refreshed after 15 minutes instead of an hour (a day for stored OMDb replies).

## 3.0.0 (build 103)

- A key or sign-in that is being changed is used only once the change is saved. Until then, and when it is refused, the earlier one stays in use.
- Search: erasing the words asked about stops the AI answer to them.
- Search: Return leaves the focus to the system, so that text fields can take it again afterwards.
- Posters: the score is in the top corner and no longer covers the poster's own title.
- A poster's context menu stays in front of the tab bar.

## 3.0.0 (build 102)

- Search: an AI answer takes the place of the title search it was asked over. Old results, their next page and an old error no longer come back under it or cover it.
- An AI request that fails says so with Try Again and Dismiss. An answer is still there after opening a pick and going back, and a phrase stopped by leaving Search says so.

## 3.0.0 (build 101)

Security and privacy, after an independent review of build 100:

- A privacy mode, AI provider, key or sync switch that cannot be read never counts as permission: nothing is sent, and the app says so.
- Saved sign-ins are kept in the keychain only. A refused save or deletion is shown and tried again, and a locked keychain no longer opens setup.
- Settings pages and setup keep keys and choices they could not read.
- Automatic recommendations and automatic subtitle search stay off while their switch cannot be read. The page shows it and reads again.
- Changing a saved key or sign-in keeps the earlier one until the new one is checked and saved. If that cannot be undone, the app says so and tries again each time it opens.
- Indexer and OpenSubtitles keys stay with the server they were given for. An indexer saved with http that redirects to https must be saved with https.
- Downloads use a session of their own without cookies, saved sign-ins or cache.
- FTP says before saving that name, password and films travel unprotected.
- Release builds write no titles, addresses or head positions to the system log.
- Auto-Scrobble shows as off until it is switched on, as it always behaved.

## 3.0.0 (build 100)

- VPStudio Player, an engine of the app's own on LGPL FFmpeg, replaces KSPlayer; no GPL code ships.
- 3D films (side by side, over under, MV-HEVC, frame packed), Dolby Atmos and 7.1 handling, HDR.
- Redesigned Home, services with franchises, Library, Search, Calendar, title pages and player menus.
- Built-in rooms with the film's sound at the picture; YAWF server support; translations of subtitles.
- TMDB as a full catalogue, OMDb optional.

## [1.0.0] - 2024-02-28

### Initial Public Release
- First public release of VPStudio
