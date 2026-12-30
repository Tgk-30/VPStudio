# Building and troubleshooting

The short version is in the [README](../README.md#build-it).

## What you need

- a Mac with Apple silicon
- Xcode 27 with the visionOS platform installed (other versions are untested)
- several gigabytes of free space; the repository includes room models, a depth model and test films
- for a real headset, visionOS 26 or later and an Apple Developer signing team

## From the command line

```bash
xcodebuild build -project VPStudio.xcodeproj -scheme VPStudio \
  -destination 'generic/platform=visionOS Simulator'
```

FFmpeg comes ready built in the repository. You only need to [rebuild it](../tools/native-engine/README.md) if you change it.

Tests are covered in [CONTRIBUTING](../CONTRIBUTING.md#making-a-change).

## On a headset

Open the VPStudio target, then **Signing & Capabilities**. Choose your own team and change the bundle identifier to one of yours before you run.

## If something goes wrong

| Problem | Try this |
| --- | --- |
| No Vision Pro simulator in the list | Install visionOS under **Xcode → Settings → Components** |
| Packages do not resolve | **File → Packages → Reset Package Caches**, then build again |
| Signing fails on a headset | Use your own team and your own bundle identifier |
| Home and Search are empty | Check the TMDB or OMDb key in **Settings → Movie & TV Metadata** |
| Trakt cannot sign in | Add the client ID and secret of your own Trakt API app in **Settings → Trakt** |
| A film will not play | Try another version, or the other player in **Settings → Playback** |
