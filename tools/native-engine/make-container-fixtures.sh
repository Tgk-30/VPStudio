#!/bin/zsh
# Regenerates the silent container fixtures VPStudio Player's KSPlayer-parity
# tests use (MPEG-TS, Blu-ray M2TS, a discontinuous TS, WMV, FLV, MPEG-PS,
# RealMedia and HLS). Every picture is flat grey whose luma encodes its frame
# number (Y = 16 + 2 × frame), so a test can read which picture is on screen.
# Audio is digital silence (anullsrc). Captions come from PGSTrackSwitch.mkv.
#
# usage: make-container-fixtures.sh [ffmpeg] [--seek-only]
set -euo pipefail
FF=${1:-/opt/homebrew/bin/ffmpeg}
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
FX=$ROOT/VPStudioTests/Fixtures/NativeMedia
HLS=$FX/NativeHLS
q=(-hide_banner -loglevel error -y)
gray() { echo "color=c=black:s=320x180:r=$1:d=$2,geq=lum='16+2*(N+$3)':cb=128:cr=128"; }
h264=(-c:v libx264 -preset veryfast -qp 2 -keyint_min 10 -g 10 -sc_threshold 0 -bf 2 -pix_fmt yuv420p)
silence48=(-f lavfi -i anullsrc=r=48000:cl=stereo)
silence44=(-f lavfi -i anullsrc=r=44100:cl=stereo)

# Picture-only seeks, including a decode-order P49 before B47. Keep these
# separate from the A/V fixtures used to check track discovery and timing.
seek="$FX/NativeSeekHLS"
mkdir -p "$seek"
(
  cd "$seek"
  video=(-f lavfi -i "$(gray 5 12 0)" -an $h264 -f hls -hls_time 4 -hls_playlist_type vod)
  $FF $q $video -hls_segment_filename 'seekPlain%d.ts' seekPlain.m3u8
  printf '0123456789abcdef' > seekEnc.key
  printf 'seekEnc.key\nseekEnc.key\n000102030405060708090a0b0c0d0e0f\n' > keyinfo.txt
  $FF $q $video -hls_key_info_file keyinfo.txt -hls_segment_filename 'seekEnc%d.ts' seekEnc.m3u8
  rm keyinfo.txt
  $FF $q $video -hls_segment_type fmp4 -hls_fmp4_init_filename seekInit.mp4 -hls_segment_filename 'seekFrag%d.m4s' seekFrag.m3u8
  # Every segment starts at the same timestamp, but the frame numbers continue.
  for i in 0 1 2; do
    $FF $q -f lavfi -i "$(gray 5 4 $((i * 20)))" -an $h264 -bf 0 -f mpegts "reset$i.ts"
  done
  printf '#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXTINF:4,\nreset0.ts\n#EXT-X-DISCONTINUITY\n#EXTINF:4,\nreset1.ts\n#EXT-X-DISCONTINUITY\n#EXTINF:4,\nreset2.ts\n#EXT-X-ENDLIST\n' > seekReset.m3u8
)
offsets=(100 0 5000)
for i in 1 2 3; do
  $FF $q -f lavfi -i "$(gray 4 8 $(( (i - 1) * 32 )))" -an $h264 -g 8 -keyint_min 8 -bf 0 \
    -output_ts_offset ${offsets[$i]} -f mpegts -
done > "$FX/NativeSeekDiscontinuous.ts"
$FF $q -f lavfi -i "$(gray 5 12 0)" -an -c:v libvpx -b:v 60k -g 10 -crf 4 -f ogg "$FX/NativeSeekVP8.ogv"
if [[ ${2:-} == --seek-only ]]; then exit 0; fi

# Video only: left/top eye Y=48, right/bottom Y=208. VP9 takes the actual
# decode-to-pixel-buffer path, not H.264's compressed presentation path.
packed() {
  $FF $q -f lavfi -i "color=black:s=${2}:r=5:d=1,geq=lum='if(lt($4),48,208)':cb=128:cr=128" \
    -an -c:v libvpx-vp9 -lossless 1 -threads 1 -pix_fmt yuv420p -metadata:s:v:0 stereo_mode="$3" \
    "$FX/NativePacked$1.mkv"
}
packed HalfSBS 160x90 left_right 'X,W/2'
packed FullSBS 320x90 left_right 'X,W/2'
packed HalfOU 160x90 top_bottom 'Y,H/2'
packed FullOU 160x180 top_bottom 'Y,H/2'

# 20 s MPEG-TS: H.264, AAC (eng) + MP2 (fra), DVB bitmap captions (eng). 2 s GOPs.
$FF $q -f lavfi -i "$(gray 5 20 0)" $silence48 $silence48 -i "$FX/PGSTrackSwitch.mkv" \
  -map 0:v -map 1:a -map 2:a -map 3:s:0 -t 20 $h264 -c:a:0 aac -b:a:0 64k -c:a:1 mp2 -b:a:1 96k -c:s dvbsub \
  -metadata:s:a:0 language=eng -metadata:s:a:1 language=fra -metadata:s:s:0 language=eng \
  -f mpegts "$FX/NativeContainerTS.ts"

