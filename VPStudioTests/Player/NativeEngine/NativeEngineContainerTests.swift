import AVFoundation
import CoreMedia
import Foundation
import Testing
import UIKit
@testable import VPStudio

// KSPlayer parity for VPStudio Player: the containers, sources and seeking
// KSMEPlayer still covered. Fixtures come from
// tools/native-engine/make-container-fixtures.sh: silent audio, and flat grey
// pictures whose luma is 16 + 2 × frame number, so a test reads which picture
// is actually on screen.

enum ContainerFixtures {
    /// Opens a fixture the way the app does: container from the file name.
    static func open(_ name: String) async throws -> NativeMediaInput {
        let stream = StreamInfo.nativeLocal(try NativeEngineFixtures.url(name))
        return try await Task.detached { try NativeEngineSource.open(stream) }.value
    }

    static func url(_ path: String) throws -> URL {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("VPStudioTests/Fixtures/NativeMedia/\(path)")
        return try #require(FileManager.default.fileExists(atPath: url.path) ? url : nil)
    }

    /// Displayed-picture queries only answer for a layer that's on screen.
    @MainActor
    static func mount(_ layer: AVSampleBufferDisplayLayer) throws -> NativeEngineVideoView {
        let window = try VPSessionFixture.requireDisplayWindow()
        let view = NativeEngineVideoView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
        view.attach(layer)
        window.addSubview(view)
        view.layoutIfNeeded()
        return view
    }

    /// The frame number a fixture picture carries (luma at the centre).
    static func frameNumber(_ buffer: CVPixelBuffer) -> Double? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let luma: Double
        if CVPixelBufferIsPlanar(buffer) {
            guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
            let width = CVPixelBufferGetWidthOfPlane(buffer, 0), height = CVPixelBufferGetHeightOfPlane(buffer, 0)
            let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
            let format = CVPixelBufferGetPixelFormatType(buffer)
            let tenBit = format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                || format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
            if tenBit {
                let value = base.advanced(by: (height / 2) * row).assumingMemoryBound(to: UInt16.self)[width / 2]
                luma = Double(value >> 6) / 4
            } else {
                luma = Double(base.advanced(by: (height / 2) * row).assumingMemoryBound(to: UInt8.self)[width / 2])
            }
        } else {
            guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
            let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
            let pixel = base.advanced(by: (height / 2) * CVPixelBufferGetBytesPerRow(buffer) + (width / 2) * 4)
                .assumingMemoryBound(to: UInt8.self)
            // BGRA full range back to video-range luma.
            luma = 16 + Double(pixel[1]) * 219 / 255
        }
        return (luma - 16) / 2
    }

    /// The frame number of the first picture after a seek that differs from
    /// `before`. Compared by content: across a flush the renderer re-wraps the
    /// picture it keeps on screen in a new buffer, so a new buffer object
    /// isn't a new picture. Polled finely, so a picture shown only briefly
    /// on the way to the target is what this returns.
    @MainActor
    static func firstNewPicture(_ player: NativeEnginePlayer, after before: CVPixelBuffer?, within seconds: Double = 5) async -> Double? {
        let old = before.flatMap(frameNumber)
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while ProcessInfo.processInfo.systemUptime < deadline {
            if let frame = player.videoRenderer.displayedPixelBuffer().flatMap(frameNumber),
               old.map({ abs(frame - $0) >= 0.5 }) ?? true {
                return frame
            }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return nil
    }

    /// The picture a paused film rests on. The renderer shows the last picture that was due a moment after the clock
    /// stopped, later still on a busy Mac; noted too early, that picture would pass for the first one after a seek.
    /// The clock stands still here, so nothing the renderer holds beyond it can come in by waiting.
    @MainActor
    static func restingPicture(_ player: NativeEnginePlayer) async -> CVPixelBuffer? {
        var last = player.videoRenderer.displayedPixelBuffer(), same = 0
        for _ in 0..<100 where same < 10 {
            try? await Task.sleep(for: .milliseconds(20))
            let now = player.videoRenderer.displayedPixelBuffer()
            same = now.flatMap(frameNumber) == last.flatMap(frameNumber) ? same + 1 : 0
            last = now
        }
        if same < 10 { Issue.record("the paused picture never came to rest") }
        return last
    }

    /// Prints one evidence line per fixture: engine, startup to first visible picture, seek.
    static func record(_ line: String) { print("[vpstudio-player-parity] \(line)") }
}

// MARK: - Routing, reasons and unreachable protocols

@MainActor
@Suite("VPStudio Player containers: routing")
struct NativeEngineContainerRoutingTests {
    @Test(arguments: [
        ("Movie.2024.1080p.ts", NativeMediaInput.Container.mpegts), ("Movie.BluRay.m2ts", .mpegts), ("clip.MTS", .mpegts),
        ("Show.wmv", .asf), ("Show.asf", .asf), ("Clip.flv", .flv), ("DVD.vob", .mpegps), ("Movie.mpg", .mpegps),
        ("Anime.ogm", .ogg), ("Old.rmvb", .realMedia), ("Old.rm", .realMedia), ("master.m3u8", .hls),
        ("Movie.mkv", .matroska), ("Show.mp4", .isoBaseMedia), ("Movie.avi", .avi),
    ])
    func theProviderFileNameChoosesTheContainer(_ name: String, _ container: NativeMediaInput.Container) {
        let stream = Fixtures.stream(url: "https://cdn.example.com/dl/abc123", codec: .h264, fileName: name)
        #expect(NativeEngineSource.container(for: stream) == container)
    }

