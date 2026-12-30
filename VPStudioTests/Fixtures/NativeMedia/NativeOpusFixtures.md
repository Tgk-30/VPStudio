# Opus native-conversion fixtures

Six eight-second authored Matroska controls, not provider media. File hashes
and sizes are in `NativeOpusFixtures.json`. Generation receipts and full probe
inventories are retained under the external QA root
`native-opus-conversion-20261118-062737/fixture-lineage-final.json`.

All sources have 320 x 180, 24 fps video with an independently visible clock,
48 kHz Opus, and four two-second English SubRip cues. Stereo controls use
20, 2.5 and 60 ms Opus packets; the multichannel control contains six distinct
channel tones. Time-varying pulses at 0.41, 3.13 and 6.271 seconds expose timing
errors that a steady tone alone can hide. The 6 dB control changes only the
OpusHead signed Q8 output gain of the 20 ms stereo control. The mixed AV1
control replaces only its AVC video with AV1; audio and captions are copied.

The fixtures were authored with installed FFmpeg 9.0.2, libopus and libsvtav1.
Stereo packet variants use `-frame_duration 20|2.5|60`; only the 2.5 ms
source encoder requires `-application lowdelay`. These are source-generation
options, not app conversion quality settings. Negative source timestamps are
retained with `-avoid_negative_ts disabled`. The 20/60 ms and surround sources
have 312 samples of pre-skip; the 2.5 ms source has 120. Millisecond packet
durations must not be mistaken for the actual Opus sample count.

Acceptance compares actual AVAssetReader AAC PCM against independently
decoded source PCM, including channel identity, gain and transient alignment.
AAC conversion is lossy. Offline sample decoding does not establish audible
output, AVPlayer transport, player UI, native expansion or Apple Environments.
