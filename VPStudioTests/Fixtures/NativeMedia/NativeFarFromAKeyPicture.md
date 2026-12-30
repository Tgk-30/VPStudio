# A film whose only key picture is its first

`far-from-a-key-picture.mp4`: 264 pictures at 24 a second, 3840 x 2160, H.264, no sound, 121,824 bytes. Taken over from the YAWF
Player (its commit 7df85c2). A start or a jump into it has to decode every picture from the first on: 96 for the fourth second, 199
for 8.3 s. Each picture carries its number modulo 256: eight blocks across the upper half, white for a one, the lowest bit on the left.

    grey="color=c=gray:s=320x180:r=24:d=11,format=yuv420p,geq=lum='if(lt(Y,90),if(gt(mod(floor(N/pow(2,floor(X/40))),2),0.5),235,16),128)':cb=128:cr=128"
    ffmpeg -f lavfi -i "$grey" -vf scale=3840:2160:flags=neighbor -c:v libx264 -crf 24 -x264-params "keyint=264:min-keyint=264:scenecut=0:bframes=3:ref=2" far-from-a-key-picture.mp4
