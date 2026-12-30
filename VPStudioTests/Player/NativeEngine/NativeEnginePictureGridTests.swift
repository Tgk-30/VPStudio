import AVFoundation
import CoreMedia
import Foundation
import Libavcodec
import Libavutil
import Testing
@testable import VPStudio

/// Matroska rounds picture times to whole milliseconds. Arithmetic on times,
/// and three small silent films read without a player.
@Suite("VPStudio Player picture times")
struct NativeEnginePictureGridTests {
    private static let ntsc = 1_001.0 / 24

    private func grid(track: Double? = nil, stream: Double? = nil, unit: Double = 0.001,
                      container: NativeMediaInput.Container = .matroska) throws -> NativeEnginePictureGrid {
        try #require(NativeEnginePictureGrid(container: container, unit: unit, trackRate: track, streamRate: stream))
    }

    /// What the file says, and what is handed over, both in milliseconds.
    private func place(_ film: [Double], on grid: inout NativeEnginePictureGrid) -> [(file: Double, given: Double)] {
        film.map { time in
            let file = time.rounded()
            return (file, grid.place(CMTime(value: Int64(file), timescale: 1_000)).map { $0.seconds * 1_000 } ?? file)
        }
    }

    private func furthest(_ pictures: [(file: Double, given: Double)]) -> Double {
        pictures.map { abs($0.given - $0.file) }.max() ?? 0
    }

    /// The largest difference between a step and the film's true one.
    private func unevenness(_ pictures: some Collection<(file: Double, given: Double)>, step: Double) -> Double {
        zip(pictures, pictures.dropFirst()).map { abs($1.given - $0.given - step) }.max() ?? 0
    }

    // MARK: The rule

    @Test func twoHoursOf23976AreEvenAndNeverPartFromTheFile() throws {
        let film = (0..<172_627).map { Double($0) * Self.ntsc }
        for stated in [24_000.0 / 1_001, 1_000 / 41.708_333, 23.976, 23.98] {
            var grid = try grid(track: stated)
            let pictures = place(film, on: &grid)
            #expect(furthest(pictures) < 0.4995, "\(stated)")
            #expect(unevenness(pictures.dropFirst(48), step: Self.ntsc) < 0.003, "\(stated)")
            #expect(grid.newGrids == 0 && grid.leftAlone == 0 && grid.source == .track, "\(stated)")
            #expect(unevenness(film.map { ($0, $0.rounded()) }, step: Self.ntsc) > 0.7, "the file's own times are uneven")
        }
    }

    @Test func picturesMayComeInDecodeOrder() throws {
        let film = (0..<2_000).map { Double($0) * Self.ntsc }
        let decode = stride(from: 0, to: 2_000, by: 4).flatMap { [$0 + 3, $0, $0 + 1, $0 + 2] }
        var grid = try grid(track: 24_000.0 / 1_001)
        let given = place(decode.map { film[$0] }, on: &grid)
        let shown = zip(decode, given).sorted { $0.0 < $1.0 }.map(\.1)
        #expect(unevenness(shown.dropFirst(48), step: Self.ntsc) < 0.003)
        #expect(furthest(shown) < 0.4995 && grid.newGrids == 0)
    }

    @Test func aFilmThatChangesItsRateIsEvenAgainSoon() throws {
        let first = (0..<5_000).map { Double($0) * Self.ntsc }
        let film = first + (1...5_000).map { first[4_999] + Double($0) * 1_001 / 30 }
        var grid = try grid(track: 24_000.0 / 1_001)
        let pictures = place(film, on: &grid)
        #expect(furthest(pictures) < 0.4995)
        #expect(unevenness(pictures[48..<5_000], step: Self.ntsc) < 0.003)
        #expect(unevenness(pictures.dropFirst(5_200), step: 1_001.0 / 30) < 0.003)
        #expect((1...3).contains(grid.newGrids) && grid.source == .times)
        #expect(abs((grid.rate ?? 0) - 29.97) < 0.001)
    }

    @Test func aJumpInTheTimesStartsANewGridThere() throws {
        let film = (0..<2_000).map { Double($0) * Self.ntsc + ($0 >= 1_000 ? 5_013.7 : 0) }
        var grid = try grid(track: 24_000.0 / 1_001)
        let pictures = place(film, on: &grid)
        #expect(pictures[1_000].given == pictures[1_000].file, "the picture that doesn't fit keeps its time")
        #expect(grid.newGrids == 1 && grid.leftAlone == 0)
        #expect(furthest(pictures) < 0.4995)
        #expect(unevenness(pictures.dropFirst(1_048), step: Self.ntsc) < 0.003)
    }

