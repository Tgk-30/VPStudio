# Films with fields of their own, and with a pixel shape inside the stream

Taken over from the YAWF Player (its commit de1fba2, generator `tools/qa/field-fixture/make.py` there). All silent.

- `fields-together.mp4` (150,690 bytes) and `fields-apart.ts` (186,120 bytes): H.264, 128 x 64, 75 frames at 25 a second, top field
  first, a key picture every second. Each field is a picture of its own; in the MP4 both are in one packet, in the transport stream
  each has its own. Every field shows its number, 0 to 149, in Gray code: eight columns in the upper half, white for a one, the lowest
  bit on the left. The MP4 has no `fiel` box, so nothing outside the pictures says that there are fields.
- `wide-pixels.ts` (4,700 bytes): H.264, 352 x 288, 12 pictures at 25 a second with B-frames, pixels of 64:33 stated in the H.264 stream.
- `wide-pixels-packed.mp4` (1,767 bytes): the same pictures, unit for unit, as an MP4 with an `avcC` record and without a `pasp` box.
  Made for VPStudio by hand, because ffmpeg's own writer would add the box and the question would be gone.
