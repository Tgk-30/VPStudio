import Foundation
import Testing
@testable import VPStudio

/// What a skip may read, and when reading for it has to end: also where the film holds nothing it looks for.
@Suite("A skip's reading has an end", .serialized, .timeLimit(.minutes(2)))
struct NativeReadingLimitsTests {
    typealias First = NativeSubtitlePictureFirstTests

    /// A film in memory that counts what is taken from it.
    final class CountingReader: NativeMediaByteReader, @unchecked Sendable {
        private let data: Data
        private let lock = NSLock()
        private var position = 0, taken = 0, isCancelled = false
        init(_ data: Data) { self.data = data }
        var count: Int { lock.withLock { taken } }
        func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
            try lock.withLock {
                if isCancelled { throw NativeMediaFileReader.Failure.cancelled }
                let amount = min(count, max(0, data.count - position))
                data.copyBytes(to: buffer, from: position..<(position + amount))
                position += amount; taken += amount
                return amount
            }
        }
        func seek(to offset: Int64, relativeTo origin: Int32) throws -> Int64 {
            try lock.withLock {
                let base = origin == SEEK_SET ? 0 : origin == SEEK_CUR ? position : data.count
                let target = base + Int(offset)
                guard target >= 0 else { throw NativeMediaFileReader.Failure.invalidSeek }
                position = target
                return Int64(target)
            }
        }
        func size() throws -> Int64 { Int64(data.count) }
        func cancel() { lock.withLock { isCancelled = true } }
    }

    /// The same transport stream with empty packets after each of its own, so what is read stands out from the
    /// 32 kB steps it is read in. From `silentFrom` (a share of the film) on, only the picture is left.
    static func padded(_ film: Data, by empty: Int, silentFrom share: Double = 1) -> Data {
        var none = Data([0x47, 0x1F, 0xFF, 0x10]); none.append(Data(repeating: 0xFF, count: 184))
        let run = (0..<empty).reduce(into: Data()) { all, _ in all.append(none) }
        var result = Data(capacity: film.count * (empty + 1))
        for start in stride(from: 0, to: film.count - 187, by: 188) {
            let packet = film.subdata(in: start..<(start + 188))
            let name = Int(packet[1] & 0x1F) << 8 | Int(packet[2])
            result.append(Double(start) >= Double(film.count) * share && (name == 0x101 || name == 0x102) ? none : packet)
            result.append(run)
        }
        return result
    }

    /// 100 s; its sound and lines stop halfway.
    static func halfSilent(by empty: Int) throws -> Data {
        let whole = try (0..<12).reduce(into: Data()) {
            $0.append(try Data(contentsOf: ContainerFixtures.url("NativeSeekLoose/part\($1).ts")))
        }
        return padded(whole, by: empty, silentFrom: 0.5)
    }

    static func input(_ reader: CountingReader) async throws -> NativeMediaInput {
        try await Task.detached { try NativeMediaInput(reader: reader, container: .mpegts) }.value
    }

    // MARK: Looking for lines where there is no more sound

    /// Asks a side reader for the lines before 80 s. The sound that tells how far it has come ended at 50 s.
    private static func search(_ reader: CountingReader, atMost bytes: Int = NativeSubtitleLookback.maximumBytes,
                               goOn: @escaping @Sendable () -> Bool) async throws -> (found: Bool, failed: Bool) {
        let input = try await input(reader)
        return try await Task.detached {
            let side = NativeEnginePipeline(input: input)
            defer { side.stop() }
            let line = NativeEngineSubtitleTrack(index: 2, codec: "dvb_subtitle", language: nil, title: nil,
                                                 isBitmap: true, isDefault: false, isForced: false)
            try side.openForLines(tracks: [2: line], video: 0)
            let found = side.readLines(before: .init(target: 80, tracks: [2], timing: 1, timeline: .init(start: 1.4)),
                                       tracks: [2], atMost: bytes, goOn: goOn)
            return (found, input.sourceHasFailed)
        }.value
    }

    @Test func aSearchNobodyWantsAnyMoreStopsInsideAGap() async throws {
        let film = try Self.halfSilent(by: 60)
        let reader = CountingReader(film), opening = CountingReader(film)
        try await Self.input(opening).close()
        // Finding the place takes some 16 MB of this film, and the gap after it 50 MB. The viewer skips again inside it.
        let place = opening.count + 30_000_000
        _ = try await Self.search(reader) { reader.count < place }
        let after = reader.count - place
        print("[reading limits] read after nobody wanted it: \(after)")
        try #require(after >= 0, "it never got to the place where the viewer skips")
        #expect(after <= 1_200_000, "one piece may still come in; the rest of the film may not")
    }

    @Test func aSearchWaitsForTheFilmInsideAGapToo() async throws {
        let reader = CountingReader(try Self.halfSilent(by: 60))
        final class Asked: @unchecked Sendable { let lock = NSLock(); var places: [Int] = [] }
        let asked = Asked()
        _ = try await Self.search(reader) { asked.lock.withLock { asked.places.append(reader.count) }; return true }
        let places = asked.lock.withLock { asked.places }
        let furthest = zip(places + [reader.count], places.dropFirst() + [reader.count]).map { $1 - $0 }.max() ?? .max
        print("[reading limits] furthest without asking: \(furthest) of \(reader.count)")
        #expect(furthest <= 1_200_000, "the film is asked before every piece, so it can go first")
    }

    @Test func aSearchStopsAtItsLimitAndSaysSo() async throws {
        let reader = CountingReader(try Self.halfSilent(by: 60))
        let opening = CountingReader(try Self.halfSilent(by: 60))
        // What opening alone takes.
        let input = try await Self.input(opening)
        input.close()
        let result = try await Self.search(reader, atMost: 2_000_000) { true }
        print("[reading limits] read \(reader.count - opening.count) with a limit of 2000000")
        #expect(reader.count - opening.count <= 2_100_000)
        #expect(!result.found, "a search that was cut short must not count as done")
        #expect(result.failed, "its reader is not used again")
    }

    /// A playlist's segments have readers of their own, which the limit has to reach as well.
    @Test func aPlaylistsSearchStopsInsideAGapToo() async throws {
        var resources: [String: Data] = ["/seek.m3u8": try Data(contentsOf: ContainerFixtures.url("NativeSeekLoose/seek.m3u8"))]
        for index in 0..<12 {
            let part = try Data(contentsOf: ContainerFixtures.url("NativeSeekLoose/part\(index).ts"))
            resources["/part\(index).ts"] = Self.padded(part, by: 40, silentFrom: index < 5 ? 1 : 0)
        }
        let server = try NativeMediaMultiFixtureServer(resources: resources)
        defer { server.stop() }
        let stream = Fixtures.stream(url: try server.start().appendingPathComponent("seek.m3u8").absoluteString, codec: .h264,
                                     fileName: "seek.m3u8").markingTrustedConfiguredServerURL()
        let input = try await Task.detached { try NativeEngineSource.open(stream, networkChunkBytes: 65_536) }.value
        final class Asked: @unchecked Sendable { let lock = NSLock(); var times = 0, before: Int? }
        let asked = Asked()
        try await Task.detached {
            let side = NativeEnginePipeline(input: input)
            defer { side.stop() }
            let line = NativeEngineSubtitleTrack(index: 2, codec: "dvb_subtitle", language: nil, title: nil,
                                                 isBitmap: true, isDefault: false, isForced: false)
            try side.openForLines(tracks: [2: line], video: 0)
            _ = side.readLines(before: .init(target: 80, tracks: [2], timing: 1, timeline: .init(start: 1.4)), tracks: [2]) {
                asked.lock.withLock {
                    asked.times += 1
                    guard asked.times > 2 else { return true }
                    if asked.before == nil { asked.before = server.timedRanges.count }
                    return false
                }
            }
        }.value
        let before = try #require(asked.lock.withLock { asked.before }, "it was asked only \(asked.times) times")
        let after = server.timedRanges.count - before
        print("[reading limits] playlist requests after nobody wanted it: \(after)")
        #expect(after <= 20, "1.2 MB in pieces of 64 kB")
    }

    // MARK: Looking for a key picture that isn't there

    /// Bytes read from a skip until its first picture, or until the film's end has been read.
    private static func skip(to target: Double, in reader: CountingReader,
                             _ change: (NativeEnginePipeline) -> Void = { _ in }) async throws -> Int {
        let pipeline = NativeEnginePipeline(input: try await input(reader))
        defer { pipeline.stop() }
        _ = try await Task.detached { try pipeline.open() }.value
        change(pipeline)
        let before = reader.count
        pipeline.start(at: target)
        try #require(await NativeEngineFixtures.wait(30) { pipeline.video.level.count > 0 || pipeline.video.level.ended })
        return reader.count - before
    }

    @Test func noPartOfTheFilmIsReadTwiceForAKeyPicture() async throws {
        let film = Self.padded(try Data(contentsOf: ContainerFixtures.url("NativeSeekOneKeyPicture.ts")), by: 40)
        let read = try await Self.skip(to: 230, in: CountingReader(film))
        let share = Double(read) / Double(film.count)
        print("[reading limits] share of the film read for one skip: \(share)")
        // The last two minutes once are 0.51 of it, the film from the target on 0.05, and the steps of seven seeks 0.21:
        // 1.24 MB each here. Reading each look's part again makes it more than the whole film.
        #expect(share < 0.85)
    }

    @Test func aSkipsSearchForAKeyPictureKeepsToItsLimit() async throws {
        let film = Self.padded(try Data(contentsOf: ContainerFixtures.url("NativeSeekOneKeyPicture.ts")), by: 40)
        let read = try await Self.skip(to: 200, in: CountingReader(film)) { $0.keyPictureSearch.bytes = 3_000_000 }
        print("[reading limits] read with a limit of 3000000: \(read) of \(film.count)")
        // From 200 s to the end are 7 MB, read as film, and five seeks take 1.24 MB each. No picture there can be shown
        // without the first one; where there is a later key picture, the next test sees it.
        #expect(read <= 3_000_000 + 7_000_000 + 5 * 1_400_000)
    }

    /// Out of time, the film goes on from its next key picture (16 s) instead of standing still.
    @Test(arguments: ["NativeSeekLongGroups.ts", "NativeSeekLongGroups.m2ts"])
    func aSearchOutOfTimeStillShowsTheFilm(_ file: String) async throws {
        let pipeline = NativeEnginePipeline(input: try await ContainerFixtures.open(file))
        defer { pipeline.stop() }
        _ = try await Task.detached { try pipeline.open() }.value
        pipeline.keyPictureSearch.seconds = 0
        pipeline.start(at: 12.1)
        #expect(await NativeEngineFixtures.wait(10) { pipeline.video.level.count > 0 })
        #expect(pipeline.lastSeekPasses == 0)
    }

    // MARK: A film that fails while its lines are looked for

    /// The search waits for film in hand, the film turns out to be one that can't be shown, and the player lets go of it.
    @Test(arguments: [First.Film.transport, .playlist, .text])
    func aSearchEndsWithAFilmThatFailed(film: First.Film) async throws {
        let server = try First.server(film)
        defer { server.stop() }
        final class Held: @unchecked Sendable { weak var lookback: NativeSubtitleLookback?; weak var pipeline: NativeEnginePipeline? }
        let held = Held()
        func play() async throws {
            let (pipeline, _) = try await First.open(film, server)
            held.lookback = pipeline.lookback
            held.pipeline = pipeline
            pipeline.start(at: film.target)
            // Film comes in only after the search was asked for, and that looks for film in hand every 30 ms. The clock
            // stays with what is read, so there is none to spare, and close to the target, or the search ends by itself.
            let end = Date().addingTimeInterval(5)
            while (pipeline.bufferedUntil ?? 0) < 1, Date() < end { try await Task.sleep(for: .milliseconds(1)) }
            pipeline.setPlayhead(try #require(pipeline.bufferedUntil) + 1)
            pipeline.refuse(.unsupportedVideo("test"))
            let last = try #require(pipeline.bufferedUntil)
            try #require(last < film.target + 8 && pipeline.lookbackCount == 0, "it has to be waiting still")
            pipeline.setPlayhead(last)
            #expect(pipeline.currentFailure == .unsupportedVideo("test"))
            pipeline.stop()
        }
        try await play()
        #expect(await NativeEngineFixtures.wait(3) { held.lookback == nil }, "its thread would run until the app ends")
        #expect(await NativeEngineFixtures.wait(3) { held.pipeline == nil })
    }

    /// Whoever watches the film may be gone before it is told to stop.
    @Test func aSearchEndsWhenTheFilmIsGone() async throws {
        final class Film: Sendable {}
        final class Held: @unchecked Sendable { weak var lookback: NativeSubtitleLookback? }
        let held = Held()
        func look() async throws {
            var film: Film? = Film()
            let lookback = NativeSubtitleLookback(source: .init(index: nil, lines: { _ in throw CancellationError() },
                                                                film: { _ in throw CancellationError() }),
                                                  video: 0, decoders: [:]) { [weak film] in
                film == nil ? nil : .init(inHand: 0, playhead: nil, isResting: false)
            }
            held.lookback = lookback
            lookback.find(.init(target: 60, tracks: [1], timing: 0, timeline: nil))
            try await Task.sleep(for: .milliseconds(200))
            film = nil
        }
        try await look()
        #expect(await NativeEngineFixtures.wait(3) { held.lookback == nil })
    }
}
