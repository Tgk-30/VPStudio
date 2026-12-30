# A recording whose only key picture is its first

`NativeSeekOneKeyPicture.ts`: 240 s, five pictures a second, 64 x 64, H.264, silent AAC, 1,002,040 bytes. Made for this project; the
picture is a flat grey that changes with its number. A skip near its end finds no key picture behind it.

    ffmpeg -f lavfi -i "color=c=black:s=64x64:r=5:d=240,geq=lum='16+mod(N,200)':cb=128:cr=128" -f lavfi -i anullsrc=r=48000:cl=mono \
      -t 240 -c:v libx264 -preset veryfast -qp 30 -x264-params "keyint=infinite:min-keyint=100000:scenecut=0:bframes=2" \
      -pix_fmt yuv420p -c:a aac -b:a 16k -f mpegts NativeSeekOneKeyPicture.ts
