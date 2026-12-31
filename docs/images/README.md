# Images

There are four kinds of picture here. Apart from the files under Others, each one belongs to one kind.

## Simulator captures

These show VPStudio running in the visionOS simulator. They were cropped, resized and compressed, and the four corners of window pictures were made transparent. Nothing was drawn in or painted over.

The film on screen is a silent test film made for these pictures. Library, Search and Calendar show invented titles. Their posters and catalog data were made for these pictures, and a small server on the test Mac supplied them in place of the real catalog. The tab bar below the window was cropped away together with the simulator's living room. In the four pictures of the player in its window, the room behind it is the simulator's own scene, made by Apple. It is not part of VPStudio.

The genre pictures in Search are the project owner's own. See [ASSETS.md](../ASSETS.md).

"Build" is the internal test build of 3.0 that was running. The settings pictures come from earlier builds, so small details can differ. The source hash is the start of the SHA-256 of the uncropped capture, which is not in this repository.

| File | Shows | Build | Taken | Source hash |
| --- | --- | --- | --- | --- |
| player.jpg | The player in its window | 106 | 2026-12-28 | `c74ea6dd2543` |
| player-subtitles.jpg | Player with the Subtitles menu | 106 | 2026-12-28 | `13561854a2ba` |
| player-chapters.jpg | Player with the Chapters panel | 106 | 2026-12-28 | `5be85929fcbb` |
| player-tools.jpg | Player Tools | 106 | 2026-12-28 | `f39b73d55f80` |
| player-room.jpg | Playing in Lakeside Cabin | 106 | 2026-12-28 | `a8990cfd32e1` |
| library.webp | My Library | 106 | 2026-12-28 | `675b314cc16f` |
| search.webp | Search start page | 106 | 2026-12-28 | `7466c6e2c3f9` |
| calendar.webp | Calendar | 106 | 2026-12-28 | `7fd2c49d7b6d` |
| caption-style.webp | Subtitle settings | 81 | 2026-12-22 | `bf8423f4d6a4` |
| playback-settings.webp | Playback settings | 97 | 2026-12-24 | `f1d547ef177c` |
| appearance.webp | Appearance settings | 81 | 2026-12-22 | `0a52e0a1d138` |
| connection-modes.webp | Privacy & Data settings | 81 | 2026-12-22 | `b23b9e0a0307` |

## Edited headset captures

`cinema-lights-on.webp` and `cinema-lights-down.webp` started as the project owner's own captures of VPStudio Cinema on Apple Vision Pro, with a 3.0 test build.

- **From the capture:** the room, its lights, the seats, and the original placement of the screen and control panel. The pictures were straightened, cropped and brightened, so the room looks lighter than in the headset.
- **Added:** the film pictures, which are AI-generated from written descriptions, with a faint glow around them. They replace the film that was playing. The size and shape of the picture on the screen were chosen to match a wide film.
- **Drawn again:** the control panel with the house lights on, with an invented title. Its last line, a hint about Expand, was left out. The finished lights-on illustration was later retouched with AI to center the controls beneath the screen.

The original headset captures were not sent to an image generator. The previously composited, fictional lights-on showcase image was used for the AI-assisted centering edit.

## Redrawn screens

`home-redraw.webp`, `title-page-redraw.webp`, `player-window-redraw.webp`, `top10-redraw.webp`, `services-redraw.webp`, `downloads-redraw.webp` and `environments-redraw.webp` are drawings of the app, not screenshots. All but the player show the optional side bar; the app starts with a tab bar below the window.

- **From the app:** the layout, wording, controls, icons, colors and room pictures. Each screen was measured from a headset capture, then drawn again.
- **Invented:** every film and series, its rating and year, and the service marks. Progress, episode numbers, file counts and file sizes are made up.
- **AI-generated, from written descriptions only:** the posters, banners, stills, cast portraits and the night landscape behind the window. No capture was sent to an image generator.
- **Left out:** the "JustWatch via TMDB" credit and the "TMDB" rating label, which the app shows with real listings. The film page also leaves out the ratings and the age rating. The Environments drawing also leaves out the import button and the text at the top of that page.

## Room renders

`room-space-render.webp`, `room-cabin-render.webp`, `room-sky-dome-render.webp` and `room-skyline-loft-render.webp` are compressed copies of the app's own room previews. So is the cinema picture the front page and gallery take from `VPStudio/Resources/Environments`, which is used as it is. They were rendered in Blender by the scripts in [tools/environments](../../tools/environments) and [tools/AsterCinema](../../tools/AsterCinema). They show the rooms empty, not the app running.

## Others

`icon.png` is the app icon from the asset catalog, cut to the circle visionOS shows. `social-preview.jpg` is a composition for link previews: the redrawn Home window over the Space render, with the icon and the app's name.
