# Indexed MP4 input fixture

Derived from the existing authored `NativeMediaRange.mkv` with FFmpeg 9.0.2:

```sh
ffmpeg -i NativeMediaRange.mkv -map 0 -c:v copy -c:a copy -c:s mov_text -movflags +faststart NativeMediaRange.mp4
```

The HEVC video and both AAC tracks retain every coded packet payload. The two
SubRip tracks become genuine tx3g subtitle tracks. Container timing and subtitle
sample representation differ; this is not an audio-priming or player-fidelity
claim. The tiny 64×48 test picture is not a production-quality fallback.

`NativeMediaRangeMP4Packets.json` records all 242 demuxed packets in order with
their track index, native presentation timestamp and SHA256 payload hash. The
native-Mac input check with the project's FFmpeg n6.1.1 independently matches
these records. The app test target also uses them for the actual HTTP-range case.

Source MKV SHA256: `6ed503a013fe44bc4ca2b996603db26185366b4832aef887e46ab4762b4cdcb3`

MP4 SHA256: `93e91f6d47811a35b5f29319c5ad731c237606755f97334486d8e3be39e08d7c`

Packet-record SHA256: `5646e5363d4c567d9b0fc0828a1ce1d0fba4d5d421086aaf333c5e055228f17b`
