# Contributing to VPStudio

Thank you for helping. Good bug reports, small fixes and headset testing are all useful.

## Reporting a bug

Search the open issues first. Then tell us:

- the version and build from Settings
- a headset (which model) or the simulator, and the visionOS version
- what you did, what you expected and what happened
- for playback: the container, video and audio formats, the player in use, and the time in the film

Remove keys, tokens, server addresses, signed links and personal titles from text and screenshots. Do not attach copyrighted media. Security problems go through [SECURITY.md](SECURITY.md).

## Setting up

Follow [Build it](README.md#build-it). Use `VPStudio.xcodeproj` and the shared **VPStudio** scheme. `Package.swift` helps with looking through the code, but it does not replace the Xcode build.

## Making a change

1. For anything large, open an issue first so we can agree on the shape.
2. Keep one change per pull request, and leave unrelated code alone.
3. Match the style around you.
4. Add a test that fails without your change, where that is practical.
5. Run the source lints and the tests that cover what you touched.

```bash
python3 tools/lint/source_lints.py

xcodebuild test -scheme VPStudio \
  -destination 'platform=visionOS Simulator,name=Apple Vision Pro' \
  -only-testing:'VPStudioTests/<SuiteName>'
```

`<SuiteName>` is the name of the `@Suite` type, which often differs from the file name. If you have several simulators with the same name, use `id=<simulator id>` in place of `name=`.

Three tests are known to fail and have no fix yet: `coldHEVCResumeAndItsPausedRepeatMustMatchIndependentSourcePixels`, `invalidStartupSourceTimesDoNotPublishAnEndpoint` and `unsupportedIndexedHEVCIsRejectedBeforePublishingANativeEndpoint`. A full run can take well over an hour.

Some tests play audible tones. Turn your sound down before a full run.

In the pull request, say what you tested and where. "Simulator only" is a fine answer. For interface changes, add before and after screenshots.

## Media and assets

- Use generated or freely licensed media in tests, issues and screenshots. No film posters, studio logos or real accounts.
- Say where a new asset came from and under which license.
- Raise new dependencies in an issue first. The app does not take GPL code, because that would change the license of the whole project.
- VPStudio refuses protected discs. Changes that get around copy protection will not be accepted.

## License

By contributing, you agree that your work is released under the project's [MIT License](LICENSE).
