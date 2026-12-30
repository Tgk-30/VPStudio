# FFmpeg source offer and replacement

VPStudio uses dynamically linked FFmpeg 6.1.7 libraries under the GNU LGPL 2.1 or later: Libavcodec, Libavformat, Libavutil, Libavfilter, Libswresample and Libswscale. dav1d 1.5.5 (BSD 2-Clause) is linked into Libavcodec to decode AV1. The GPL, version 3 and nonfree options of FFmpeg are off.

The complete corresponding source is in this repository, at no charge:

| Part | File | SHA-256 |
| --- | --- | --- |
| FFmpeg 6.1.7, as released | [ffmpeg-6.1.7.tar.xz](../../Vendor/VPMedia/SourceOffers/ffmpeg-6.1.7.tar.xz) | `bda602e66efa78163a8c6d3280b984f75e680d6fe4d521761fa8d72c816e2e08` |
| Its release signature | [ffmpeg-6.1.7.tar.xz.asc](../../Vendor/VPMedia/SourceOffers/ffmpeg-6.1.7.tar.xz.asc) | |
| dav1d 1.5.5, as released | [dav1d-1.5.5.tar.xz](../../Vendor/VPMedia/SourceOffers/dav1d-1.5.5.tar.xz) | `ca96b1d0ba3f01f55de7231d775892b64994ba061aaeeaaa4f662a390b3abf9e` |
| VPStudio's changes to FFmpeg | [ffmpeg-6.1.7-vpstudio.patch](ffmpeg-6.1.7-vpstudio.patch) | |
| Configuration, build and packaging | [build-ffmpeg-lgpl.sh](build-ffmpeg-lgpl.sh) | |

The signature is good for FFmpeg's release key, fingerprint `FCF9 86EA 15E6 E293 A564 4F10 B432 2F04 D676 58D8`. The dav1d hash is the one VideoLAN publishes. dav1d is not changed.

Keep these files, the app source and all notices with every distribution, including binaries. The license is in [LICENSE-FFmpeg-LGPLv2.1.txt](../../Vendor/VPMedia/LICENSE-FFmpeg-LGPLv2.1.txt), and the dav1d license is in the [third-party notices](../../VPStudio/Resources/Licenses/ThirdPartyNotices.txt).

## Changes to FFmpeg

- `libavcodec/videotoolbox.c`, 18 December 2026: on visionOS, ask for Metal-compatible picture buffers, because the OpenGL keys do not exist there.
- `libavformat/mov.c`, 20 December 2026: seeking in fragmented MP4 streams. A backport of FFmpeg's own commits 380a518c439d and e8c94e31da65.

The build script makes both changes itself. The patch file shows them in one place. Do not apply it before you run the script.

## Building

You need a Mac with Apple silicon, Xcode with the visionOS platform, and `meson`, `ninja`, `nasm` and `pkg-config`. Run from the repository root. Use a new folder outside the checkout, and full paths.

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
B="$HOME/ffmpeg-build"
mkdir -p "$B/source"
tar xJf Vendor/VPMedia/SourceOffers/ffmpeg-6.1.7.tar.xz -C "$B/source"
tar xJf Vendor/VPMedia/SourceOffers/dav1d-1.5.5.tar.xz -C "$B/source"
tools/native-engine/build-ffmpeg-lgpl.sh "$B/source/ffmpeg-6.1.7" "$B/out" "$B/source/dav1d-1.5.5"
```

The script stops if FFmpeg does not report "LGPL version 2.1 or later". It writes six xcframeworks, for the headset and the simulator, to the output folder.

The bundled libraries were built with Xcode 27 and the visionOS 27.0 SDK. FFmpeg records its configure options and output folder inside each library, so a build in another folder is not identical byte for byte.

## Modifying or replacing

You may modify these libraries, use a compatible replacement, and reverse engineer for debugging such changes.

1. Edit the extracted FFmpeg source, then run the script as above.
2. Replace the matching `Vendor/VPMedia/Frameworks/Lib*.xcframework` folders with the new ones. Keep the module names, the public interface and the install names `@rpath/Lib….framework/Lib…`.
3. In Xcode, choose **File → Packages → Reset Package Caches**. Build and sign VPStudio with your own team.

The app loads the libraries from its `Frameworks` folder, so no other relinking material is needed. Do not swap a library after signing. Keep a record of your changes and their dates.