    @Test func contentProbingRecognisesOnlyFormatsVPStudioPlayerOwns() throws {
        let files: [(String, NativeMediaInput.Container)] = [
            ("NativeContainerTS.ts", .mpegts), ("NativeContainerM2TS.m2ts", .mpegts), ("NativeContainerWMV.wmv", .asf),
            ("NativeContainerFLV.flv", .flv), ("NativeContainerPS.mpg", .mpegps), ("NativeContainerRM.rm", .realMedia),
            ("NativeMediaSeekableAVC.mkv", .matroska), ("NativeMediaRange.mp4", .isoBaseMedia),
        ]
        for (file, expected) in files {
            let data = try Data(contentsOf: NativeEngineFixtures.url(file)).prefix(65_536)
            #expect(NativeEngineSource.container(probing: Array(data)) == expected, "\(file)")
        }
        // An FFmpeg concat script could name any URL; VPStudio Player never opens one.
        #expect(NativeEngineSource.container(probing: Array("ffconcat version 1.0\nfile 'https://example.com/a.ts'\n".utf8)) == nil)
        #expect(NativeEngineSource.container(probing: Array("#EXTM3U\n#EXT-X-VERSION:3\n".utf8)) == .hls)
    }

    @Test func anExtensionlessTransportStreamIsRecognisedFromItsBytes() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vp-sniff-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = folder.appendingPathComponent("download")
        try FileManager.default.copyItem(at: NativeEngineFixtures.url("NativeContainerM2TS.m2ts"), to: copy)
        let stream = StreamInfo.nativeLocal(copy)
        #expect(NativeEngineSource.container(for: stream) == nil)
        let input = try await Task.detached { try NativeEngineSource.open(stream) }.value
        #expect(input.container == .mpegts)
    }

    @Test func formatsKSPlayerUsedToOpenNowRouteToTheVPStudioPlayerEngine() {
        // `.ksPlayer` is the engine kind of VPStudio Player (`VPPlaybackSession`).
        let selector = PlayerEngineSelector()
        for name in ["Movie.ts", "Movie.m2ts", "Show.wmv", "Clip.flv", "Old.rmvb", "DVD.vob"] {
            let stream = Fixtures.stream(url: "https://cdn.example.com/dl/abc123", codec: .h264, fileName: name)
            let order = selector.engineOrder(for: stream, strategy: .compatibility)
            ContainerFixtures.record("route \(name) → \(order)")
            #expect(order.first == .ksPlayer, "\(name): \(order)")
        }
    }

    /// KSMEPlayer's concat and subfile protocols are only reachable through a
    /// URL with that scheme, and playback refuses every scheme but http(s)
    /// and file before any engine runs.
    @Test(arguments: ["concat:https://cdn.example.com/a.ts|https://cdn.example.com/b.ts",
                      "subfile,,start,0,end,100,,:https://cdn.example.com/movie.mkv",
                      "crypto+https://cdn.example.com/movie.ts", "hls+https://cdn.example.com/master.m3u8",
                      "data:video/mp2t;base64,AAAA"])
    func concatSubfileAndOtherFFmpegProtocolsAreNotPlayableURLs(_ address: String) throws {
        guard let url = URL(string: address) else { return }
        #expect(!PlayerStreamURLPolicy.isPlayable(url))
    }

    @Test func fallbackReasonsKeepTemporaryFailuresApartFromUnsupportedFormats() {
        typealias Reason = NativeEngineFallback.Reason
        #expect(NativeEngineFallback.classify(NativeEngineSource.Failure.unsupportedContainer) == .unsupportedFormat("container"))
        #expect(NativeEngineFallback.classify(NativeMediaInput.Failure.ffmpeg(-1_094_995_529)) == .unsupportedFormat("demux"))
        #expect(NativeEngineFallback.classify(NativeMediaInput.Failure.streamDelivery(.interrupted)).isTemporary)
        #expect(NativeEngineFallback.classify(NativeMediaHTTPRangeReader.Failure.timedOut).isTemporary)
        #expect(NativeEngineFallback.classify(NativeMediaHTTPRangeReader.Failure.linkUnavailable).isTemporary)
        #expect(!NativeEngineFallback.classify(NativeMediaHTTPRangeReader.Failure.blockedDestination).isTemporary)
        #expect(NativeEngineFallback.classify(NativeMediaInput.Failure.cancelled) == .cancelled)
        let stalled = NSError(domain: "VPStudio.NativeEngine", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "The stream stopped responding."])
        #expect(NativeEngineFallback.classify(stalled).isTemporary)
        let codec = NSError(domain: "VPStudio.NativeEngine", code: 1, userInfo: [NSLocalizedDescriptionKey: "unsupportedVideo(\"cavs\")"])
        #expect(NativeEngineFallback.classify(codec) == .unsupportedFormat("video codec"))
    }

    /// A dead or refusing link fails on VPStudio Player (so startup renews it);
    /// only a file it can't play goes to the next engine in the route.
    @Test func onlyAnUnplayableFileGoesToTheNextEngine() throws {
        func handsOver(_ error: Error) -> Bool { NativeEngineFallback.allowsHandOver(NativeEngineFallback.classify(error)) }
        #expect(!handsOver(NativeMediaInput.Failure.streamDelivery(.interrupted)))
        #expect(!handsOver(NativeMediaHTTPRangeReader.Failure.linkUnavailable))
        #expect(!handsOver(NativeMediaInput.Failure.cancelled))
        #expect(handsOver(NativeEngineSource.Failure.unsupportedContainer))
        #expect(handsOver(NativeMediaInput.Failure.ffmpeg(-1_094_995_529)))
        // A CDN read error minutes into a film (headset log: `read("read -1")`).
        func engine(_ message: String) -> NSError {
            NSError(domain: "VPStudio.NativeEngine", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
        #expect(NativeEngineFallback.classify(engine("read(\"read -1\")")) == .temporary("read"))
        #expect(NativeEngineFallback.classify(engine("read(\"ended early\")")) == .temporary("ended early"))
        #expect(!handsOver(engine("read(\"read -1\")")))
        NativeEngineFallback.removeAll()
        defer { NativeEngineFallback.removeAll() }
        let before = NativeEngineFallback.recordedCount
        let stream = Fixtures.stream(url: "https://cdn.example.com/dl/abc", codec: .h264, fileName: "Movie.ts")
        let kept = NativeEngineFallback.record(stream: stream, error: NativeMediaInput.Failure.streamDelivery(.interrupted))
        #expect(!kept.handedOver && NativeEngineFallback.deliveryFailed(since: before))
        let handed = NativeEngineFallback.record(stream: stream, error: NativeEngineSource.Failure.unsupportedContainer)
        #expect(handed.handedOver)
    }

    @Test func aFallbackEventNamesTheContainerButNeverTheURL() {
        NativeEngineFallback.removeAll()
        defer { NativeEngineFallback.removeAll() }
        let stream = Fixtures.stream(url: "https://cdn.example.com/dl/secret-token-123?sig=abc", codec: .h264, fileName: "Movie.ts")
        let event = NativeEngineFallback.record(stream: stream, error: NativeMediaInput.Failure.streamDelivery(.interrupted))
        #expect(event.container == "mpegts")
        #expect(event.reason.isTemporary)
        #expect(!"\(event)".contains("secret") && !"\(event)".contains("sig="))
        #expect(NativeEngineFallback.events == [event])
    }
}

// MARK: - Timeline map (pure)

@Suite("VPStudio Player timeline map")
struct NativeEngineTimelineTests {
    @Test func aContinuousFileStartsAtZero() {
        let map = NativeEngineTimeline(start: 601.4)
        #expect(!map.isDiscontinuous)
        #expect(abs(map.offset(raw: 610.4, byte: 9_000) + 601.4) < 1e-9)
        #expect(abs(map.raw(forPlayback: 9) - 610.4) < 1e-9)
    }

    /// Three 10 s recordings of 100 kB each: clocks at 100 s, then 95,443 s
    /// (a backward jump FFmpeg read as a wrap), then 5,000 s.
    private func joined() -> NativeEngineTimeline {
        let runs: [(start: Int64, raw: Double)] = [(0, 100), (100_000, 95_443), (200_000, 5_000)]
        var samples: [(byte: Int64, raw: Double)] = []
        for byte in stride(from: Int64(0), to: 300_000, by: 25_000) {
            let run = runs.last { $0.start <= byte }!
            samples.append((byte, run.raw + Double(byte - run.start) / 10_000))
        }
        return NativeEngineTimeline(samples: samples, start: 100, size: 300_000)
    }

    @Test func samplesFindBothJumpsAndPlaceEachRecordingAfterTheLast() throws {
        let map = joined()
        #expect(map.segments.count == 3)
        #expect(abs(try #require(map.byteRate) - 10_000) < 1)
        #expect(abs(map.segments[1].playback - 10) < 0.01 && abs(map.segments[2].playback - 20) < 0.01)
        #expect(abs(try #require(map.mappedDuration) - 30) < 0.01)
        // A packet just inside the second recording, before the sample that found it.
        #expect(map.segmentIndex(raw: 95_443.2, byte: 102_000) == 1)
        #expect(map.segmentIndex(raw: 109.9, byte: 99_000) == 0)
        #expect(abs(map.offset(raw: 5_003, byte: 230_000) + 4_980) < 0.01)
        let byte = try #require(map.byte(forPlayback: 25, size: 300_000))
        #expect(abs(Double(byte) - 250_000) < 10)
    }

    @Test func refiningMovesASampledBoundaryAndKeepsLaterRecordingsInStep() throws {
        var map = joined()
        // Read in order, the second recording really starts at byte 98,000, 0.2 s later than estimated.
        map.refine(byte: 98_000, raw: 95_443, playback: 10.2, previousStart: map.segments[0].byte)
        #expect(map.segments.count == 3)
        #expect(map.segments[1].byte == 98_000 && abs(map.segments[1].playback - 10.2) < 1e-9)
        #expect(abs(map.segments[2].playback - 20.2) < 0.01)
        // A jump the samples missed becomes its own segment.
        map.refine(byte: 150_000, raw: 70_000, playback: 15.4, previousStart: map.segments[1].byte)
        #expect(map.segments.count == 4 && map.segments[2].byte == 150_000)
    }
}

// MARK: - Container matrix (muted, silent fixtures)

struct ContainerCase: CustomStringConvertible, Sendable {
    let file: String
    let duration: Double
    let audio: Int
    let subtitles: Int
    /// Lossy pictures can round the frame number by one.
    let lossy: Bool
    var description: String { file }
}

@MainActor
@Suite("VPStudio Player containers", .serialized)
struct NativeEngineContainerPlaybackTests {
    @Test func parkedDiagnosticWindowsCannotReceivePlayerPictures() throws {
        let visible = try VPSessionFixture.requireDisplayWindow()
        let scene = try #require(visible.windowScene)
        let parked = UIWindow(windowScene: scene)
        parked.rootViewController = UIViewController()
        parked.frame = CGRect(x: -10_000, y: -10_000, width: 1, height: 1)
        parked.isHidden = false
        defer { parked.isHidden = true; parked.rootViewController = nil }
        parked.rootViewController?.view.layoutIfNeeded()
        #expect(VisibleTestWindow.preferred(in: [parked]) == nil)
        #expect(VisibleTestWindow.preferred(in: [parked, visible]) === visible)
        parked.isHidden = true
        parked.frame = visible.frame
        #expect(VisibleTestWindow.preferred(in: [parked]) == nil)
    }

    static let cases: [ContainerCase] = [
        .init(file: "NativeSeekVP8.ogv", duration: 12, audio: 0, subtitles: 0, lossy: true),
        .init(file: "NativeContainerTS.ts", duration: 20, audio: 2, subtitles: 1, lossy: false),
        .init(file: "NativeSeekM2TS.m2ts", duration: 12, audio: 0, subtitles: 1, lossy: false),
        .init(file: "NativeContainerWMV.wmv", duration: 12, audio: 1, subtitles: 0, lossy: true),
        .init(file: "NativeContainerFLV.flv", duration: 12, audio: 1, subtitles: 0, lossy: false),
        .init(file: "NativeContainerSorenson.flv", duration: 12, audio: 1, subtitles: 0, lossy: true),
        .init(file: "NativeContainerPS.mpg", duration: 12, audio: 1, subtitles: 0, lossy: true),
        .init(file: "NativeSeekRM.rm", duration: 12, audio: 0, subtitles: 0, lossy: true),
    ]

    @Test(arguments: cases)
    func opensPlaysFromZeroAndAPausedSeekShowsTheTargetPicture(_ c: ContainerCase) async throws {
        let player = NativeEnginePlayer(muted: true)
        let view = try ContainerFixtures.mount(player.displayLayer)
        defer { player.close(); view.removeFromSuperview() }
        let opened = ProcessInfo.processInfo.systemUptime
        await player.open(try await ContainerFixtures.open(c.file))
        #expect(await NativeEngineFixtures.wait(15) { player.state == .playing }, "\(c.file): \(player.diagnostics)")
        #expect(await NativeEngineFixtures.wait(5) { player.videoRenderer.displayedPixelBuffer() != nil }, "\(c.file): no picture")
        let firstPicture = ProcessInfo.processInfo.systemUptime - opened
        let info = try #require(player.info)
        // The clock starts at zero however the container's clock starts (the M2TS starts at 601 s).
        #expect(player.currentTime < 2, "\(c.file): \(player.currentTime)")
        #expect(abs((player.duration ?? 0) - c.duration) < 0.7, "\(c.file): duration \(player.duration ?? -1)")
        #expect(info.audioTracks.count == c.audio, "\(c.file): \(info.audioTracks)")
        #expect(info.subtitles.count == c.subtitles, "\(c.file): \(info.subtitles.map(\.codec))")
        let start = player.currentTime
        try await Task.sleep(for: .seconds(1))
        #expect(player.currentTime > start + 0.6, "\(c.file): \(player.diagnostics)")

        // Paused seek to between two pictures: the next picture is shown (as for Matroska).
        player.pause()
        let before = await ContainerFixtures.restingPicture(player)
        let frame = Int(c.duration * 0.55 * 5)
        let target = Double(frame) * 0.2 + 0.1
        let seekStarted = ProcessInfo.processInfo.systemUptime
        player.seek(to: target)
        let first = await ContainerFixtures.firstNewPicture(player, after: before)
        let seekTime = ProcessInfo.processInfo.systemUptime - seekStarted
        #expect(await NativeEngineFixtures.wait(10) { player.state == .paused }, "\(c.file): \(player.diagnostics)")
        let shown = try #require(first, "\(c.file): picture didn't change")
        let expected = Double(frame + 1)
        #expect(abs(shown - expected) <= (c.lossy ? 1.25 : 0.5), "\(c.file): showed frame \(shown), expected \(expected)")
        ContainerFixtures.record("\(c.file) engine=VPStudio Player (\(info.decodesVideo ? "decoded" : "system decoder")) "
            + "firstPicture=\(Int(firstPicture * 1_000))ms pausedSeek=\(Int(seekTime * 1_000))ms frame=\(shown)/\(expected)")
    }

    @Test func switchingTheTransportStreamsAudioTrackKeepsThePosition() async throws {
        let player = NativeEnginePlayer(muted: true)
        defer { player.close() }
        await player.open(try await ContainerFixtures.open("NativeContainerTS.ts"))
        #expect(await NativeEngineFixtures.wait(10) { player.state == .playing }, "\(player.diagnostics)")
        try await Task.sleep(for: .seconds(0.6))
        let before = player.currentTime
        let french = try #require(player.info?.audioTracks.first { $0.language == "fra" })
        #expect(french.codec == "mp2")
        player.selectAudioTrack(french.index)
        #expect(await NativeEngineFixtures.wait(10) { player.state == .playing }, "\(player.diagnostics)")
        #expect(player.info?.selectedAudio == french.index)
        #expect(abs(player.currentTime - before) < 0.6, "before \(before) after \(player.currentTime)")
    }

    @Test(arguments: [("NativeContainerTS.ts", "dvb_subtitle"), ("NativeContainerM2TS.m2ts", "hdmv_pgs_subtitle")])
    func bitmapCaptionsInTransportStreamsDecodeOnTheClock(_ file: String, _ codec: String) async throws {
        let input = try await ContainerFixtures.open(file)
        let pipeline = NativeEnginePipeline(input: input)
        defer { pipeline.stop() }
        let opened = try await Task.detached { try pipeline.open() }.value
        let track = try #require(opened.subtitles.first)
        #expect(track.codec == codec && track.isBitmap)
        pipeline.start(at: 0)
        #expect(await NativeEngineFixtures.wait(10) {
            _ = pipeline.video.pop(); _ = pipeline.audio.pop()
            return track.count > 0
        }, "no \(codec) cue was decoded")
        // The first caption in PGSTrackSwitch.mkv appears at 4 s (raw 5.8 s / 605.4 s in these files).
        let cue = try #require((0..<40).lazy.map { Double($0) * 0.25 }.compactMap { track.cues(at: $0).first }.first)
        #expect(cue.start > 3 && cue.start < 5, "cue at \(cue.start)")
        #expect(cue.image != nil)
    }
}