# 12 s Blu-ray-style M2TS: 192-byte packets, clock starting at 600 s, AC-3, PGS captions (deu).
$FF $q -f lavfi -i "$(gray 5 12 0)" $silence48 -i "$FX/PGSTrackSwitch.mkv" \
  -map 0:v -map 1:a -map 2:s:1 -t 12 $h264 -c:a ac3 -b:a 96k -c:s copy \
  -metadata:s:a:0 language=eng -metadata:s:s:0 language=deu -mpegts_m2ts_mode 1 -output_ts_offset 600 \
  -f mpegts "$FX/NativeContainerM2TS.m2ts"

# 24 s TS joined from three 8 s recordings whose clocks start at 100 s, 0 s
# (FFmpeg reads that as a 33-bit wrap) and 5000 s. 4 fps, 2 s GOPs.
work=$(mktemp -d)
offsets=(100 0 5000)
for i in 1 2 3; do
  $FF $q -f lavfi -i "$(gray 4 8 $(( (i - 1) * 32 )))" $silence48 -t 8 -c:v libx264 -preset veryfast -qp 2 -g 8 -keyint_min 8 \
    -sc_threshold 0 -bf 0 -pix_fmt yuv420p -c:a aac -b:a 64k -output_ts_offset ${offsets[$i]} -f mpegts "$work/part$i.ts"
done
cat "$work/part1.ts" "$work/part2.ts" "$work/part3.ts" > "$FX/NativeContainerDiscontinuous.ts"
rm -rf "$work"

# 12 s Windows Media: WMV2 + WMA2.
$FF $q -f lavfi -i "$(gray 5 12 0)" $silence44 -t 12 -c:v wmv2 -q:v 2 -g 10 -c:a wmav2 -b:a 64k \
  -metadata:s:a:0 language=eng -f asf "$FX/NativeContainerWMV.wmv"
# 12 s FLV: H.264 + AAC with the onMetaData keyframe index, and Sorenson + MP3.
$FF $q -f lavfi -i "$(gray 5 12 0)" $silence44 -t 12 $h264 -c:a aac -b:a 64k -flvflags add_keyframe_index "$FX/NativeContainerFLV.flv"
$FF $q -f lavfi -i "$(gray 5 12 0)" $silence44 -t 12 -c:v flv -q:v 4 -g 10 -c:a libmp3lame -b:a 64k "$FX/NativeContainerSorenson.flv"
# 12 s MPEG program stream (DVD-style): MPEG-2 + MP2.
$FF $q -f lavfi -i "$(gray 5 12 0)" $silence48 -t 12 -c:v mpeg2video -q:v 2 -g 10 -bf 2 -c:a mp2 -b:a 128k -f vob "$FX/NativeContainerPS.mpg"
# 12 s RealMedia: RV20 + AC-3.
$FF $q -f lavfi -i "$(gray 5 12 0)" $silence44 -t 12 -c:v rv20 -q:v 2 -g 10 -c:a ac3 -b:a 96k -f rm "$FX/NativeContainerRM.rm"

# HLS VOD, 12 s in 4 s segments (2 s GOPs): plain TS, AES-128 TS, and fMP4.
rm -rf "$HLS"; mkdir -p "$HLS"
hls=(-f lavfi -i "$(gray 5 12 0)" $silence48 -t 12 $h264 -c:a aac -b:a 64k -f hls -hls_time 4 -hls_playlist_type vod)
(cd "$HLS"
 $FF $q $hls -hls_segment_filename 'plain%d.ts' plain.m3u8
 printf '0123456789abcdef' > enc.key
 printf 'enc.key\nenc.key\n000102030405060708090a0b0c0d0e0f\n' > keyinfo.txt
 $FF $q $hls -hls_key_info_file keyinfo.txt -hls_segment_filename 'enc%d.ts' enc.m3u8
 rm keyinfo.txt
 $FF $q $hls -hls_segment_type fmp4 -hls_fmp4_init_filename frag_init.mp4 -hls_segment_filename 'frag%d.m4s' frag.m3u8)
# 6 min Matroska for skip and read-ahead tests over HTTP: tiny H.264 (2 s GOPs),
# silent AAC and one text subtitle track, near-constant bitrate (about 3 MB).
srt=$(mktemp -t vpseek).srt
for t in $(seq 5 30 335); do
  printf '%d\n%02d:%02d:%02d,000 --> %02d:%02d:%02d,000\nLine at %d seconds\n\n' $((t / 30 + 1)) \
    $((t / 3600)) $((t % 3600 / 60)) $((t % 60)) $(((t + 4) / 3600)) $(((t + 4) % 3600 / 60)) $(((t + 4) % 60)) $t
done > "$srt"
$FF $q -f lavfi -i testsrc2=size=160x90:rate=12 -f lavfi -i anullsrc=r=48000:cl=mono -i "$srt" -t 360 \
  -map 0:v -map 1:a -map 2 -c:v libx264 -preset veryfast -b:v 64k -maxrate 64k -bufsize 128k \
  -g 24 -keyint_min 24 -sc_threshold 0 -pix_fmt yuv420p -c:a aac -b:a 16k -c:s srt \
  -metadata:s:s:0 language=eng "$FX/NativeSeekSixMinutesSilent.mkv"
