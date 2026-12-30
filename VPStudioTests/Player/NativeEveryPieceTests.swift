import Foundation
import Testing
@testable import VPStudio

/// F26: an MKV is cut into pieces for Apple's player. Some pieces were refused every time they were asked
/// for: the start of one was rounded down to the millisecond before its key picture, and the end of another,
/// honestly two milliseconds short, was refused by the last binary digit. No player and no sound here.
@Suite("Every piece of an MKV can be made", .serialized)
struct NativeEveryPieceTests {
    private typealias Producer = NativeMediaRemuxProducer
    private static let milliseconds = Producer.TimeBase(numerator: 1, denominator: 1_000)
    private static let piece = Producer.TimeBase(numerator: 1, denominator: 90_000)

    // MARK: The start

    /// A start is kept in seconds. Turned back into whole milliseconds it has to be the same millisecond.
    @Test func aStartMadeFromAWholeTickFindsThatTickAgain() throws {
        #expect(try Producer.ticks(Double(258_258) * 0.001, base: Self.milliseconds) == 258_258)
        var wrong: [Int64] = []
        for tick in Int64(0)..<600_000 where try Producer.ticks(Double(tick) * 0.001, base: Self.milliseconds) != tick {
            wrong.append(tick)
        }
        #expect(wrong.isEmpty, "\(wrong.count) starts in ten minutes are missed, the first at \(wrong.first ?? 0) ms")
    }

    /// A file may count in nanoseconds. Between 68 and 73 minutes a Double's own last digit is about
    /// 0.0005 of one, and a fixed allowance of 0.0001 misses about one start in five.
    @Test func aStartInNanosecondsIsFoundAnHourIntoAFilm() throws {
        let nanoseconds = Producer.TimeBase(numerator: 1, denominator: 1_000_000_000)
        var wrong = 0
        for tick in stride(from: Int64(4_096_000_000_000), to: 4_398_000_000_000, by: 99_999_989)
        where try Producer.ticks(Double(tick) * 1 / 1_000_000_000, base: nanoseconds) != tick { wrong += 1 }
        #expect(wrong == 0)
    }

    /// A time between two ticks still goes to the earlier one: seeking must never land after the time asked for.
    @Test func aTimeBetweenTwoTicksStillGoesToTheEarlierOne() throws {
        #expect(try Producer.ticks(4.0879, base: Self.milliseconds) == 4_087)
        #expect(try Producer.ticks(4.08699, base: Self.milliseconds) == 4_086)
        // Both sides of the allowance of 0.0001 tick: two ten-thousandths short is still the tick before, half of one is not.
        #expect(try Producer.ticks(4.0879998, base: Self.milliseconds) == 4_087)
        #expect(try Producer.ticks(4.08799995, base: Self.milliseconds) == 4_088)
        #expect(try Producer.ticks(7_199.9999998, base: Self.milliseconds) == 7_199_999)
        #expect(try Producer.ticks(7_199.99999995, base: Self.milliseconds) == 7_200_000)
    }

    // MARK: The end