// MARK: - Discontinuous timestamps

@MainActor
@Suite("VPStudio Player discontinuous transport streams", .serialized)
struct NativeEngineDiscontinuityTests {
    /// Three 8 s recordings at 4 fps whose clocks start at 100 s, 0 s and 5,000 s.
    static let file = "NativeSeekDiscontinuous.ts"

    @Test func theJoinedRecordingIsOneContinuousClockOfTheRightLength() async throws {
        let input = try await ContainerFixtures.open(Self.file)
        let pipeline = NativeEnginePipeline(input: input)
        defer { pipeline.stop() }
        let opened = try await Task.detached { try pipeline.open() }.value
        // FFmpeg alone says 95,351 s.
        #expect(abs((opened.duration ?? 0) - 24) < 1.0, "duration \(opened.duration ?? -1)")
        #expect(pipeline.timeline?.segments.count == 3, "\(String(describing: pipeline.timeline))")
        pipeline.start(at: 0)
        var times: [Double] = []
        _ = await NativeEngineFixtures.wait(15) {
            while let sample = pipeline.video.pop() { times.append(CMSampleBufferGetPresentationTimeStamp(sample).seconds) }
            return pipeline.video.level.ended
        }
        #expect(times.count == 96, "\(times.count) pictures")
        let steps = zip(times.dropFirst(), times).map { $0 - $1 }
        #expect(steps.allSatisfy { abs($0 - 0.25) < 0.01 }, "steps \(steps.filter { abs($0 - 0.25) >= 0.01 })")
        #expect((times.first ?? 9) < 0.1)
    }