    @Test func aWrongOrMissingStatedRateIsFoundFromTheTimes() throws {
        let cases: [(track: Double?, stream: Double?, step: Double, source: NativeEnginePictureGrid.Source)] = [
            (24, nil, 1_001.0 / 24, .times), (24, 24_000.0 / 1_001, 1_001.0 / 24, .stream),
            (24_000.0 / 1_001, nil, 40, .times), (nil, nil, 1_001.0 / 24, .times), (nil, nil, 1_001.0 / 60, .times),
        ]
        for wanted in cases {
            var grid = try grid(track: wanted.track, stream: wanted.stream)
            let pictures = place((0..<3_000).map { Double($0) * wanted.step }, on: &grid)
            #expect(unevenness(pictures.dropFirst(300), step: wanted.step) < 0.003, "\(wanted)")
            #expect(furthest(pictures) < 0.4995, "\(wanted)")
            #expect(grid.source == wanted.source && grid.newGrids <= 3, "\(wanted): \(grid.source) \(grid.newGrids)")
        }
    }

    /// Phone recordings, and films whose picture lengths alternate by design
    /// (soft telecine, repeated fields), whatever rate the file states.
    @Test func timesThatAreNoEvenGridAreLeftAlone() throws {
        let field = 1_001.0 / 60
        var alternating = [0.0], changing = [0.0]
        for i in 0..<3_000 {
            alternating.append(alternating[i] + field * (i.isMultiple(of: 2) ? 2 : 3))
            changing.append(changing[i] + [17.3, 33.9, 50.2, 21.7, 28.4][(i * i + i / 7) % 5])
        }
        for film in [alternating, changing] {
            var grid = try grid(track: 24_000.0 / 1_001)
            #expect(furthest(place(film, on: &grid)) == 0)
            #expect(grid.leftAlone > 2_900 && grid.source == .none && grid.rate == nil)
        }
    }

    @Test func onlyContainersInMillisecondsAreEvened() {
        func used(_ container: NativeMediaInput.Container, _ unit: Double) -> Bool {
            NativeEnginePictureGrid(container: container, unit: unit, trackRate: 23.976, streamRate: nil) != nil
        }
        #expect(used(.matroska, 0.001) && used(.flv, 0.001) && used(.asf, 0.001) && used(.realMedia, 0.001))
        #expect(!used(.matroska, 0.000_001), "microseconds need no help")
        #expect(!used(.matroska, 0.005), "a picture could move by 2.5 ms")
        #expect(!used(.isoBaseMedia, 1 / 24_000) && !used(.isoBaseMedia, 0.001) && !used(.mpegts, 1 / 90_000))
    }

    @Test func aPictureKeepsItsTimeOverAJumpThereAndBack() throws {
        let film = (0..<100_000).map { Double($0) * Self.ntsc }
        var grid = try grid(track: 24_000.0 / 1_001)
        let first = place(Array(film[0..<1_000]), on: &grid)
        _ = place(Array(film[90_000..<90_200]), on: &grid)
        let again = place(Array(film[500..<1_000]), on: &grid)
        #expect(zip(first[500...], again).allSatisfy { abs($0.given - $1.given) < 0.003 })
        #expect(grid.newGrids == 0)
    }

    // MARK: Where the times are used

