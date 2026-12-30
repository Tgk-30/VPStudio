# Native Vorbis conversion controls

These are authored eight-second controls, not provider media. Sizes and SHA-256
hashes are in `NativeVorbisFixtures.json`; exact generation commands, rejected
attempts and packet inventories are retained outside the repository, in
`native-vorbis-20261118-093812`.

- Stereo48/44/96 use libvorbis at 48/44.1/96 kHz, quality 5. Transients force
  variable short/long windows. Fixed48 uses FFmpeg's experimental native Vorbis
  encoder with fixed windows, not libvorbis.
- Each channel contains a 433 Hz tone plus Gaussian pulses at 0.411, 3.131 and
  6.271 seconds. Stereo44 adds a 7.993-second tail pulse to expose dropped final
  audio. The expression is `0.12*sin(2*PI*433*t)` plus
  `0.5*exp(-((t-pulseTime)*1000)^2)` for each pulse, authored with `aevalsrc`.
- VP9 packet-copies the existing NativeMediaWebMVP9Clock video and both authored
  WebVTT tracks, replaces Opus with Stereo48 Vorbis, and retains eight seconds.
  Subtitle payloads are copied, not re-encoded. Its voice/markup cues occupy
  the four-to-six-second interval, not the six-to-eight-second interval.

The app retains the original coded sample clock. Stereo44 is resampled to the
48 kHz film-delivery clock before AAC encoding. Independent source PCM decoding
and resampling verifies real transient alignment, including the final pulse.
AAC is lossy; these offline controls do not establish audible playback, player
interaction, live-provider throughput, commercial-film fidelity or Apple cinema.