    @Test(arguments: [12.6, 21.1, 3.1, 17.85])
    func aSeekLandsOnThePictureOfTheRightRecording(_ target: Double) async throws {
        let player = NativeEnginePlayer(muted: true)
        let view = try ContainerFixtures.mount(player.displayLayer)
        defer { player.close(); view.removeFromSuperview() }
        await player.open(try await ContainerFixtures.open(Self.file), autoplay: false)
        #expect(await NativeEngineFixtures.wait(10) { player.state == .paused }, "\(player.diagnostics)")
        _ = await NativeEngineFixtures.wait(5) { player.videoRenderer.displayedPixelBuffer() != nil }
        let before = player.videoRenderer.displayedPixelBuffer()
        player.seek(to: target)
        let first = await ContainerFixtures.firstNewPicture(player, after: before)
        #expect(await NativeEngineFixtures.wait(10) { player.state == .paused }, "\(player.diagnostics)")
        let shown = try #require(first, "target \(target): picture didn't change")
        // Pictures sit at k × 0.25 s; the first at or after the target is shown.
        let expected = (target * 4).rounded(.up)
        #expect(abs(shown - expected) < 0.5, "target \(target): showed frame \(shown), expected \(expected)")
        ContainerFixtures.record("\(Self.file) seek \(target) → frame \(shown) (expected \(expected))")
    }

