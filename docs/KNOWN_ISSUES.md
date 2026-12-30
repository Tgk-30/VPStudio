# Known issues

For version 3.0.0, build 110. These are known and not fixed in this build. What has been tested, and how far, is in [Feature status](FEATURE_STATUS.md).

## Episode lists of a season that is still airing

These were found by reading the code. How often they happen with real series is not known.

| Issue | What you may see | What helps |
| --- | --- | --- |
| With both a TMDB and an OMDb key, the two may number a season differently | The same episode listed twice, under two numbers, or suggested as the next one | Use only one of the two keys |
| A poor or empty answer from OMDb can take the place of a good stored list | Episodes missing, or from another season | Open the series again later |
| A list is kept longer than intended | A new episode shows up to half an hour late, or later when the service does not answer | Open the series again later |
| A list still filling can finish after the page has moved on | An older list, for a moment, on the same series | Open the series again |
| Progress read while the list is still filling can be overwritten on the page | The newest progress is missing. It is still saved | Open the series again |
| A calendar link to an episode that arrives late | "Couldn't confirm" stays after the episode is listed | Choose the episode in the list |

## Playback

- Some films have shown small, regular skips on a headset. The cause is not confirmed.
- After a skip in a film played over a network, one wrong frame can flash before the right one.
- Heavy films over a slow connection can stop to load, most of all with Apple's player.
- After **Resume**, the subtitle line that belongs to the current moment can be missing. Skipping away and back to it brings it up.
- After a skip in a paused 4K film, the old picture can stay for a second or two beside the new time. Seen in the simulator with one heavy test film.
- Found by reading the code, not seen in use:
  - With Motion set to Reduced, a row that removes itself in Repeat & Step or Subtitle Timing might make VPStudio quit when it is pressed after scrolling.
  - A skip in an HLS stream that does not mark its key pictures can fail after about 25 seconds.
  - In a film file on the headset whose sound ends long before its picture, a skip with subtitles on can take long.
  - A film with a very large number of subtitle lines can pause for a moment after a skip.
  - A stalled subtitle request can hold up the film for a while.
  - In a film over a network whose sound has already ended, a skip can miss earlier subtitle lines, and can load up to 128 MB more each time.

## Your own files and servers

Seen in the simulator, in a review of the app:

| Issue | What you may see | What helps |
| --- | --- | --- |
| Home and History cannot open a film that was started from Sources | "The saved source isn't available" or "No saved copy is ready", and a page that asks for a catalog | Open the film again in **Library → Sources**. It offers the saved position |
| Canceling a refresh empties the list | No files and no message | Refresh again |
| **Retry** after a film could not be opened reloads the folder only | The message goes, and the film does not start | Choose the film again |
| Playback details call a film from a server "Downloads only" | A wrong description. Nothing was downloaded | |
| After setup is skipped, Home asks for setup again | No direct way to your own files | **Library → Sources** |

## Settings, lists and rooms

- If you make the main window very low, Back, the page header and the last row can be cut off, even after scrolling. Make the window taller.
- In a room, after a change of seat or room, the controls can cover the subtitles. Hide the controls and show them again.
- After a tall video, the controls can be below the picture. Look down.
- Pinning a player control, or choosing a room, reorders the list. Look before you press the same place again.
- Previewing some rooms also makes them the saved room. **Use Movie Window** undoes it.
- **Done** in Metadata Settings discards changes that are not saved, without asking.
- CSV import shows its result and its errors further down the page. The summary mentions IMDb IDs also for files that have none.
- "Removed from Watchlist" can stay on the page after you have moved on.
- The time left is rounded up to whole minutes, also for very short videos.

## Not checked on a headset, or not at all

- Sound direction in rooms was corrected for 3.0 and still needs checking by ear on a headset.
- HDR, Dolby Vision, surround sound, and the depth of 3D films need a headset check.
- Few of the online services have been tested with real accounts.
- VoiceOver and gaze control have not had a full pass.

## Not available

- SMB network shares. They are not part of this source release.
- SharePlay. The groundwork exists, but there is no way to start or join.
- Picture in Picture and Siri.
- Simkl sync. Its page only shows or clears an old sign-in.
- Protected discs. VPStudio does not get around copy protection.

## Out of date in the app

- **Settings → Playback** says 180° and 360° video needs Apple's player. VPStudio Player can show it too, in a surrounding view.
- The license page says to ask the developer for the source of the LGPL parts. It is in this repository.

## Tests

- Three tests fail and have no fix yet. They are named in [CONTRIBUTING](../CONTRIBUTING.md#making-a-change).
- One more, `theDockKeepsOneLiveSetOfControlsInsideTheWindowAtEveryWidth`, failed once in a full run and passed when repeated.
