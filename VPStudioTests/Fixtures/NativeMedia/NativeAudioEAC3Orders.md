# NativeAudioEAC3Orders.json

Twelve short E-AC-3 streams, one for each speaker set FFmpeg 9 can write, five packets each (0.16 s), made with
`review/fixes/twentieth/make-streams.py`. Every speaker carries its own quiet sine (0.01 of full scale):
FL 500, FR 750, FC 1000, SL 1250, SR 1500, BC 1750, LFE 60 Hz. No third-party sound.
Never played: the tests read and decode it in memory only.

`mask` is the speaker set as FFmpeg reports it, `units` are the packets in Base64.