    /// A paused seek back shows only its target, and play then runs on from it
    /// (the renderer's clock only moves back to the target or on at play).
    @Test func aBackwardPausedSeekShowsOnlyItsTargetAndPlaysOnFromIt() async throws {
        let player = NativeEnginePlayer(muted: true)
        let view = try ContainerFixtures.mount(player.displayLayer)
        defer { player.close(); view.removeFromSuperview() }
        await player.open(try await ContainerFixtures.open(Self.file), autoplay: false)
        #expect(await NativeEngineFixtures.wait(10) { player.state == .paused }, "\(player.diagnostics)")
        _ = await NativeEngineFixtures.wait(5) { player.videoRenderer.displayedPixelBuffer() != nil }
        player.seek(to: 21.1)
        let forward = await ContainerFixtures.firstNewPicture(player, after: player.videoRenderer.displayedPixelBuffer())
        #expect(forward == 85, "forward seek showed \(forward ?? -1)")
        #expect(await NativeEngineFixtures.wait(10) { player.state == .paused }, "\(player.diagnostics)")
        try await Task.sleep(for: .milliseconds(300))
        player.seek(to: 3.1)
        let back = await ContainerFixtures.firstNewPicture(player, after: player.videoRenderer.displayedPixelBuffer())
        #expect(back == 13, "backward seek showed \(back ?? -1)")
        #expect(await NativeEngineFixtures.wait(10) { player.state == .paused }, "\(player.diagnostics)")
        try await Task.sleep(for: .milliseconds(300))
        let held = player.videoRenderer.displayedPixelBuffer().flatMap(ContainerFixtures.frameNumber)
        #expect(held == 13 && abs(player.currentTime - 3.1) < 0.01, "paused at \(player.currentTime) showing \(held ?? -1)")
        player.play()
        try await Task.sleep(for: .seconds(1))
        let playing = player.videoRenderer.displayedPixelBuffer().flatMap(ContainerFixtures.frameNumber) ?? -1
        #expect(player.state == .playing && player.currentTime > 3.5 && player.currentTime < 4.6, "\(player.diagnostics)")
        #expect(playing > 13 && playing < 20, "playing from 3.1 s shows frame \(playing)")
        ContainerFixtures.record("\(Self.file) seek 21.1 → \(forward ?? -1), back to 3.1 → \(back ?? -1), playing → \(playing) at \(player.currentTime)")
    }

    @Test func aDiscontinuousSeekIsByByteAndChecksItsKeyframe() async throws {
        let input = try await ContainerFixtures.open(Self.file)
        let pipeline = NativeEnginePipeline(input: input)
        defer { pipeline.stop() }
        _ = try await Task.detached { try pipeline.open() }.value
        pipeline.start(at: 0)
        _ = await NativeEngineFixtures.wait(5) { pipeline.video.level.count > 0 }
        pipeline.seek(to: 18.3)
        #expect(await NativeEngineFixtures.wait(10) { pipeline.video.level.count > 0 })
        var first: Double?
        while let sample = pipeline.video.pop() {
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
            if attachments?.first?[kCMSampleAttachmentKey_DoNotDisplay] as? Bool == true { continue }
            first = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            break
        }
        let shown = try #require(first)
        #expect(shown >= 18.3 - 0.001 && shown < 18.3 + 0.26, "first shown \(shown)")
        #expect(pipeline.lastSeekPasses >= 1 && pipeline.lastSeekPasses <= 8)
    }
}

// MARK: - HLS through VPStudio's readers

