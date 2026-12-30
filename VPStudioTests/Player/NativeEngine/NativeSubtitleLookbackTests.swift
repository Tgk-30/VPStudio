import Foundation
import Testing
@testable import VPStudio

/// The reader that finds a skip's earlier lines, and the pieces the film itself is read in.
@Suite("Looking behind a skip for its lines", .serialized, .timeLimit(.minutes(2)))
struct NativeSubtitleLookbackTests {
    typealias First = NativeSubtitlePictureFirstTests

    @Test(arguments: First.Film.allCases)
    func theFilmsOwnReaderNeverReadsBackForLines(film: First.Film) async throws {
        let server = try First.server(film)
        defer { server.stop() }
        let (pipeline, _) = try await First.open(film, server)
        defer { pipeline.stop() }
        #expect(pipeline.looksBehindTheFilm)
        pipeline.start(at: film.target)
        pipeline.setPlayhead(film.target)
        #expect(await NativeEngineFixtures.wait(20) { pipeline.lookbackCount == 1 })
        #expect(pipeline.prerollCount == 0)
        // A provider may allow one connection per link. A playlist's segments have always had their own.
        if film != .playlist { #expect(server.peakOpenConnections <= 1, "\(server.peakOpenConnections)") }
    }

    @Test func anIndexedLineIsFetchedByItselfHoweverLongAgoItBegan() async throws {
        let server = try First.server(.signs)
        defer { server.stop() }
        let (pipeline, opened) = try await First.open(.signs, server)
        defer { pipeline.stop() }
        pipeline.start(at: 94)
        pipeline.setPlayhead(94)
        #expect(await NativeEngineFixtures.wait(20) { pipeline.lookbackCount == 1 })
        #expect(opened.subtitles.first?.cues(at: 94).count == 5, "they began within the first seconds")
    }

    /// A closed film must let go of its source, also while something still holds what looked for its lines.
    @Test(arguments: [false, true])
    func closingLetsGoOfTheSource(afterAChangeOfTrack: Bool) async throws {
        final class Grant: Sendable {}
        final class Held: @unchecked Sendable { weak var grant: Grant? }
        let held = Held()
        let lookback: NativeSubtitleLookback = {
            let grant = Grant()
            held.grant = grant
            return NativeSubtitleLookback(
                source: .init(index: nil, lines: { _ in _ = grant; throw CancellationError() },
                              film: { _ in _ = grant; throw CancellationError() }),
                video: 0, decoders: [:]) { .init(inHand: 10, playhead: 60, isResting: true) }
        }()
        #expect(held.grant != nil)
        lookback.find(.init(target: 60, tracks: [1], timing: 0, timeline: nil))
        if afterAChangeOfTrack { lookback.show([2]) }
        lookback.close()
        #expect(await NativeEngineFixtures.wait(3) { held.grant == nil })
        withExtendedLifetime(lookback) {}
    }

    @Test func aSecondSkipDropsTheSearchForTheFirst() async throws {
        let server = try First.server(.transport)
        defer { server.stop() }
        let (pipeline, opened) = try await First.open(.transport, server)
        defer { pipeline.stop() }
        server.setResponseDelay(0.03)
        pipeline.start(at: 105)
        pipeline.setPlayhead(105)
        _ = await NativeEngineFixtures.wait(20) { (pipeline.secondsInHand ?? 0) > 3 }
        pipeline.seek(to: 60)
        pipeline.setPlayhead(60)
        server.setResponseDelay(0)
        #expect(await NativeEngineFixtures.wait(20) { pipeline.lookbackCount >= 1 })
        #expect(pipeline.lookbackCount == 1, "the first search was not finished")
        let track = try #require(opened.subtitles.first)
        #expect(Set(track.cues(at: 60).compactMap(\.text)).count == track.cues(at: 60).count, "no line twice")
    }

    @Test func nothingIsReadForLinesWhileTheFilmHasNoneToSpare() async throws {
        let server = try First.server(.transport)
        defer { server.stop() }
        let (pipeline, _) = try await First.open(.transport, server)
        defer { pipeline.stop() }
        // The clock is kept just behind what is read, as on a link that barely keeps up.
        pipeline.start(at: 60)
        let end = Date().addingTimeInterval(2)
        while Date() < end {
            pipeline.setPlayhead(max(60, (pipeline.bufferedUntil ?? 60) - 0.5))
            _ = pipeline.video.pop(); _ = pipeline.audio.pop(); pipeline.consumed()
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(pipeline.lookbackCount == 0)
        #expect(pipeline.prerollCount == 0)
    }

    @Test func withNoLineOnScreenNothingIsLookedFor() async throws {
        let server = try First.server(.signs)
        defer { server.stop() }
        let (pipeline, _) = try await First.open(.signs, server)
        defer { pipeline.stop() }
        pipeline.setSubtitlesShown(false)
        pipeline.start(at: 94)
        pipeline.setPlayhead(94)
        _ = await NativeEngineFixtures.wait(10) { (pipeline.secondsInHand ?? 0) > 3 }
        try await Task.sleep(for: .milliseconds(300))
        #expect(pipeline.lookbackCount == 0)
    }

    // MARK: Pieces no longer than the film lasts

    /// The recorded hitch: 480p at 8 Mbit/s over 16.35 Mbit/s with 40 ms to the answer. 2.10 MB had come in 0.98 s,
    /// so the next piece was 4.19 MB, which took 2 s; there were 1.9 s of film.
    @Test func aPieceComesBeforeTheFilmRunsOut() {
        func most(_ inHand: Double, rate: Double = 2_140_000, answer: Double = 0.04) -> Int {
            NativeMediaHTTPRangeReader.pieceBytes(inHand: inHand, opening: 262_144, rate: rate, answer: answer)
        }
        #expect(Double(most(1.9)) / 2_140_000 + 0.04 < 1.0)
        #expect(most(1.9) < 4_194_304)
        #expect(most(30) >= 4_194_304, "with plenty in hand pieces stay whole")
        // Little in hand: still enough that answers don't eat the link, and never less than a first piece.
        #expect(most(0) == Int(2_140_000 * 0.48))
        #expect(most(0, rate: 100_000) == 262_144)
        #expect(abs(most(0, answer: 0.3) - 7_704_000) <= 1, "twelve answers of 0.3 s, give or take the rounding of a byte")
    }
}