    /// Until the grid has found its place, a picture handed over again gets a
    /// slightly different time. Both times once counted as two pictures, and
    /// Previous Frame stayed on one.
    @Test func everyFrameStepIsAnotherPictureWhileTheGridFindsItsPlace() throws {
        for first in [0, 1, 2, 495, 500, 503] {
            for paused in 5..<30 {
                var grid = try grid(track: 24_000.0 / 1_001), pictures = PlayerPictureTimes()
                var firstShown: Double?, clock: Double?, at = first + paused
                // Pictures from `start` on, as a film opened there or a jump hands them over.
                func handOver(from start: Int, to end: Int, target: Double) {
                    firstShown = nil
                    for n in start...end {
                        let file = CMTime(value: Int64((Double(n) * Self.ntsc).rounded()), timescale: 1_000)
                        let time = (grid.place(file) ?? file).seconds
                        guard file.seconds >= target - 0.001 else { continue }
                        pictures.record(time)
                        if firstShown == nil { firstShown = time }
                        if n == first + paused, clock == nil { clock = time }
                    }
                }
                handOver(from: first, to: at + 3, target: 0)
                for press in 0..<10 {
                    let direction: PlayerPictureTimes.Direction = press < 5 ? .backward : .forward
                    let now = try #require(clock)
                    let target = try #require(pictures.adjacent(direction, clock: now, firstVisible: firstShown.map { max($0, now) },
                                                                rate: 23.976, end: 7_200), "\(first) \(paused) \(at)")
                    at += press < 5 ? -1 : 1
                    try #require(abs(target * 1_000 - Double(at) * Self.ntsc) < 1.1, "\(first) \(paused): \(target) for picture \(at)")
                    clock = target
                    handOver(from: at / 24 * 24, to: at + 12, target: target)
                }
            }
        }
    }

    @Test func anEpisodesEndCutsBetweenTheSamePicturesAsBefore() throws {
        for last in 200..<400 {
            var grid = try grid(track: 24_000.0 / 1_001)
            let limit = NativeEnginePlayer.PresentationLimit()
            let end = (Double(last) * Self.ntsc).rounded()
            for (n, shown) in [(last - 1, true), (last, false)] {
                for i in 0..<n { _ = grid.place(CMTime(value: Int64((Double(i) * Self.ntsc).rounded()), timescale: 1_000)) }
                // The closest a file's time can come to the end from below.
                let file = CMTime(value: Int64(shown ? end - 1 : end), timescale: 1_000)
                limit.set(end / 1_000)
                let sample = try picture(at: grid.place(file) ?? file)
                #expect((limit.admitVideo(sample) && !NativeEngineSamples.isHidden(sample)) == shown, "\(last)")
            }
        }
    }

    private func picture(at time: CMTime) throws -> CMSampleBuffer {
        var buffer: CVPixelBuffer?, format: CMVideoFormatDescription?, sample: CMSampleBuffer?
        CVPixelBufferCreate(nil, 16, 16, kCVPixelFormatType_32BGRA, nil, &buffer)
        let pixels = try #require(buffer)
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixels, formatDescriptionOut: &format)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 41, timescale: 1_000), presentationTimeStamp: time,
                                        decodeTimeStamp: .invalid)
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixels, formatDescription: try #require(format),
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        return try #require(sample)
    }

    @Test func aDecodedPictureKeepsItsMarksWithItsNewTime() throws {
        var grid = try grid(track: 24_000.0 / 1_001)
        for n in 0..<100 { _ = grid.place(CMTime(value: Int64((Double(n) * Self.ntsc).rounded()), timescale: 1_000)) }
        let sample = try picture(at: CMTime(value: 4_213, timescale: 1_000))
        NativeEngineSamples.hide(sample)
        CMSetAttachment(sample, key: kCMSampleAttachmentKey_HDR10PlusPerFrameData, value: Data([1, 2, 3]) as CFData,
                        attachmentMode: kCMAttachmentMode_ShouldPropagate)
        let even = grid.place(sample)
        #expect(even !== sample)
        #expect(abs(CMSampleBufferGetPresentationTimeStamp(even).seconds * 1_000 - 101 * Self.ntsc) < 0.003)
        #expect(abs(CMSampleBufferGetDuration(even).seconds * 1_000 - Self.ntsc) < 0.001)
        #expect(NativeEngineSamples.isHidden(even))
        #expect(CMGetAttachment(even, key: kCMSampleAttachmentKey_HDR10PlusPerFrameData, attachmentModeOut: nil) as? Data == Data([1, 2, 3]))
        #expect(CMSampleBufferGetImageBuffer(even) === CMSampleBufferGetImageBuffer(sample))
    }

    /// Where a file decodes and shows a picture at the same time, the shown
    /// one may move a little earlier. The decode time then moves with it.
    @Test func aPictureIsNeverDecodedAfterItIsShown() throws {
        var grid = try grid(track: 24_000.0 / 1_001), format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_H264, width: 16, height: 16,
                                       extensions: nil, formatDescriptionOut: &format)
        let description = try #require(format)
        var packet = av_packet_alloc()
        defer { av_packet_free(&packet) }
        let film = try #require(packet)
        try #require(av_new_packet(film, 16) == 0)
        var movedEarlier = 0
        for n in 0..<200 {
            let file = Int64((Double(n) * Self.ntsc).rounded())
            (film.pointee.pts, film.pointee.dts, film.pointee.duration) = (file, file, 42)
            let sample = try NativeEngineSamples.compressedVideo(film, timeBase: AVRational(num: 1, den: 1_000),
                description: description, hiddenBefore: nil) { grid.place($0, duration: $1) }
            let shown = CMSampleBufferGetPresentationTimeStamp(sample), decoded = CMSampleBufferGetDecodeTimeStamp(sample)
            #expect(decoded <= shown, "\(n)")
            #expect(decoded <= CMTime(value: file, timescale: 1_000), "\(n): never later than the file says")
            if shown < CMTime(value: file, timescale: 1_000) { movedEarlier += 1 }
        }
        #expect(movedEarlier > 50)
    }

    // MARK: Real files

    /// The regression test for F25: the same film as MKV (handed on compressed,
    /// and decoded here) and as MP4, which has exact times.
    @Test func anMKVsPicturesAreHandedOverAsEvenlyAsTheMP4s() async throws {
        let exact = try await handedOver("picture-times-23976.mp4")
        #expect(exact.count == 144)
        for name in ["picture-times-23976.mkv", "picture-times-23976-vp9.mkv"] {
            let film = try await handedOver(name)
            #expect(film.count == exact.count, "\(name)")
            for (n, (mine, theirs)) in zip(film, exact).enumerated() {
                #expect(abs(mine.time - theirs.time) < 0.000_5, "\(name) \(n): \(mine.time) \(theirs.time)")
                #expect(mine.decode.map { $0 <= mine.time } ?? true, "\(name) \(n)")
                guard n > 48 else { continue }
                let step = mine.time - film[n - 1].time, wanted = theirs.time - exact[n - 1].time
                #expect(abs(step - wanted) < 0.000_003, "\(name) \(n): \(step * 1_000) ms, \(wanted * 1_000) ms")
                #expect(abs(mine.length - theirs.length) < 0.000_001, "\(name) \(n)")
            }
        }
        let film = try await handedOver("picture-times-23976.mkv")
        #expect(film.map(\.isKey) == exact.map(\.isKey))
    }

    /// Which pictures are shown after a jump is still decided on the file's
    /// times: with the evened ones the picture asked for could be left out.
    @Test func aJumpShowsTheSamePictureAsBefore() async throws {
        for n in 60..<75 {
            let file = (Double(n) * Self.ntsc).rounded() / 1_000
            // The evened time is what a frame step asks for.
            for target in [file, file + 0.000_9, Double(n) * Self.ntsc / 1_000] {
                let film = try await handedOver("picture-times-23976.mkv", from: target)
                let first = try #require(film.first { !$0.isHidden })
                #expect(abs(first.time - file) < 0.000_5, "\(n): \(first.time) for \(target)")
            }
        }
    }

    private struct Picture { let time: Double, decode: Double?, length: Double, isKey: Bool, isHidden: Bool }

    /// Every picture the pipeline queues for the renderer, in the order shown.
    private func handedOver(_ name: String, from start: Double = 0) async throws -> [Picture] {
        let (pipeline, _) = try await NativeEngineFixtures.pipeline(name)
        defer { pipeline.stop() }
        pipeline.setPlayhead(start)
        pipeline.start(at: start)
        var pictures: [Picture] = []
        let deadline = ContinuousClock.now + .seconds(20)
        while !pipeline.video.isDrained, ContinuousClock.now < deadline {
            guard let sample = pipeline.video.pop() else { try await Task.sleep(for: .milliseconds(5)); continue }
            pipeline.consumed()
            let entries = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
            let decode = CMSampleBufferGetDecodeTimeStamp(sample)
            pictures.append(Picture(time: CMSampleBufferGetPresentationTimeStamp(sample).seconds,
                                    decode: decode.isNumeric ? decode.seconds : nil,
                                    length: CMSampleBufferGetDuration(sample).seconds,
                                    isKey: entries?.first?[kCMSampleAttachmentKey_NotSync] as? Bool != true,
                                    isHidden: NativeEngineSamples.isHidden(sample)))
        }
        #expect(pipeline.video.isDrained)
        return pictures.sorted { $0.time < $1.time }
    }

    // MARK: Trace

    @Test func theTraceSaysWhichRateWasTakenAndWhereItCameFrom() throws {
        let report = NativeEnginePictureGridReport()
        var grid = try grid(track: 24)
        #expect(report.openingLine() == nil && report.counts() == nil)
        for n in 0..<40 { _ = grid.place(CMTime(value: Int64((Double(n) * Self.ntsc).rounded()), timescale: 1_000)); report.note(grid) }
        #expect(report.openingLine() == nil, "two seconds of film come first")
        for n in 40..<100 { _ = grid.place(CMTime(value: Int64((Double(n) * Self.ntsc).rounded()), timescale: 1_000)); report.note(grid) }
        #expect(report.openingLine() == "picture grid rate=23.976 from=times")
        #expect(report.openingLine() == nil, "once per film")
        #expect(report.counts() == "grids=2 alone=0")
        #expect(report.counts() == "grids=0 alone=0", "since the line before")

        let exact = NativeEnginePictureGridReport()
        exact.noteOff()
        #expect(exact.openingLine() == "picture grid off" && exact.openingLine() == nil && exact.counts() == nil)
    }

    @Test func theDisplaysRateIsReadOnceAndAMissedRefreshDoesNotChangeIt() {
        for rate in [90.0, 96, 100, 120] {
            var display = DisplayRate(), lines: [String] = [], time = 100.0
            for n in 0..<200 {
                time += (n == 7 || n == 15 ? 2 : 1) / rate
                if let line = display.note(time) { lines.append(line) }
            }
            #expect(lines == ["display \(Int(rate)) Hz"])
        }
    }
}