@MainActor
@Suite("VPStudio Player HLS", .serialized)
struct NativeEngineHLSTests {
    private func fixtureResources() throws -> [String: Data] {
        let folder = try ContainerFixtures.url("NativeSeekHLS")
        var resources: [String: Data] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            resources["/hls/\(name)"] = try Data(contentsOf: folder.appendingPathComponent(name))
        }
        return resources
    }

    private func serve(_ extra: [String: String] = [:]) throws -> (NativeMediaMultiFixtureServer, URL) {
        var resources = try fixtureResources()
        for (path, text) in extra { resources[path] = Data(text.utf8) }
        let server = try NativeMediaMultiFixtureServer(resources: resources)
        return (server, try server.start())
    }

    /// The configured-server trust lets the loopback fixture origin play;
    /// children only keep it when they share that exact origin.
    private func stream(_ url: URL, name: String = "playlist.m3u8") -> StreamInfo {
        Fixtures.stream(url: url.absoluteString, codec: .h264, fileName: name).markingTrustedConfiguredServerURL()
    }

    private func openInput(_ stream: StreamInfo) async throws -> NativeMediaInput {
        try await Task.detached { try NativeEngineSource.open(stream) }.value
    }

    private func playAndSeek(_ input: NativeMediaInput, label: String) async throws {
        let player = NativeEnginePlayer(muted: true)
        let view = try ContainerFixtures.mount(player.displayLayer)
        defer { player.close(); view.removeFromSuperview() }
        let opened = ProcessInfo.processInfo.systemUptime
        await player.open(input)
        #expect(await NativeEngineFixtures.wait(15) { player.state == .playing }, "\(label): \(player.diagnostics)")
        #expect(await NativeEngineFixtures.wait(5) { player.videoRenderer.displayedPixelBuffer() != nil }, "\(label): no picture")
        let firstPicture = ProcessInfo.processInfo.systemUptime - opened
        #expect(player.currentTime < 2, "\(label): clock \(player.currentTime)")
        #expect(abs((player.duration ?? 0) - 12) < 0.7, "\(label): duration \(player.duration ?? -1)")
        player.pause()
        let before = await ContainerFixtures.restingPicture(player)
        // 9.3 s: inside the third 4 s segment, after its first keyframe (8 s) and before the next (10 s).
        player.seek(to: 9.3)
        let first = await ContainerFixtures.firstNewPicture(player, after: before)
        #expect(await NativeEngineFixtures.wait(10) { player.state == .paused }, "\(label): \(player.diagnostics)")
        let shown = try #require(first, "\(label): picture didn't change")
        #expect(abs(shown - 47) < 0.5, "\(label): showed frame \(shown), expected 47")
        ContainerFixtures.record("HLS \(label) engine=VPStudio Player firstPicture=\(Int(firstPicture * 1_000))ms frame=\(shown)/47")
    }

    @Test func aTransportStreamPlaylistPlaysAndSeeksOntoTheTargetPicture() async throws {
        let (server, origin) = try serve()
        defer { server.stop() }
        let input = try await openInput(stream(origin.appendingPathComponent("hls/seekPlain.m3u8")))
        try await playAndSeek(input, label: "plain")
        let requests = server.receivedRequests
        // Every fetch was VPStudio's range reader, never FFmpeg's HTTP client.
        #expect(!requests.isEmpty && requests.allSatisfy { $0.lowercased().contains("\r\nrange: bytes=") }, "\(requests)")
        #expect(!requests.contains { $0.contains("Lavf") })
        #expect(Set(server.requestedPaths).isSubset(of: ["/hls/seekPlain.m3u8", "/hls/seekPlain0.ts", "/hls/seekPlain1.ts", "/hls/seekPlain2.ts"]))
        #expect(input.hlsRefusals.isEmpty)
    }

    @Test func anAES128PlaylistIsDecryptedByVPStudio() async throws {
        let (server, origin) = try serve()
        defer { server.stop() }
        let input = try await openInput(stream(origin.appendingPathComponent("hls/seekEnc.m3u8")))
        try await playAndSeek(input, label: "aes-128")
        #expect(server.requestedPaths.contains("/hls/seekEnc.key"))
        #expect(server.receivedRequests.allSatisfy { !$0.contains("Lavf") })
    }

    /// Needs the mov fMP4 seek patch in tools/native-engine/build-ffmpeg-lgpl.sh
    /// (FFmpeg 380a518c): unpatched 6.1.7 showed frame 23 here.
    @Test func anFMP4PlaylistPlays() async throws {
        let (server, origin) = try serve()
        defer { server.stop() }
        try await playAndSeek(try await openInput(stream(origin.appendingPathComponent("hls/seekFrag.m3u8"))), label: "fmp4")
        #expect(server.requestedPaths.contains("/hls/seekInit.mp4"))
    }

    @Test func discontinuityResetsDoNotRewindThePlaylistClock() async throws {
        let url = try ContainerFixtures.url("NativeSeekHLS/seekReset.m3u8")
        let pipeline = NativeEnginePipeline(input: try await openInput(.nativeLocal(url)))
        defer { pipeline.stop() }
        _ = try await Task.detached { try pipeline.open() }.value
        pipeline.start(at: 0)
        // Drain as we go: the decode queue holds at most 30 pictures.
        var times: [Double] = []
        let drained = await NativeEngineFixtures.wait(10) {
            while let sample = pipeline.video.pop() { times.append(CMSampleBufferGetPresentationTimeStamp(sample).seconds) }
            return pipeline.video.isDrained
        }
        try #require(drained)
        #expect(times.count == 60)
        #expect(times.enumerated().allSatisfy { abs($0.element - Double($0.offset) / 5) < 0.01 },
                "boundary timestamps: \(times.enumerated().filter { $0.offset % 20 == 0 })")
    }

    @Test func aMasterPlaylistFollowsItsVariantAndAnExtensionlessLinkIsSniffed() async throws {
        let master = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=200000,RESOLUTION=320x180\nseekPlain.m3u8\n"
        let (server, origin) = try serve(["/hls/master": master])
        defer { server.stop() }
        // No extension on the link or the provider name: the body says it's a playlist.
        try await playAndSeek(try await openInput(stream(origin.appendingPathComponent("hls/master"), name: "stream")), label: "master")
        #expect(server.requestedPaths.contains("/hls/seekPlain.m3u8"))
    }

    @Test func aLocalPlaylistPlays() async throws {
        let url = try ContainerFixtures.url("NativeSeekHLS/seekPlain.m3u8")
        try await playAndSeek(try await openInput(.nativeLocal(url)), label: "local")
    }

    /// SSRF: a playlist on a trusted origin must not reach loopback on another
    /// port, the LAN, a cloud metadata address or a local file.
    @Test func entriesPointingAtPrivateOrLoopbackAddressesAreRefused() async throws {
        let bystander = try NativeMediaMultiFixtureServer(resources: ["/seg.ts": try Data(contentsOf: ContainerFixtures.url("NativeSeekHLS/seekPlain0.ts")),
                                                                       "/k": Data("0123456789abcdef".utf8)])
        let other = try bystander.start()
        defer { bystander.stop() }
        func playlist(_ segment: String, key: String? = nil) -> String {
            "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:4\n#EXT-X-PLAYLIST-TYPE:VOD\n"
                + (key.map { "#EXT-X-KEY:METHOD=AES-128,URI=\"\($0)\",IV=0x000102030405060708090a0b0c0d0e0f\n" } ?? "")
                + "#EXTINF:4.0,\n\(segment)\n#EXT-X-ENDLIST\n"
        }
        let cases: [(String, String)] = [
            ("/loopback.m3u8", playlist("\(other.absoluteString)/seg.ts")),
            ("/localhost.m3u8", playlist("http://localhost:\(bystander.port)/seg.ts")),
            ("/lan.m3u8", playlist("http://192.168.1.20/seg.ts")),
            ("/metadata.m3u8", playlist("http://169.254.169.254/latest/meta-data/seg.ts")),
            ("/file.m3u8", playlist("file:///etc/hosts")),
            ("/key.m3u8", playlist("/hls/seekPlain0.ts", key: "\(other.absoluteString)/k")),
            ("/variant.m3u8", "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\n\(other.absoluteString)/v.m3u8\n"),
        ]
        let (server, origin) = try serve(Dictionary(uniqueKeysWithValues: cases))
        defer { server.stop() }
        for (path, _) in cases {
            let entry = stream(origin.appendingPathComponent(String(path.dropFirst())))
            let result = await Task.detached { Result { try NativeEngineSource.open(entry) } }.value
            switch result {
            case .success(let input):
                // An input may still open (FFmpeg skips a segment it can't read); it must
                // have refused the entry and must not produce a picture from it.
                #expect(!input.hlsRefusals.isEmpty || path == "/key.m3u8", "\(path) opened without a refusal")
                if path == "/key.m3u8" {
                    #expect(input.hlsRefusals.contains(.destination), "\(path): \(input.hlsRefusals)")
                }
            case .failure:
                break
            }
        }
        #expect(bystander.receivedRequests.isEmpty, "a refused destination was contacted: \(bystander.requestedPaths)")
    }

    @Test func aLocalPlaylistCannotReachOutsideItsFolder() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vp-hls-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let outside = try ContainerFixtures.url("NativeSeekHLS/seekPlain0.ts").path
        let text = "#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXTINF:4.0,\n\(outside)\n#EXT-X-ENDLIST\n"
        let playlist = folder.appendingPathComponent("escape.m3u8")
        try Data(text.utf8).write(to: playlist)
        let result = await Task.detached { Result { try NativeEngineSource.open(.nativeLocal(playlist)) } }.value
        if case .success(let input) = result {
            #expect(input.hlsRefusals.contains(.outsidePlaylistFolder), "\(input.hlsRefusals)")
        }
    }
}

