# 7.1 audio fixtures

Used by `NativeEngineSurroundTests`, `NativeAudioTranscoderTests`,
`NativeConvertedAudioSessionTests` and `KSSurroundOutputTests`. They check
that no route hands an 8-channel bed to the renderer: Apple Vision Pro played
7.1 silent while the same mix as 5.1 played.

| File | Audio | Content |
|---|---|---|
| NativeMedia71Silent.mkv | FLAC 7.1 + H.264 | digital silence (pre-existing) |
| NativeMediaEAC371Silent.mkv | E-AC-3 7.1 (5.1 independent + Lrs/Rrs dependent substream) + H.264 | digital silence |
| NativeMediaPCM71Silent.mkv | PCM s16le, 8 unlabeled channels + H.264 | digital silence |
| NativeMediaOpus71Silent.mkv | Opus 7.1 (mapping family 1) + H.264 | digital silence |
| NativeAudioFLAC71Tones.mkv | FLAC 7.1, audio only, 1 s | -40 dBFS tones: FL 220, FR 330, FC 440, LFE 55, BL 550, BR 660, SL 770, SR 880 Hz. Decode-only; never route it to a player. |

FFmpeg has no E-AC-3 dependent-substream encoder, no 7.1 TrueHD encoder and no
DTS-HD MA encoder. `tools/native-engine/surround-fixtures/make_eac3_71.py`
turns FFmpeg's silent stereo E-AC-3 frames into dependent frames (strmtyp 1,
chanmap Lrs/Rrs). It removes the independent-only fields, which are the
converter exponent strategies and the per-block convsnroffste flag, and
recomputes the CRC. It reads their bit positions from an FFmpeg 6.1.7 decoder
patched to print them. FFmpeg 6.1.7 and 9.0 both decode the result as 7.1
with `-err_detect crccheck+explode` and report no error. To rebuild, run
`make-fixtures.sh <dir with e71.eac3> VPStudioTests/Fixtures/NativeMedia`
(it uses `-n` and never overwrites).

## Added by the lead after review (2026-12-19)

- `NativeAudioFLAC71FullScale.mkv`: 1 s, 7.1 FLAC, every channel a different 0 dBFS sine. **Decode-only** (audible); never route it to a player. It proves the 7.1→5.1 fold scales down instead of clipping on VPStudio Player.
  `ffmpeg -f lavfi -i "aevalsrc=sin(2*PI*220*t)|…|sin(2*PI*440*t):s=48000:d=1:c=7.1" -c:a flac -sample_fmt s32`
- `NativeAudioGap10msSilent.mkv`: 2 s of silent stereo FLAC (1024-sample frames). From 1 s on, timestamps are shifted by 10 ms, leaving one real 10.7 ms gap. It proves the continuity window keeps real gaps.
  `ffmpeg -f lavfi -i anullsrc=r=48000:cl=stereo -t 2 -af "asetpts='if(gte(T,1),PTS+0.010/TB,PTS)'" -c:a flac -frame_size 1024`

