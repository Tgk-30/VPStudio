#!/bin/bash
# Regenerates the 7.1 audio fixtures. $1 = scratch dir holding e71.eac3, $2 = fixture dir.
set -euo pipefail
S=$1; FX=$2
F=(/opt/homebrew/bin/ffmpeg -v error -n)
V=(-f lavfi -i testsrc2=s=160x90:r=24:d=2)
VC=(-c:v libx264 -preset veryslow -crf 40 -g 24 -pix_fmt yuv420p)
"${F[@]}" "${V[@]}" -i "$S/e71.eac3" -map 0:v -map 1:a "${VC[@]}" -c:a copy -t 2 -metadata:s:a:0 language=eng "$FX/NativeMediaEAC371Silent.mkv"
"${F[@]}" "${V[@]}" -f lavfi -i "anullsrc=r=48000:cl=7.1" -map 0:v -map 1:a "${VC[@]}" -c:a pcm_s16le -t 1 "$FX/NativeMediaPCM71Silent.mkv"
"${F[@]}" "${V[@]}" -f lavfi -i "anullsrc=r=48000:cl=7.1" -map 0:v -map 1:a "${VC[@]}" -c:a libopus -b:a 96k -t 2 "$FX/NativeMediaOpus71Silent.mkv"
"${F[@]}" -f lavfi -i "aevalsrc=0.01*sin(2*PI*220*t)|0.01*sin(2*PI*330*t)|0.01*sin(2*PI*440*t)|0.01*sin(2*PI*55*t)|0.01*sin(2*PI*550*t)|0.01*sin(2*PI*660*t)|0.01*sin(2*PI*770*t)|0.01*sin(2*PI*880*t):s=48000:c=7.1:d=1" -c:a flac -sample_fmt s16 "$FX/NativeAudioFLAC71Tones.mkv"