// MARK: - Buffered ahead and no silent fallback

@MainActor
@Suite("VPStudio Player buffer and fallback", .serialized)
struct NativeEngineBufferAndFallbackTests {
    @Test func theBufferedEdgeRunsAheadOfTheClockAndRestartsAtASeek() async throws {
        let player = NativeEnginePlayer(muted: true)
        defer { player.close() }
        // Short read-ahead limits so the buffer is measurably partial in a 20 s file.
        await player.open(try await ContainerFixtures.open("NativeContainerTS.ts"),
                          limits: .init(videoBytes: 64 * 1_024, audioSeconds: 4, hardBytes: 4 * 1_024 * 1_024))
        #expect(await NativeEngineFixtures.wait(10) { player.state == .playing }, "\(player.diagnostics)")
        #expect(await NativeEngineFixtures.wait(5) { player.bufferedTime > player.currentTime + 1.5 },
                "buffered \(player.bufferedTime) at \(player.currentTime)")
        #expect(player.bufferedTime < 19.5, "the whole file can't be read ahead with these limits: \(player.bufferedTime)")
        player.seek(to: 12)
        #expect(player.bufferedTime >= 12)
        #expect(await NativeEngineFixtures.wait(10) { player.state == .playing && player.bufferedTime > 13.5 },
                "buffered \(player.bufferedTime) at \(player.currentTime)")
    }

    /// Through VPStudio Player's session, as PlayerView runs it: each format
    /// opens, no fallback event is recorded, and the buffer bar
    /// (`bufferedTime`) is ahead of the clock.
    @Test(arguments: ["NativeContainerTS.ts", "NativeSeekM2TS.m2ts", "NativeContainerWMV.wmv", "NativeContainerFLV.flv",
                      "NativeSeekDiscontinuous.ts", "NativeContainerPS.mpg", "NativeSeekRM.rm", "NativeSeekHLS/seekPlain.m3u8"])
    func theSessionOpensEachFormatWithoutFallingBack(_ file: String) async throws {
        NativeEngineFallback.removeAll()
        defer { NativeEngineFallback.removeAll() }
        let session = VPPlaybackSession(muted: true)
        defer { session.shutdown() }
        session.prepare(.init(stream: .nativeLocal(try ContainerFixtures.url(file))))
        #expect(await NativeEngineFixtures.wait(15) { session.isReadyToPlay || session.decoderState == .error })
        #expect(session.isReadyToPlay, "\(file): \(session.state)")
        #expect(NativeEngineFallback.events.isEmpty, "\(file): \(NativeEngineFallback.events)")
        session.play()
        #expect(await NativeEngineFixtures.wait(5) { session.bufferedTime > session.currentTime + 0.5 },
                "\(file): buffered \(session.bufferedTime) at \(session.currentTime)")
    }

    /// Eight seconds between key pictures (0, 8, 16) in 24 s of film. A place in
    /// the last group has no key picture after it, only one before it.
    @Test(arguments: ["NativeSeekLongGroups.ts", "NativeSeekLongGroups.m2ts"],
          [4.1, 12.1, 15.9, 16.5, 20.1, 23.5])
    func aSeekIntoALongGroupOfPicturesShowsItsTarget(_ file: String, target: Double) async throws {
        let pipeline = NativeEnginePipeline(input: try await ContainerFixtures.open(file))
        defer { pipeline.stop() }
        _ = try await Task.detached { try pipeline.open() }.value
        pipeline.start(at: 0)
        try #require(await NativeEngineFixtures.wait(5) { pipeline.video.level.count > 0 })
        pipeline.seek(to: target)
        #expect(await NativeEngineFixtures.wait(10) { pipeline.video.level.count > 0 || pipeline.video.level.ended })
        let sample = try #require(pipeline.video.pop(), "\(file): no picture at \(target)")
        let shown = CMSampleBufferGetPresentationTimeStamp(sample).seconds
        #expect(shown >= target - 0.001 && shown < target + 0.21, "\(file): asked for \(target), first picture \(shown)")
    }

    @Test func anUnopenableFileIsRecordedAsAnUnsupportedFormatFallback() async throws {
        NativeEngineFallback.removeAll()
        defer { NativeEngineFallback.removeAll() }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vp-fallback-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("noise.ts")
        try Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: file)
        let session = VPPlaybackSession(muted: true)
        var error: Error?
        session.onFinish = { error = $0 }
        defer { session.shutdown() }
        session.prepare(.init(stream: .nativeLocal(file)))
        #expect(await NativeEngineFixtures.wait(15) { error != nil })
        let event = try #require(NativeEngineFallback.events.last)
        #expect(event.container == "mpegts")
        #expect(!event.reason.isTemporary, "\(event.reason)")
    }

    @Test func theSessionOffersWhatTheWindowReadsFromTheAdapterToday() async throws {
        let session = VPPlaybackSession(muted: true)
        let window = try VPSessionFixture.requireDisplayWindow()
        session.view.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        window.addSubview(session.view)
        defer { session.close(); session.view.removeFromSuperview() }
        session.prepare(.init(stream: .nativeLocal(try ContainerFixtures.url("NativeContainerTS.ts")), autoplay: true))
        #expect(await NativeEngineFixtures.wait(10) { session.state == .playing }, "\(session.state)")
        #expect(await NativeEngineFixtures.wait(5) { session.hasDisplayedPicture })
        #expect(session.naturalSize == CGSize(width: 320, height: 180))
        #expect(session.containerStereo == nil && session.isSeekable && session.supportsAudioTiming)
        #expect(session.renderedVideoFrameTime != nil)
        let generation = session.renderedVideoFrameGeneration
        _ = session.pollNewDisplayedFrame()
        // Wait for a different picture, not a deadline at which the video
        // renderer may have wrapped the same IOSurface a second time.
        try #require(await NativeEngineFixtures.wait(5) { session.renderedVideoFrameGeneration != generation })
        #expect(session.pollNewDisplayedFrame())
        #expect(session.audioTracks.first?.languageCode == "eng")
        #expect(session.subtitles.tracks.count == 1)
    }

    /// A connection that stops well before the file's stated length is a
    /// delivery failure for PlayerView's reconnect, not the end of the film.
    @Test func aNetworkFileThatEndsEarlyFailsInsteadOfFinishing() async throws {
        let data = try Data(contentsOf: NativeEngineFixtures.url("PGSTrackSwitch.mkv"))
        let origin = try NativeMediaRangeFixtureServer(media: Data(data.prefix(data.count * 2 / 5)))
        defer { origin.stop() }
        let address = try origin.start()
        let stream = Fixtures.stream(url: address.absoluteString, codec: .h264, fileName: "Movie.mkv")
            .markingTrustedConfiguredServerURL()
        let player = NativeEnginePlayer(muted: true)
        defer { player.close() }
        await player.open(try await Task.detached { try NativeEngineSource.open(stream) }.value)
        #expect(await NativeEngineFixtures.wait(10) { player.state == .playing }, "\(player.diagnostics)")
        #expect((player.duration ?? 0) > 50)
        player.setRate(4)
        let settled = await NativeEngineFixtures.wait(30) {
            if case .failed = player.state { return true }
            return player.state == .ended
        }
        #expect(settled, "\(player.diagnostics)")
        guard case .failed(let message) = player.state else {
            Issue.record("a cut-off stream reported \(player.state) at \(player.currentTime)")
            return
        }
        #expect(message.hasPrefix("read("), "\(message)")
        #expect(NativeEngineFallback.classify(NSError(domain: "VPStudio.NativeEngine", code: 1,
            userInfo: [NSLocalizedDescriptionKey: message])).isTemporary)
    }

    @Test func theSessionReportsItsBufferedEdge() async throws {
        let session = VPPlaybackSession(muted: true)
        defer { session.close() }
        var reported: [TimeInterval] = []
        session.onBufferChanged = { reported.append($0) }
        session.prepare(.init(stream: .nativeLocal(try ContainerFixtures.url("NativeContainerTS.ts")), autoplay: true))
        #expect(await NativeEngineFixtures.wait(10) { session.state == .playing }, "\(session.state)")
        #expect(await NativeEngineFixtures.wait(5) { session.bufferedTime > session.currentTime + 1 })
        #expect(!reported.isEmpty && reported.last! > 1)
    }
}
