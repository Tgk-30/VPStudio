import CoreGraphics
import Foundation
import Testing
@testable import VPStudio

/// A skip behind the network with a subtitle line on: the picture must not wait for the lines before it, and those
/// lines must still be found. Uses nothing that builds before the repair lack, so it can be run on them as a control.
@Suite("A skip shows its picture before it looks for lines", .serialized, .timeLimit(.minutes(2)))
struct NativeSubtitlePictureFirstTests {
    enum Film: String, CaseIterable, Sendable {
        /// Five signs that begin together at 1 s and stay; text at 3 s; picture lines at 19 s (PGS) and 4 s (DVB); an MP4's text at 14 s.
        case signs = "NativeMediaLongSigns.mkv", text = "NativeMediaLateCaption.mkv", pictures = "PGSTrackSwitch.mkv"
        case tabled = "NativeLocalChapteredCaption.mp4", transport = "movie.ts", playlist = "seek.m3u8"
        /// Lines are up here that began before the key picture it is shown from.
        var target: Double {
            switch self {
            case .signs: 94
            case .text: 9
            case .pictures: 24
            case .tabled: 20
            case .transport, .playlist: 12
            }
        }
        var isLoose: Bool { self == .transport || self == .playlist }
    }

    static func server(_ film: Film) throws -> NativeMediaMultiFixtureServer {
        var resources: [String: Data] = [:]
        if !film.isLoose {
            resources["/\(film.rawValue)"] = try Data(contentsOf: ContainerFixtures.url(film.rawValue))
        } else {
            resources["/seek.m3u8"] = try Data(contentsOf: ContainerFixtures.url("NativeSeekLoose/seek.m3u8"))
            var whole = Data()
            for index in 0..<12 {
                let part = try Data(contentsOf: ContainerFixtures.url("NativeSeekLoose/part\(index).ts"))
                resources["/part\(index).ts"] = part
                whole.append(part)
            }
            resources["/movie.ts"] = whole
        }
        return try NativeMediaMultiFixtureServer(resources: resources)
    }

    static func open(_ film: Film, _ server: NativeMediaMultiFixtureServer) async throws
        -> (NativeEnginePipeline, NativeEnginePipeline.Opened) {
        let url = server.port == 0 ? try server.start() : URL(string: "http://127.0.0.1:\(server.port)")!
        let stream = Fixtures.stream(url: url.appendingPathComponent(film.rawValue).absoluteString, codec: .h264, fileName: film.rawValue)
            .markingTrustedConfiguredServerURL()
        let input = try await Task.detached { try NativeEngineSource.open(stream, networkChunkBytes: 4_096) }.value
        let pipeline = NativeEnginePipeline(input: input, limits: .network)
        return (pipeline, try await Task.detached { try pipeline.open() }.value)
    }

    /// Requests made from a skip until its picture is there.
    private static func requestsToPicture(_ film: Film, lines: Bool) async throws -> Int {
        let server = try server(film)
        defer { server.stop() }
        let (pipeline, opened) = try await open(film, server)
        defer { pipeline.stop() }
        try #require(!opened.subtitles.isEmpty)
        pipeline.setSubtitlesShown(lines)
        // Every answer takes a while, so the count is of what the picture waited for.
        server.setResponseDelay(0.02)
        let before = server.timedRanges.count
        pipeline.start(at: film.target)
        pipeline.setPlayhead(film.target)
        var count = 0
        let arrived = await NativeEngineFixtures.wait(30) {
            guard (pipeline.videoBufferedUntil ?? 0) >= film.target else { return false }
            count = server.timedRanges.count - before
            return true
        }
        try #require(arrived)
        return count
    }

    /// The two whose ten seconds before the target span many small ranges.
    @Test(arguments: [Film.text, .transport])
    func aLineOnScreenCostsTheSkipsPictureNothing(film: Film) async throws {
        let without = try await Self.requestsToPicture(film, lines: false)
        let with = try await Self.requestsToPicture(film, lines: true)
        print("[picture first] \(film) requests without=\(without) with=\(with)")
        // The side reader may put in one request of its own; ten seconds of film would be many.
        #expect(with <= without + 2)
    }

