# Native VP9 conversion controls

Six authored Matroska files, not provider media or WebM admission acceptance.
`NativeVP9Fixtures.json` records accepted file hashes and sizes. Exact installed
FFmpeg 9/libvpx/libopus generation commands and full inventories are retained in
the external QA root `native-vp9-conversion-20261118-071836`.

SDR8, SDR10, HDR10, HLG and AltRef contain eight seconds of 1280 x 720, 24 fps
video, independently visible source clocks, 48 kHz stereo Opus and four English
SubRip cues. The ten-bit controls contain an authored 800-level moving luma
ramp, not an eight-bit picture merely tagged as ten bit. PQ/HLG retain BT.2020
primaries and nonconstant-luminance matrix; SDR10 remains BT.709 SDR. The four-K
PQ control contains two seconds at 3840 x 2160. All have limited-range 4:2:0.

The accepted AltRef file is a genuine two-pass VP9 control: 192 displayed
packets contain 208 coded pictures, including 16 invisible reference pictures
in 16 superframes. The initial one-pass source had no such pictures despite
the encoder options; it is explicitly rejected as alternate-reference evidence.
The actual packet-inventory test guards this distinction.

Independent readback compares exactly 48 matched pictures per interval. Both
time bases are normalized for picture-index PSNR after native timing/cadence
checks. Untrimmed filter graphs can process an extra EOF pair despite a
48-frame output limit; those probe measurements are rejected. Native decoding
also checks actual P010/NV12 output, source geometry/cadence, colour extensions
and more than 256 decoded luma levels for these ten-bit ramps.

VP9-to-AVC/HEVC and Opus-to-AAC are lossy conversions. These synthetic/offline
checks do not prove commercial-film fidelity, audible output, HDR headset
quality, AVPlayer transport, caption pixels, expansion, Apple Environments,
live-provider performance or accessibility acceptance.
