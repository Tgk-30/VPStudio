#!/bin/zsh
# Builds an LGPL-2.1+ FFmpeg as dynamic xcframeworks for visionOS device and
# simulator. Module names match FFmpegKit (Libavcodec, Libavformat, Libavutil,
# Libswresample, Libswscale) so code importing them builds unchanged.
#
# usage: build-ffmpeg-lgpl.sh <ffmpeg-source-dir> <out-dir> [dav1d-source-dir]
#
# dav1d (BSD-2) is linked statically into Libavcodec for AV1 software decode.
#
# Deliberately absent: --enable-gpl, --enable-version3, --enable-nonfree and
# every external GPL library. The native engine never lets FFmpeg open a URL:
# it feeds the demuxer through VPStudio's range reader (SSRF checks, Privacy
# mode) and sets an empty protocol_whitelist. Network protocols (HTTPS through
# Apple's SecureTransport, LGPL-compatible) are built only for KSPlayer, the
# fallback engine until Stage B removes it.
set -euo pipefail
SRC=${1:?ffmpeg source dir}; OUT=${2:?output dir}; DAV1D=${3:-}
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode-beta.app/Contents/Developer}
MIN_OS=26.0
LIBS=(avutil swresample swscale avcodec avformat avfilter)
typeset -A DEPS FRAMEWORKS
DEPS=(avutil "" swresample "avutil" swscale "avutil" avcodec "avutil swresample" avformat "avcodec avutil swresample"
      avfilter "avutil swscale swresample")
FRAMEWORKS=(avutil "CoreFoundation CoreVideo CoreMedia VideoToolbox Foundation"
            swresample "" swscale ""
            avcodec "CoreFoundation CoreVideo CoreMedia VideoToolbox AudioToolbox Foundation"
            avformat "CoreFoundation Foundation Security" avfilter "")

mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)

# FFmpeg 6.1 predates visionOS. Both OpenGL compatibility keys are explicitly
# unavailable there; ask for Metal-compatible IOSurface buffers instead.
VT="$SRC/libavcodec/videotoolbox.c"
if ! grep -q 'TARGET_OS_VISION' "$VT"; then
  perl -0pi -e 's/#if TARGET_OS_IPHONE\n(\s*CFDictionarySetValue\(buffer_attributes, kCVPixelBufferOpenGLESCompatibilityKey)/#if TARGET_OS_VISION\n    CFDictionarySetValue(buffer_attributes, kCVPixelBufferMetalCompatibilityKey, kCFBooleanTrue);\n#elif TARGET_OS_IPHONE\n$1/' "$VT"
  grep -q 'kCVPixelBufferMetalCompatibilityKey' "$VT" || { echo "visionOS videotoolbox patch did not apply"; exit 1; }
fi

# fMP4 HLS seeks (EXT-X-MAP). hls_read_seek resets the segment byte position
# to 0, so after a seek the mov demuxer meets the new fragment's moof at an
# offset its fragment index already holds, keeps that fragment's old samples
# and fails with "partial file" (a seek to 9.3 s showed 4.6 s). Backport of
# upstream 380a518c439d ("avformat/mov: if pos has been reset, clear fragments
# and indexes and search for next root", trac #7359, first released in 8.0)
# with its leak fix e8c94e31da65 (free each item's stream_info).
MOV="$SRC/libavformat/mov.c"
if ! grep -q 'if (s->pb->pos == 0) {' "$MOV"; then
  cat > "$OUT/mov-fmp4-seek.patch" <<'EOF'
--- a/libavformat/mov.c
+++ b/libavformat/mov.c
@@ -9019,15 +9019,15 @@

     if (index >= 0 && index < mov->frag_index.nb_items)
         target = mov->frag_index.item[index].moof_offset;