    /// The same lines a local file shows at once, by the reading that has always been right.
    @Test(arguments: Film.allCases)
    func theLinesUpAtTheTargetAreAllFoundOnce(film: Film) async throws {
        let server = try Self.server(film)
        defer { server.stop() }
        let local = try await ContainerFixtures.open(film.isLoose ? "NativeSeekLoose/seek.m3u8" : film.rawValue)
        let reference = NativeEnginePipeline(input: local)
        let expected = try await Task.detached { try reference.open() }.value
        defer { reference.stop() }
        reference.start(at: film.target)
        try #require(await NativeEngineFixtures.wait(10) { (reference.videoBufferedUntil ?? 0) >= film.target + 1 })
        let wanted = try #require(expected.subtitles.first).cues(at: film.target).map(Self.look)
        try #require(!wanted.isEmpty, "a test without a line proves nothing")

        let (pipeline, opened) = try await Self.open(film, server)
        defer { pipeline.stop() }
        let track = try #require(opened.subtitles.first)
        // Paused at the target: the clock doesn't move, and the lines come all the same.
        pipeline.start(at: film.target)
        pipeline.setPlayhead(film.target)
        _ = await NativeEngineFixtures.wait(20) { track.cues(at: film.target).count >= wanted.count }
        try await Task.sleep(for: .milliseconds(300))
        #expect(track.cues(at: film.target).map(Self.look) == wanted)
    }

    /// What a viewer sees of a line. Two containers can round its time differently.
    private static func look(_ cue: NativeEngineCue) -> String { "\(cue.text ?? "picture") \(cue.frame ?? .zero)" }

    /// PGS: up from 19 s, emptied at 29 s, the next from 31 s. Every line of this film is made of two pictures.
    @Test func aLineThatIsOverIsNotBroughtBack() async throws {
        let server = try Self.server(.pictures)
        defer { server.stop() }
        let (pipeline, opened) = try await Self.open(.pictures, server)
        defer { pipeline.stop() }
        let track = try #require(opened.subtitles.first)
        pipeline.start(at: 30)
        pipeline.setPlayhead(30)
        _ = await NativeEngineFixtures.wait(10) { (pipeline.bufferedUntil ?? 0) >= 33 }
        try await Task.sleep(for: .milliseconds(500))
        #expect(track.cues(at: 30).isEmpty)
        let next = track.cues(at: 32)
        #expect(next.count == 2 && next.allSatisfy { abs($0.start - 31) < 0.01 }, "\(next)")
    }

    // MARK: Lines that arrive after what follows them

    private func track(bitmap: Bool) -> NativeEngineSubtitleTrack {
        NativeEngineSubtitleTrack(index: 2, codec: bitmap ? "hdmv_pgs_subtitle" : "subrip", language: nil, title: nil,
                                  isBitmap: bitmap, isDefault: false, isForced: false)
    }

    private func cue(_ start: Double, _ end: Double, _ text: String?) -> NativeEngineCue {
        NativeEngineCue(start: start, end: end, text: text, image: nil,
                        frame: text == nil ? CGRect(x: 0, y: 0, width: 10, height: 10) : nil, canvas: nil)
    }

    @Test func aPictureLineFoundLateStillEndsWhereItsScreenWasEmptied() {
        let track = track(bitmap: true)
        track.clear(at: 35)
        track.add(cue(30, .infinity, nil))
        #expect(track.cues(at: 34).count == 1)
        #expect(track.cues(at: 36).isEmpty, "it would stay up for the rest of the film")
    }

    @Test func anUnendedLineFoundLateStopsAtTheOneAlreadyRead() {
        let track = track(bitmap: false)
        track.add(cue(20, 30, "next"))
        track.add(cue(10, .infinity, "late"))
        #expect(track.cues(at: 15).compactMap(\.text) == ["late"])
        #expect(track.cues(at: 25).compactMap(\.text) == ["next"])
    }
}