rm -f "$srt"

# Renderer tests: AC-3 silence decodes to small nonzero samples. Retain
# the M2TS start time and captions, and encode RV20 with its original fps.
$FF $q -copyts -i "$FX/NativeContainerM2TS.m2ts" -map 0:v -map 0:s -an -c copy \
  -mpegts_m2ts_mode 1 -mpegts_copyts 1 "$FX/NativeSeekM2TS.m2ts"
$FF $q -f lavfi -i "$(gray 5 12 0)" -an -c:v rv20 -q:v 2 -g 10 -f rm "$FX/NativeSeekRM.rm"
$FF $q -i "$FX/NativeSeekSixMinutesSilent.mkv" -t 30 -map 0:v -c copy -an "$FX/NativeStallVideo.mkv"

# Small video-only renderer cases. The original A/V sources remain in the
# decode-only tests. NoCues keeps a duration but no index: turn the Cues
# element into an equal-size EBML Void and invalidate its SeekID.
for name in VP9HDR10Clock.mkv AnamorphicVP9Clock.mkv MPEG2Clock.mkv WebMVP8Clock.webm; do
  $FF $q -i "$FX/NativeMedia$name" -map 0:v -an -c copy -t 2 "$FX/NativeSeek$name"
done
$FF $q -f lavfi -i 'testsrc2=size=160x90:rate=24:duration=2' -an -c:v libvpx-vp9 -threads 2 -b:v 64k "$FX/NativeSeekVP9SDR.webm"
$FF $q -i "$FX/NativeSeekVP9SDR.webm" -an -c copy "$FX/NativeSeekVP9SDR.mkv"
$FF $q -i "$FX/NativeMedia4KHDR10OpenGOPClock80.mkv" -map 0:v -an -t 6 -c copy "$FX/NativeSeekHDR10.mkv"
$FF $q -i "$FX/NativeMediaNoCues.mkv" -map 0:v -an -c copy "$FX/NativeSeekNoCues.mkv"
python3 - "$FX/NativeSeekNoCues.mkv" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
data = path.read_bytes()
cues = bytes.fromhex('1c53bb6b')
assert data.count(cues) == 2
offset = data.rindex(cues)
size = len(data) - offset - 5
assert 0 < size < 0x0fffffff
path.write_bytes(data[:offset].replace(cues, bytes.fromhex('1f43b676')) +
                 b'\xec' + (0x10000000 | size).to_bytes(4, 'big') + bytes(size))
PY
# Audio switch: both tracks must decode to exact zeroes.
$FF $q -i "$FX/NativeSeekSixMinutesSilent.mkv" $silence48 -t 5 -map 0:v -map 0:a -map 1:a \
  -c copy -c:a:1 truehd -strict -2 "$FX/NativeSeekTracks.mkv"
# Subtitle preroll must discard video while an audio timing stream remains.
# The small TS spans many ranges, with a keyframe every 2 s.
mkdir -p "$FX/NativeSeekLoose"
$FF $q -f lavfi -i "color=black:s=160x90:r=5:d=120" $silence48 -i "$FX/PGSTrackSwitch.mkv" \
  -map 0:v -map 1:a -map 2:s:0 -t 120 $h264 -c:a aac -b:a 32k -c:s dvbsub -f mpegts "$TMPDIR/NativeSeekLoose.ts"
$FF $q -i "$TMPDIR/NativeSeekLoose.ts" -map 0 -c copy -f segment -segment_time 10 \
  -segment_list "$FX/NativeSeekLoose/seek.m3u8" "$FX/NativeSeekLoose/part%d.ts"

# A/V underrun: the eight-second picture gap lets a blocked demuxer
# exhaust video while it still has decoded, silent PCM to play. Put the
# seek index first so the initial seek does not trip the mid-file gate.
$FF $q -f lavfi -i 'color=black:s=160x90:r=24:d=16' -f lavfi -i anullsrc=r=16000:cl=mono \
  -vf "select='not(between(t,4,11.99))'" -fps_mode vfr -c:v libx264 -bf 0 -g 24 -threads 2 -c:a pcm_s16le -t 16 -cues_to_front 1 "$FX/NativeStallAV.mkv"

# The same video-only recording: explicit mono and missing metadata
# have identical SBS title hints; the tagged SBS control has no hint.
stereoFixture=(-f lavfi -i 'color=black:s=160x90:r=5:d=1' -an -c:v libx264 -threads 2)
$FF $q $stereoFixture -metadata:s:v:0 stereo_mode=mono "$FX/NativeSeek.mono.SBS.mkv"
$FF $q $stereoFixture "$FX/NativeSeek.unknown.SBS.mkv"
$FF $q $stereoFixture -metadata:s:v:0 stereo_mode=left_right "$FX/NativeSeekPacked.mkv"

echo "fixtures written to $FX"
