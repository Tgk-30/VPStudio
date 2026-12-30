import Foundation

/// Maps a container's raw packet timestamps onto VPStudio Player's clock,
/// which starts at zero and never jumps.
///
/// Matroska, MP4 and AVI start near zero and are left alone (no timeline).
/// MPEG-TS starts wherever the broadcaster's clock was (Blu-ray: often 600 s
/// or more) and may jump when recordings were joined (FFmpeg reads a jump
/// backwards as a 33-bit wrap, about +26.5 hours). For those files the
/// timeline holds runs of continuous timestamps ("segments"), each with the
/// byte where it starts and where it sits on the playback clock.
///
/// At open, byte-seekable formats are sampled at even byte steps; a step
/// whose timestamps go backwards or run far ahead of the bytes read marks a
/// new segment. Where exactly a segment begins is refined as the file is
/// read in order. Seeking into a discontinuous file is done by byte, as
/// KSMEPlayer does, but from this map instead of an average bit rate.
struct NativeEngineTimeline: Sendable, Equatable {
    struct Segment: Sendable, Equatable {
        var byte: Int64
        var raw: Double
        var playback: Double
        var offset: Double { playback - raw }
    }

    /// A raw step bigger than this between neighbouring packets of one
    /// stream is a discontinuity (KSMEPlayer uses the same 10 s).
    static let jump = 10.0

    private(set) var segments: [Segment]
    /// Bytes per second of playback (measured from the samples).
    let byteRate: Double?
    /// The file can be positioned by byte (sampled formats only).
    let mapsBytes: Bool
    /// Playback length when the file is discontinuous (FFmpeg's own estimate
    /// spans the raw jumps).
    let mappedDuration: Double?

    /// Start-time normalisation only: raw `start` becomes playback zero.
    init(start: Double, mapsBytes: Bool = false, byteRate: Double? = nil) {
        segments = [Segment(byte: 0, raw: start, playback: 0)]
        self.mapsBytes = mapsBytes
        self.byteRate = byteRate
        mappedDuration = nil
    }

    /// Builds the map from timestamp samples taken at increasing byte
    /// positions. `start` is the file's first timestamp; `size` its length.
    init(samples unsorted: [(byte: Int64, raw: Double)], start: Double, size: Int64?) {
        mapsBytes = true
        let samples = unsorted.sorted { $0.byte < $1.byte }
        // Bytes per second over steps that look continuous.
        var rates: [Double] = []
        for (a, b) in zip(samples, samples.dropFirst()) where b.raw > a.raw && b.byte > a.byte {
            rates.append(Double(b.byte - a.byte) / (b.raw - a.raw))
        }
        rates.sort()
        let rate = rates.isEmpty ? nil : rates[rates.count / 2]
        byteRate = rate
        var segments = [Segment(byte: 0, raw: start, playback: 0)]
        var previous: (byte: Int64, raw: Double)? = samples.first.map { ($0.byte, $0.raw) }
        for sample in samples.dropFirst() {
            guard let last = previous else { break }
            defer { previous = (sample.byte, sample.raw) }
            let step = sample.raw - last.raw
            let expected = rate.map { Double(sample.byte - last.byte) / $0 } ?? step
            if step > -0.5, step <= expected * 3 + Self.jump { continue }
            let lastPlayback = last.raw + segments[segments.count - 1].offset
            segments.append(Segment(byte: sample.byte, raw: sample.raw, playback: lastPlayback + max(0, expected)))
        }
        self.segments = segments
        if segments.count > 1, let rate, let size, let last = samples.last {
            let lastPlayback = last.raw + segments[segments.count - 1].offset
            mappedDuration = lastPlayback + Double(max(0, size - last.byte)) / rate
        } else {
            mappedDuration = nil
        }
    }

    var isDiscontinuous: Bool { segments.count > 1 }

    /// The segment a packet at `byte` with timestamp `raw` belongs to. The
    /// sampled boundary is only known to lie between two samples, so the
    /// neighbouring segment is also considered; the one that puts the packet
    /// nearest where its byte position says it should be wins.
    func segmentIndex(raw: Double, byte: Int64?) -> Int {
        guard segments.count > 1 else { return 0 }
        guard let byte, byte >= 0 else { return segments.count - 1 }
        let index = segments.lastIndex { $0.byte <= byte } ?? 0
        guard index + 1 < segments.count, let rate = byteRate, rate > 0 else { return index }
        let expected = segments[index].playback + Double(byte - segments[index].byte) / rate
        let here = abs(raw + segments[index].offset - expected)
        let next = abs(raw + segments[index + 1].offset - expected)
        return next < here ? index + 1 : index
    }

    func offset(raw: Double, byte: Int64?) -> Double { segments[segmentIndex(raw: raw, byte: byte)].offset }

    /// Raw timestamp for a playback time, for a continuous file.
    func raw(forPlayback time: Double) -> Double { time - segments[0].offset }

    /// Where to start reading for a playback time in a discontinuous file.
    func byte(forPlayback time: Double, size: Int64?) -> Int64? {
        guard let rate = byteRate, rate > 0 else { return nil }
        let segment = segments.last { $0.playback <= time } ?? segments[0]
        var byte = segment.byte + Int64((time - segment.playback) * rate)
        if let size, size > 0 { byte = min(byte, size - 1) }
        return max(0, byte)
    }

    /// A stream's timestamps just jumped at `byte`: the packet there plays at
    /// `playback`. Either a sampled boundary moves to where the jump really
    /// is (and everything after it keeps its distance), or a jump the samples
    /// missed becomes a new segment.
    /// `previousStart` is the start byte of the segment the stream's previous
    /// packet was in (a stable identity; indices shift when one is inserted).
    mutating func refine(byte: Int64, raw: Double, playback: Double, previousStart: Int64) {
        let chosen = segmentIndex(raw: raw, byte: byte)
        if segments[chosen].byte > previousStart {
            let delta = playback - (raw + segments[chosen].offset)
            segments[chosen].byte = min(segments[chosen].byte, byte)
            segments[chosen].raw = raw
            segments[chosen].playback = playback
            for index in segments.indices where index > chosen { segments[index].playback += delta }
        } else {
            let insertAt = (segments.lastIndex { $0.byte <= byte } ?? 0) + 1
            segments.insert(Segment(byte: byte, raw: raw, playback: playback), at: insertAt)
        }
    }
}
