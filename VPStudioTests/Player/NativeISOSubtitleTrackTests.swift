import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import VPStudio

@Suite("Native ISO subtitle intervals")
struct NativeISOSubtitleTrackTests {
    @Test func coldIntervalReadsTheSpanningCueAndRetainsItsAuthoredEnd() async throws {
        let (url, catalog) = try await fixture()
        try await Task.detached {
            let index = try NativeISOSubtitleTrack(catalog: catalog, trackID: 4, nativeTrackIndex: 3)
            let reader = try NativeMediaFileReader(url: url)
            _ = try reader.seek(to: 17, relativeTo: SEEK_SET)
            let interval = try index.interval(sourceRange: range(1, 0.25), timestampShiftMicroseconds: 83_333, from: reader)
            #expect(try reader.seek(to: 0, relativeTo: SEEK_CUR) == 17)
            #expect(interval.cues.count == 1)
            let text = String(decoding: try NativeSubtitleWebVTT.data(cues: interval.cues,
                intervalStartMilliseconds: interval.startMilliseconds, intervalEndMilliseconds: interval.endMilliseconds), as: UTF8.self)
            #expect(text.contains("00:00:00.183 --> 00:00:01.883\nNative range English"))
            #expect(text.contains("LOCAL:00:00:01.083,MPEGTS:97470"))
            let gap = try index.interval(sourceRange: range(0, 0.05), timestampShiftMicroseconds: 0, from: reader)
            let ended = try index.interval(sourceRange: range(1.8, 0.1), timestampShiftMicroseconds: 0, from: reader)
            #expect(gap.cues.isEmpty && ended.cues.isEmpty)
        }.value
    }

    @Test func repeatedAndRateChangedEditsRetainTheirActualMappings() async throws {
        let (url, original) = try await fixture()
        try await Task.detached {
            let base = try #require(original.tracks.first { $0.id == 4 })
            let packet = try #require(base.samples.first { $0.byteCount > 2 })
            let sample = NativeISOSampleCatalog.Sample(presentation: 0, decode: 0, cursorDuration: 10_000_000,
                byteOffset: packet.byteOffset, byteCount: packet.byteCount, formatIndex: packet.formatIndex, syncFlags: packet.syncFlags)
            let edits = [NativeISOSampleCatalog.Edit(source: range(2, 8), target: range(10, 8)),
                         NativeISOSampleCatalog.Edit(source: range(2, 8), target: range(20, 4))]
            let track = NativeISOSampleCatalog.Track(id: base.id, mediaType: base.mediaType, timeScale: 1_000_000,
                edits: edits, formats: base.formats, samples: [sample])
            let catalog = NativeISOSampleCatalog(sourceLength: original.sourceLength, duration: time(30), tracks: [track])
            let index = try NativeISOSubtitleTrack(catalog: catalog, trackID: 4, nativeTrackIndex: 3)
            let reader = try NativeMediaFileReader(url: url)
            for (start, first, last) in [(13.0, 10.0, 18.0), (21, 20, 24)] {
                let result = try index.interval(sourceRange: range(start, 0.5), timestampShiftMicroseconds: 0, from: reader)
                let cue = try #require(result.cues.first)
                #expect(CMTime(value: cue.start, timescale: cue.timeBase.denominator) == time(first))
                #expect(CMTime(value: cue.start + cue.duration, timescale: cue.timeBase.denominator) == time(last))
            }
        }.value
    }

    @Test func intervalTreeFindsLongEarlierCuesWithoutResurrectingExpiredOnes() async throws {
        let (url, original) = try await fixture()
        try await Task.detached {
            let base = try #require(original.tracks.first { $0.id == 4 })
            let packet = try #require(base.samples.first { $0.byteCount > 2 })
            var samples: [NativeISOSampleCatalog.Sample] = []
            for ordinal in 0..<1_000 {
                samples.append(.init(presentation: Int64(ordinal) * 1_000, decode: Int64(ordinal) * 1_000,
                    cursorDuration: ordinal == 0 ? 1_000_000 : 1_000, byteOffset: packet.byteOffset,
                    byteCount: packet.byteCount, formatIndex: packet.formatIndex, syncFlags: packet.syncFlags))
            }
            let track = NativeISOSampleCatalog.Track(id: base.id, mediaType: base.mediaType, timeScale: 1_000,
                edits: [.init(source: range(0, 1_000), target: range(0, 1_000))], formats: base.formats, samples: samples)
            let catalog = NativeISOSampleCatalog(sourceLength: original.sourceLength, duration: time(1_000), tracks: [track])
            let index = try NativeISOSubtitleTrack(catalog: catalog, trackID: 4, nativeTrackIndex: 3)
            let result = try index.interval(sourceRange: range(999.25, 0.25), timestampShiftMicroseconds: 0,
                                            from: NativeMediaFileReader(url: url))
            #expect(result.cues.count == 2)
            #expect(result.cues.map { Double($0.start) / Double($0.timeBase.denominator) } == [0, 999])
        }.value
    }

    @Test func requestsBeyondTheActualMovieEndAreRejected() async throws {
        let (url, catalog) = try await fixture()
        try await Task.detached {
            let index = try NativeISOSubtitleTrack(catalog: catalog, trackID: 4, nativeTrackIndex: 3)
            let reader = try NativeMediaFileReader(url: url)
            let request = CMTimeRange(start: catalog.duration, duration: time(0.01))
            #expect(throws: NativeISOSubtitleTrack.Failure.invalidTiming) {
                try index.interval(sourceRange: request, timestampShiftMicroseconds: 0, from: reader)
            }
        }.value
    }

    @Test func aTruncatedPayloadFailsAndRestoresTheExclusiveReaderCursor() async throws {
        let (url, catalog) = try await fixture()
        try await Task.detached {
            let index = try NativeISOSubtitleTrack(catalog: catalog, trackID: 4, nativeTrackIndex: 3)
            let reader = try TruncatedISOTextReader(url: url)
            _ = try reader.seek(to: 17, relativeTo: SEEK_SET)
            #expect(throws: NativeISOSubtitleTrack.Failure.truncated) {
                try index.interval(sourceRange: range(1, 0.25), timestampShiftMicroseconds: 0, from: reader)
            }
            #expect(try reader.seek(to: 0, relativeTo: SEEK_CUR) == 17)
        }.value
    }

    private func fixture() async throws -> (URL, NativeISOSampleCatalog) {
        let url = try #require(Bundle(for: ISOSubtitleBundleMarker.self).url(forResource: "NativeMediaRange", withExtension: "mp4"))
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true,
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
        return (url, try await NativeISOSampleCatalog.read(asset: asset, sourceLength: Int64(Data(contentsOf: url).count)))
    }
}

private func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 1_000_000) }
private func range(_ start: Double, _ duration: Double) -> CMTimeRange { CMTimeRange(start: time(start), duration: time(duration)) }
private final class ISOSubtitleBundleMarker: NSObject {}

private final class TruncatedISOTextReader: NativeMediaByteReader, @unchecked Sendable {
    private let base: NativeMediaFileReader
    init(url: URL) throws { base = try NativeMediaFileReader(url: url) }
    func size() throws -> Int64 { try base.size() }
    func seek(to offset: Int64, relativeTo origin: Int32) throws -> Int64 { try base.seek(to: offset, relativeTo: origin) }
    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int { 0 }
    func cancel() { base.cancel() }
}