-    if (avio_seek(s->pb, target, SEEK_SET) != target) {
+    if (target >= 0 && avio_seek(s->pb, target, SEEK_SET) != target) {
         av_log(mov->fc, AV_LOG_ERROR, "root atom offset 0x%"PRIx64": partial file\n", target);
         return AVERROR_INVALIDDATA;
     }

     mov->next_root_atom = 0;
-    if (index < 0 || index >= mov->frag_index.nb_items)
+    if ((index < 0 && target >= 0) || index >= mov->frag_index.nb_items)
         index = search_frag_moof_offset(&mov->frag_index, target);
-    if (index < mov->frag_index.nb_items &&
+    if (index >= 0 && index < mov->frag_index.nb_items &&
         mov->frag_index.item[index].moof_offset == target) {
         if (index + 1 < mov->frag_index.nb_items)
             mov->next_root_atom = mov->frag_index.item[index + 1].moof_offset;
@@ -9146,10 +9146,46 @@
     MOVStreamContext *sc;
     AVIndexEntry *sample;
     AVStream *st = NULL;
+    FFStream *avsti = NULL;
     int64_t current_index;
     int ret;
+    int i;
     mov->fc = s;
  retry:
+    if (s->pb->pos == 0) {
+
+        // Discard current fragment index
+        if (mov->frag_index.allocated_size > 0) {
+            for(int i = 0; i < mov->frag_index.nb_items; i++) {
+                av_freep(&mov->frag_index.item[i].stream_info);
+            }
+            av_freep(&mov->frag_index.item);
+            mov->frag_index.nb_items = 0;
+            mov->frag_index.allocated_size = 0;
+            mov->frag_index.current = -1;
+            mov->frag_index.complete = 0;
+        }
+
+        for (i = 0; i < s->nb_streams; i++) {
+            AVStream *avst = s->streams[i];
+            MOVStreamContext *msc = avst->priv_data;
+
+            // Clear current sample
+            mov_current_sample_set(msc, 0);
+            msc->ctts_index = 0;
+
+            // Discard current index entries
+            avsti = ffstream(avst);
+            if (avsti->index_entries_allocated_size > 0) {
+                av_freep(&avsti->index_entries);
+                avsti->index_entries_allocated_size = 0;
+                avsti->nb_index_entries = 0;
+            }
+        }
+
+        if ((ret = mov_switch_root(s, -1, -1)) < 0)
+            return ret;
+    }
     sample = mov_find_next_sample(s, &st);
     if (!sample || (mov->next_root_atom && sample->pos > mov->next_root_atom)) {
         if (!mov->next_root_atom)
EOF
  # Dry run first so a mismatched tree is never left half patched.
  { patch -d "$SRC" -p1 -N --dry-run < "$OUT/mov-fmp4-seek.patch" && patch -d "$SRC" -p1 -N --no-backup-if-mismatch < "$OUT/mov-fmp4-seek.patch"; } \
    > "$OUT/patch-mov.log" 2>&1 || { cat "$OUT/patch-mov.log"; echo "mov fMP4 seek patch did not apply"; exit 1; }
fi
grep -q 'if (s->pb->pos == 0) {' "$MOV" && grep -q 'if (target >= 0 && avio_seek(s->pb, target, SEEK_SET) != target) {' "$MOV" \
  && grep -q 'av_freep(&mov->frag_index.item\[i\].stream_info);' "$MOV" \
  || { echo "mov fMP4 seek patch is missing from $MOV"; exit 1; }

build_platform() {
  local sdk=$1 triple=$2 name=$3
  local sysroot; sysroot=$(xcrun --sdk "$sdk" --show-sdk-path)
  local cc; cc=$(xcrun --sdk "$sdk" -f clang)
  local work="$OUT/work/$name" prefix="$OUT/prefix/$name"
  local lib Name fw f dep platform
  local -a links
  rm -rf "$work"; mkdir -p "$work" "$prefix"
  local dav1dFlags=()
  if [[ -n $DAV1D ]]; then
    local cross="$OUT/work/$name-dav1d.cross" dwork="$OUT/work/$name-dav1d"
    cat > "$cross" <<EOF
[binaries]
c = '$cc'
ar = '$(xcrun --sdk "$sdk" -f ar)'
strip = '$(xcrun --sdk "$sdk" -f strip)'
[built-in options]
c_args = ['-target', '$triple', '-isysroot', '$sysroot', '-Os']
c_link_args = ['-target', '$triple', '-isysroot', '$sysroot']
[host_machine]
system = 'darwin'
cpu_family = 'aarch64'
cpu = 'arm64'
endian = 'little'
EOF
    rm -rf "$dwork"
    meson setup "$dwork" "$DAV1D" --cross-file "$cross" --prefix "$prefix" --libdir lib --default-library static \
      -Denable_tools=false -Denable_tests=false -Denable_examples=false -Dbitdepths=8,16 > "$OUT/dav1d-$name.log" 2>&1 \
      || { tail -20 "$OUT/dav1d-$name.log"; exit 1; }
    ninja -C "$dwork" install >> "$OUT/dav1d-$name.log" 2>&1 || { tail -20 "$OUT/dav1d-$name.log"; exit 1; }
    dav1dFlags=(--enable-libdav1d)
    export PKG_CONFIG_LIBDIR="$prefix/lib/pkgconfig"
  fi
  (cd "$work" && "$SRC/configure" \
      --prefix="$prefix" \
      --enable-cross-compile --target-os=darwin --arch=aarch64 \
      --cc="$cc" --sysroot="$sysroot" \
      --extra-cflags="-target $triple -fembed-bitcode-marker -Os" \
      --extra-ldflags="-target $triple" \
      --enable-static --disable-shared --enable-pic \
      --disable-programs --disable-doc --disable-avdevice --disable-postproc \
      --pkg-config=pkg-config --pkg-config-flags=--static $dav1dFlags \
      --enable-network --enable-iconv --disable-bzlib --disable-lzma --disable-sdl2 --disable-xlib \
      --enable-securetransport --disable-debug --enable-optimizations \
      --enable-videotoolbox --enable-audiotoolbox --disable-appkit --disable-avfoundation --disable-coreimage \
      --disable-encoders --enable-encoder=aac --enable-encoder=alac --enable-encoder=flac \
      --enable-encoder='pcm_*' --enable-encoder=movtext --enable-encoder=webvtt \
      --enable-encoder=h264_videotoolbox --enable-encoder=hevc_videotoolbox \
      --disable-muxers --enable-muxer=mov --enable-muxer=mp4 --enable-muxer=ipod --enable-muxer=matroska \
      --enable-muxer=mpegts --enable-muxer=adts --enable-muxer=flac --enable-muxer=webvtt --enable-muxer=hls \
      --disable-indevs --disable-outdevs \
      --disable-filters --enable-filter=buffer --enable-filter=buffersink --enable-filter=bwdif \
      --enable-filter=yadif --enable-filter=format --enable-filter=null \
      --enable-filter=abuffer --enable-filter=abuffersink --enable-filter=aformat --enable-filter=anull \
      --enable-filter=transpose --enable-filter=hflip --enable-filter=vflip --enable-filter=crop \
      --disable-protocols --enable-protocol=file,http,https,tcp,tls,hls,crypto,data,httpproxy,subfile,concat \
      --disable-demuxer=rtsp,rtp,sdp,sap --disable-muxer=rtp,rtsp,sap \
    > "$OUT/configure-$name.log" 2>&1) || { tail -30 "$OUT/configure-$name.log"; exit 1; }
  grep -q '^License: LGPL version 2.1 or later' "$OUT/configure-$name.log" \
    || { echo "configure did not report LGPL 2.1+ for $name"; grep '^License' "$OUT/configure-$name.log"; exit 1; }
  make -C "$work" -j"$(sysctl -n hw.ncpu)" > "$OUT/make-$name.log" 2>&1 || { tail -40 "$OUT/make-$name.log"; exit 1; }
  make -C "$work" install > /dev/null 2>&1

  for lib in $LIBS; do
    Name="Lib${lib}"
    fw="$OUT/frameworks/$name/$Name.framework"
    rm -rf "$fw"; mkdir -p "$fw/Headers" "$fw/Modules"
    links=()
    for dep in ${=DEPS[$lib]}; do links+=("-F$OUT/frameworks/$name" "-framework" "Lib$dep"); done
    for f in ${=FRAMEWORKS[$lib]}; do links+=("-framework" "$f"); done
    "$cc" -target "$triple" -isysroot "$sysroot" -dynamiclib \
      -install_name "@rpath/$Name.framework/$Name" \
      -Wl,-all_load "$prefix/lib/lib$lib.a" $( [[ $lib == avcodec && -f "$prefix/lib/libdav1d.a" ]] && echo "$prefix/lib/libdav1d.a" ) \
      $links -lz -liconv -lc++ -compatibility_version 1 -current_version 1 \
      -o "$fw/$Name"
    cp -R "$prefix/include/lib$lib/." "$fw/Headers/"
    cat > "$fw/Modules/module.modulemap" <<EOF
framework module $Name [system] {
    umbrella "."
    exclude header "xvmc.h"
    exclude header "vdpau.h"
    exclude header "qsv.h"
    exclude header "dxva2.h"
    exclude header "d3d11va.h"
    exclude header "mathops.h"
    exclude header "videotoolbox.h"
    exclude header "hwcontext_vulkan.h"
    exclude header "hwcontext_cuda.h"
    exclude header "hwcontext_d3d11va.h"
    exclude header "hwcontext_dxva2.h"
    exclude header "hwcontext_opencl.h"
    exclude header "hwcontext_qsv.h"
    exclude header "hwcontext_vaapi.h"
    exclude header "hwcontext_vdpau.h"
    exclude header "hwcontext_drm.h"
    exclude header "hwcontext_mediacodec.h"
    exclude header "hwcontext_d3d12va.h"
    exclude header "hwcontext_amf.h"
    export *
}
EOF
    [[ $sdk == xrsimulator ]] && platform=XRSimulator || platform=XROS
    /usr/libexec/PlistBuddy -c "Clear dict" \
      -c "Add :CFBundleExecutable string $Name" \
      -c "Add :CFBundleIdentifier string com.tgk30.VPStudio.ffmpeg.$lib" \
      -c "Add :CFBundleName string $Name" \
      -c "Add :CFBundlePackageType string FMWK" \
      -c "Add :CFBundleShortVersionString string 6.1.7" \
      -c "Add :CFBundleVersion string 1" \
      -c "Add :MinimumOSVersion string $MIN_OS" \
      -c "Add :CFBundleSupportedPlatforms array" \
      -c "Add :CFBundleSupportedPlatforms:0 string $platform" \
      "$fw/Info.plist" >/dev/null 2>&1 || true
  done
}

build_platform xros "arm64-apple-xros$MIN_OS" xros-arm64
build_platform xrsimulator "arm64-apple-xros$MIN_OS-simulator" xros-arm64-simulator

for lib in $LIBS; do
  Name="Lib${lib}"
  rm -rf "$OUT/$Name.xcframework"
  xcodebuild -create-xcframework \
    -framework "$OUT/frameworks/xros-arm64/$Name.framework" \
    -framework "$OUT/frameworks/xros-arm64-simulator/$Name.framework" \
    -output "$OUT/$Name.xcframework" > /dev/null
done
cp "$SRC/COPYING.LGPLv2.1" "$OUT/LICENSE-FFmpeg-LGPLv2.1.txt"
echo "built: $(cd "$OUT" && /bin/ls -d *.xcframework | tr '\n' ' ')"
