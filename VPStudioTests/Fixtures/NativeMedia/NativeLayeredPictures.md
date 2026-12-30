# Films whose pictures come out of their turn

`layered-pictures.mp4` and `layered-pictures-hevc.mkv`: 240 pictures at 24 a second, 320 x 180, no sound. Taken over from the
YAWF Player (its commit 1465d6a). Runs of eight (H.264) and seven (HEVC) pictures between two others, built on one another in
layers, so that two and three of them come before a picture that is shown before them. Each picture carries its number: eight
blocks across the upper half, white for a one.

    grey="color=c=gray:s=320x180:r=24:d=10,format=yuv420p,geq=lum='if(lt(Y,90),if(gt(mod(floor(N/pow(2,floor(X/40))),2),0.5),235,16),128)':cb=128:cr=128"
    ffmpeg -f lavfi -i "$grey" -c:v libx264 -crf 24 -x264-params "bframes=8:b-pyramid=normal:b-adapt=0:keyint=48:min-keyint=48:scenecut=0:ref=4" layered-pictures.mp4
    ffmpeg -f lavfi -i "$grey" -c:v libx265 -pix_fmt yuv420p10le -crf 26 -x265-params "temporal-layers=4:bframes=7:b-adapt=0:b-pyramid=1:keyint=48:min-keyint=48:scenecut=0:no-open-gop=1" layered-pictures-hevc.mkv