    /// Two milliseconds are 180 units of a piece. Exactly 180 passes wherever it falls in the film, 181 never does.
    @Test func theLimitIsDecidedInWholeUnitsAndNotByTheLastDigit() {
        func meets(_ units: Int64, atMillisecond tick: Int64) -> Bool {
            NativeMediaVODPlan.edge(tick * 90 + units, meets: Double(tick) * 0.001, base: Self.piece,
                                    early: NativeMediaVODPlan.edgeAllowance, late: NativeMediaVODPlan.edgeAllowance)
        }
        var wrong = 0
        for tick in stride(from: Int64(0), to: 7_200_000, by: 41) {
            for units in [Int64(-180), -179, 0, 179, 180] where !meets(units, atMillisecond: tick) { wrong += 1 }
            for units in [Int64(-181), 181] where meets(units, atMillisecond: tick) { wrong += 1 }
        }
        #expect(wrong == 0)
        // The sixth piece of the film that showed it: ends at 11.927 s, the next key picture is at 11.929 s.
        #expect(NativeMediaVODPlan.edge(1_058_580 + 14_850, meets: 11.929, base: Self.piece,
                                        early: NativeMediaVODPlan.edgeAllowance, late: NativeMediaVODPlan.edgeAllowance))
    }

    /// The shortest picture length in use, 120 a second, is four times the allowance: one missing picture is refused. The
    /// allowance itself, 180 units and not 181, is held by `theLimitIsDecidedInWholeUnitsAndNotByTheLastDigit`.
    @Test(arguments: [24_000.0 / 1_001, 24, 25, 30_000.0 / 1_001, 50, 60_000.0 / 1_001, 60, 120]) func onePictureTooFewIsMoreThanTheAllowance(rate: Double) {
        let short = Int64((90_000 / rate).rounded(.down))
        #expect(!NativeMediaVODPlan.edge(10 * 90_000 - short, meets: 10, base: Self.piece,
                                         early: NativeMediaVODPlan.edgeAllowance, late: NativeMediaVODPlan.edgeAllowance))
    }

    // MARK: Whole films

    struct Film: Sendable, CustomTestStringConvertible {
        let name: String, pieces: Int
        var testDescription: String { name }
    }

    /// Silent films of 64 x 36, named for their rate and how far apart the key pictures are.
    static let films = [
        Film(name: "NativePieces23976Regular", pieces: 132), // every 2.002 s to 4:24, with 258.258 s among them
        Film(name: "NativePieces23976Second", pieces: 264),
        Film(name: "NativePieces23976TenSeconds", pieces: 27),
        Film(name: "NativePieces23976Irregular", pieces: 25), // 4 and 42 to 50 pictures apart, as at changes of scene
        Film(name: "NativePieces24", pieces: 132),
        Film(name: "NativePieces25", pieces: 140),
        Film(name: "NativePieces2997", pieces: 132),
        Film(name: "NativePieces50", pieces: 140),
        Film(name: "NativePieces5994", pieces: 162),
    ]

    /// Before the repair the films at 23.976, 29.97 and 59.94 lost pieces here. Those at 24, 25 and 50 and the one with key
    /// pictures ten seconds apart never did: they are there so that no repair breaks them.
    @Test(arguments: films) func noPieceOfAFilmIsRefused(film: Film) async throws {
        let made = try await pieces(of: film.name)
        #expect(made.count == film.pieces)
        #expect(made.indices.filter { made[$0] == nil } == [])
        // The pieces still meet as they did: never over one another, and at most two milliseconds apart.
        let timings = made.compactMap { $0 }
        let steps = Set(zip(timings, timings.dropFirst()).map { $1.decodeTime - $0.decodeTime - $0.duration })
        #expect(steps.allSatisfy { (0...180).contains($0) }, "in 1/90000 s: \(steps.sorted())")
    }

    /// Nothing says a file counts in whole milliseconds. The regular film again with a clock of half milliseconds, so at twice
    /// its rate and in half the time: piece 129 starts at 129.129 s, tick 258,258, and used to be rounded down as well.
    @Test func noPieceIsRefusedWhenTheFileCountsInHalfMilliseconds() async throws {
        var film = try Data(contentsOf: fixture("NativePieces23976Regular"))
        func halve(_ name: [UInt8], bytes: Int) throws {
            let at = try #require(film.range(of: Data(name))).upperBound
            let value = film[at..<at + bytes].reduce(0) { $0 << 8 | Int($1) } / 2
            for byte in 0..<bytes { film[at + byte] = UInt8(truncatingIfNeeded: value >> (8 * (bytes - 1 - byte))) }
        }
        try halve([0x2A, 0xD7, 0xB1, 0x83], bytes: 3) // TimestampScale, 1,000,000 ns
        try halve([0x23, 0xE3, 0x83, 0x84], bytes: 4) // DefaultDuration, 41,708,333 ns
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("half-milliseconds-\(UUID().uuidString).mkv")
        try film.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let made = try await pieces(in: file)
        #expect(made.count == 132)
        #expect(made.indices.filter { made[$0] == nil } == [])
    }

    /// A jump: the player asks for a piece without having asked for any before it. This one starts at 258.258 s, the start that was
    /// rounded down to the millisecond before its key picture.
    @Test func aPieceInTheMiddleIsMadeWithoutTheOnesBeforeIt() async throws {
        let file = try fixture("NativePieces23976Regular")
        let session = try NativeMediaVODSession(maximumVideoLookahead: 0) { _ in try NativeMediaFileReader(url: file) }
        defer { session.stop() }
        _ = try await session.start()
        let after = try NativeFragmentTiming(fragment: try await session.resource(.segment(track: 0, sequence: 129)))
        let before = try NativeFragmentTiming(fragment: try await session.resource(.segment(track: 0, sequence: 128)))
        #expect(after.sequenceNumber == 130)
        #expect((0...180).contains(after.decodeTime - before.decodeTime - before.duration))
    }

    /// The same film with the last three pictures of its second group taken out: that piece really is short. Refused before
    /// the repair too: this holds what the repair must not let through.
    @Test func aPieceWithoutItsLastPicturesIsStillRefused() async throws {
        let made = try await pieces(of: "NativePieces23976Short")
        #expect(made.count == 5)
        #expect(made.indices.filter { made[$0] == nil } == [1])
    }

    /// Every piece of the film in order; nil for one that was refused.
    private func pieces(of name: String) async throws -> [NativeFragmentTiming?] { try await pieces(in: fixture(name)) }

    private func pieces(in file: URL) async throws -> [NativeFragmentTiming?] {
        let session = try NativeMediaVODSession(maximumVideoLookahead: 0) { _ in try NativeMediaFileReader(url: file) }
        defer { session.stop() }
        _ = try await session.start()
        let list = String(decoding: try await session.resource(.playlist(track: 0)), as: UTF8.self)
        var made: [NativeFragmentTiming?] = []
        for sequence in 0..<(list.components(separatedBy: "#EXTINF:").count - 1) {
            guard let bytes = try? await session.resource(.segment(track: 0, sequence: sequence)) else { made.append(nil); continue }
            made.append(try NativeFragmentTiming(fragment: bytes))
        }
        return made
    }

    private func fixture(_ name: String) throws -> URL {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
        let url = Bundle(for: EveryPieceFixture.self).url(forResource: name, withExtension: "mkv")
            ?? root.appendingPathComponent("Fixtures/NativeMedia/\(name).mkv")
        try #require(FileManager.default.fileExists(atPath: url.path))
        return url
    }
}

private final class EveryPieceFixture {}
