import AVFoundation
import CoreMedia
import Foundation

/// Join actual demux stream identifiers to authored ISO tracks. Ordinal+1 is
/// never assumed to be a persistent track ID. This is not a Matroska adapter.
struct NativeISOPlaybackIndex: Sendable {
    enum Failure: Error, Equatable { case unsupported, invalidInventory, invalidClock, invalidExecutor }
    struct Stream: Sendable {
        let index: Int32
        let persistentID: CMPersistentTrackID
    }
    let catalog: NativeISOSampleCatalog
    let presentationDuration: CMTime
    let tracks: [Int32: NativeISOSampleCatalog.Track]
    let chapterTracks: [Int32: CMPersistentTrackID]
    let timedText: [Int32: NativeISOSubtitleTrack]
    let untrimmedAAC: [Int32: NativeISOUntrimmedAAC]
    private struct Pictures: Sendable { let starts: [Int64]; let end: Int64; let sync: [Double: CMTime] }
    private let pictures: [Int32: Pictures]
    var duration: Double { CMTimeGetSeconds(presentationDuration) }
    var precision: Double { tracks.values.map { 1 / Double($0.timeScale) }.max() ?? 0 }

    var describedAudioTracks: [Int32: CMPersistentTrackID] {
        tracks.compactMapValues { $0.isAudioDescription ? $0.id : nil }
    }

    init(catalog: NativeISOSampleCatalog, streams: [Stream]) throws {
        guard !Thread.isMainThread else { throw Failure.invalidExecutor }
        guard !streams.isEmpty, streams.count == catalog.tracks.count + catalog.chapterTrackIDs.count, streams.count <= 32,
              catalog.chapterTrackIDs.isDisjoint(with: catalog.tracks.map(\.id)),
              Set(streams.map(\.index)) == Set((0..<streams.count).map { Int32($0) }),
              Set(streams.map(\.persistentID)).count == streams.count else { throw Failure.invalidInventory }
        // AVFoundation's asset duration can stop at the picture's edit even
        // while an authored audio edit continues. Retain the actual longest
        // edited A/V end, not a guessed frame-sized duration tolerance.
        var end = catalog.duration
        for track in catalog.tracks {
            guard let format = track.formats.first else { throw Failure.invalidInventory }
            guard format.mediaType == kCMMediaType_Video || format.mediaType == kCMMediaType_Audio else { continue }
            for edit in track.edits {
                let last = CMTimeRangeGetEnd(edit.target)
                guard Self.exact(last), last > .zero else { throw Failure.invalidClock }
                end = max(end, last)
            }
        }
        guard Self.exact(end), end > .zero else { throw Failure.invalidClock }
        let presentation = NativeISOSampleCatalog(sourceLength: catalog.sourceLength, duration: end, tracks: catalog.tracks)
        var joined: [Int32: NativeISOSampleCatalog.Track] = [:], subtitles: [Int32: NativeISOSubtitleTrack] = [:]
        var chapterTracks: [Int32: CMPersistentTrackID] = [:]
        var pictures: [Int32: Pictures] = [:]
        for stream in streams {
            if catalog.chapterTrackIDs.contains(stream.persistentID) {
                chapterTracks[stream.index] = stream.persistentID
                continue
            }
            guard let track = catalog.tracks.first(where: { $0.id == stream.persistentID }),
                  track.timeScale > 0, track.formats.count == 1 else { throw Failure.invalidInventory }
            joined[stream.index] = track
            if track.formats[0].mediaType == kCMMediaType_Video { pictures[stream.index] = try Self.pictureIndex(track) }
            if track.formats[0].mediaSubtype == kCMTextFormatType_3GText {
                subtitles[stream.index] = try NativeISOSubtitleTrack(catalog: presentation, trackID: track.id, nativeTrackIndex: stream.index)
            }
        }
        untrimmedAAC = try NativeISOUntrimmedAAC.qualifiedTracks(joined)
        self.catalog = catalog; presentationDuration = end; tracks = joined; timedText = subtitles; self.pictures = pictures
        self.chapterTracks = chapterTracks
    }

    /// Index display order once; each on-demand conversion finds its interval
    /// by binary search instead of rescanning/sorting the entire movie.
    func videoTimeline(track: Int32, interval: Range<TimeInterval>) throws -> NativeVideoRendition.Timeline {
        guard let picture = pictures[track], interval.lowerBound.isFinite, interval.upperBound.isFinite,
              interval.lowerBound >= 0, interval.upperBound > interval.lowerBound, interval.upperBound <= duration,
              interval.upperBound < Double(Int64.max) / 90_000 else { throw Failure.invalidClock }
        let start = Int64((interval.lowerBound * 90_000).rounded()), end = Int64((interval.upperBound * 90_000).rounded())
        func lowerBound(_ value: Int64) -> Int {
            var low = 0, high = picture.starts.count
            while low < high {
                let middle = low + (high - low) / 2
                if picture.starts[middle] < value { low = middle + 1 } else { high = middle }
            }
            return low
        }
        let first = lowerBound(start), last = lowerBound(end)
        guard last > first, last - first <= 1_807 else { throw Failure.invalidClock }
        let values = (first..<last).map { offset in
            let next = offset + 1 < picture.starts.count ? picture.starts[offset + 1] : picture.end
            return NativeVideoRendition.PictureTiming(presentation: picture.starts[offset], duration: next - picture.starts[offset])
        }
        return try NativeVideoRendition.Timeline(pictures: values)
    }

    func sourceRange(track: Int32, interval: Range<TimeInterval>) throws -> CMTimeRange {
        guard let picture = pictures[track], let start = picture.sync[interval.lowerBound],
              let end = interval.upperBound == duration ? presentationDuration : picture.sync[interval.upperBound] else { throw Failure.invalidClock }
        return try NativeISOSubtitleTrack.exactRange(start: start, end: end)
    }

    private static func pictureIndex(_ track: NativeISOSampleCatalog.Track) throws -> Pictures {
        let edits = track.edits.filter { $0.source != nil }
        guard edits.count == 1, let edit = edits.first, let source = edit.source,
              source.duration == edit.target.duration, edit.target.start == .zero else { throw Failure.unsupported }
        var starts: [Int64] = [], sync: [Double: CMTime] = [:]
        for (offset, sample) in track.samples.enumerated() {
            if offset % 64 == 0 { try Task.checkCancellation() }
            let pts = CMTime(value: sample.presentation, timescale: track.timeScale)
            if pts < source.start || pts >= CMTimeRangeGetEnd(source) { continue }
            let mapped = CMTimeSubtract(pts, source.start)
            guard Self.exact(mapped) else { throw Failure.invalidClock }
            if sample.isFullSync {
                guard sync.updateValue(mapped, forKey: CMTimeGetSeconds(mapped)) == nil else { throw Failure.invalidClock }
            }
            let output = CMTimeConvertScale(mapped, timescale: 90_000, method: .roundHalfAwayFromZero)
            guard output.isNumeric, output.value >= 0 else { throw Failure.invalidClock }
            starts.append(output.value)
        }
        starts.sort()
        let end = CMTimeConvertScale(edit.target.duration, timescale: 90_000, method: .roundHalfAwayFromZero)
        guard end.isNumeric, starts.first == 0, starts.last! < end.value,
              zip(starts, starts.dropFirst()).allSatisfy({ $0 < $1 }) else { throw Failure.invalidClock }
        return Pictures(starts: starts, end: end.value, sync: sync)
    }

    func videoBoundaries(track index: Int32) throws -> [Double] {
        guard let track = tracks[index], track.formats[0].mediaType == kCMMediaType_Video else { throw Failure.invalidInventory }
        let edits = track.edits.compactMap { edit -> NativeISOSampleCatalog.Edit? in edit.source == nil ? nil : edit }
        // Repeated/rate-changed picture edits need a separately verified packet
        // timeline. Text edits already have their own exact interval mapping.
        guard edits.count == 1, let edit = edits.first, let source = edit.source,
              source.duration == edit.target.duration, edit.target.start == .zero else { throw Failure.unsupported }
        var starts: [Double] = []
        for sample in track.samples where sample.isFullSync {
            let media = CMTime(value: sample.presentation, timescale: track.timeScale)
            guard media >= source.start, media < CMTimeRangeGetEnd(source) else { continue }
            let mapped = CMTimeSubtract(media, source.start)
            guard Self.exact(mapped) else { throw Failure.invalidClock }
            let value = CMTimeGetSeconds(mapped)
            guard value.isFinite, value >= 0, value < duration else { throw Failure.invalidClock }
            starts.append(value)
        }
        starts.sort()
        guard !starts.isEmpty, starts.count <= 20_000, starts.first == 0,
              zip(starts, starts.dropFirst()).allSatisfy({ $0 < $1 }) else { throw Failure.invalidClock }
        return starts + [duration]
    }

    func maximumFrameRate(track index: Int32) throws -> Double {
        guard let track = tracks[index], track.formats[0].mediaType == kCMMediaType_Video,
              track.samples.count > 1 else { throw Failure.invalidClock }
        var shortest = Int64.max
        for (first, last) in zip(track.samples, track.samples.dropFirst()) {
            let delta = last.decode.subtractingReportingOverflow(first.decode)
            guard !delta.overflow, delta.partialValue > 0 else { throw Failure.invalidClock }
            shortest = min(shortest, delta.partialValue)
        }
        let rate = Double(track.timeScale) / Double(shortest)
        guard rate.isFinite, rate >= 1, rate <= 120.001 else { throw Failure.invalidClock }
        return min(120, rate)
    }

    private static func exact(_ time: CMTime) -> Bool {
        time.isNumeric && time.timescale > 0 && time.epoch == 0 && !time.flags.contains(.hasBeenRounded)
    }
}
