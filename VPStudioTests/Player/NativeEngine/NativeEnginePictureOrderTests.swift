import AVFoundation
import CoreMedia
import Foundation
import os
import Testing
@testable import VPStudio

/// What the system's renderer is told about pictures that come out of their turn (`NativeEnginePictureOrder`). Whether they
/// then all reach the screen is `NativeEnginePicturesShownTests`.
@Suite("Pictures out of their turn", .serialized)
struct NativeEnginePictureOrderTests {
    private typealias Promise = NativeEnginePictureOrder.Promise
    private typealias ToCome = NativeEngineSampleQueue.ToCome

    private static func time(_ picture: Int) -> CMTime { CMTime(value: CMTimeValue(picture * 1_001), timescale: 24_000) }

    private static func sample(_ picture: Int) throws -> CMSampleBuffer {
        try CMSampleBuffer(dataBuffer: nil, formatDescription: nil, numSamples: 1,
                           sampleTimings: [.init(duration: time(1), presentationTimeStamp: time(picture), decodeTimeStamp: .invalid)],
                           sampleSizes: [])
    }

    /// Picture numbers in the order they are decoded: runs of `run` pictures between two others. Layered, the middle one
    /// of a run comes first, then the middle ones of its halves.
    private static func film(run: Int, layered: Bool) -> [Int] {
        func inside(_ run: Range<Int>) -> [Int] {
            guard layered else { return Array(run) }
            guard !run.isEmpty else { return [] }
            let middle = run.lowerBound + run.count / 2
            return [middle] + inside(run.lowerBound..<middle) + inside(middle + 1..<run.upperBound)
        }
        var film = [0]
        for next in stride(from: run + 1, through: 20 * (run + 1), by: run + 1) { film += [next] + inside(next - run..<next) }
        return film
    }

    /// A queue holding these pictures, read to the film's end or not.
    private static func queue(_ film: [Int], ended: Bool = false) throws -> NativeEngineSampleQueue {
        let queue = NativeEngineSampleQueue()
        for picture in film { queue.append(try sample(picture), generation: 0) }
        if ended { queue.markEnded(generation: 0) }
        return queue
    }

    // MARK: The rule

    @Test func everyPromiseIsKeptAndAsHighAsItCanBe() throws {
        for (run, layered, layers) in [(0, false, 0), (1, false, 1), (2, false, 1), (8, false, 1), (3, true, 2), (7, true, 3), (8, true, 4), (15, true, 4)] {
            let film = Self.film(run: run, layered: layered), queue = try Self.queue(film, ended: true)
            var order = NativeEnginePictureOrder(), standing: Promise?
            for (place, picture) in film.enumerated() {
                if let promise = order.promise(queue.toCome) { standing = promise }
                #expect(standing == film[place...].min().map { .nothingBefore(Self.time($0)) }, "run of \(run), before \(place)")
                #expect(queue.pop() != nil)
                order.handedOver(Self.time(picture), known: true)
            }
            let end = order.promise(queue.toCome)
            #expect(end == .nothingMore)
            #expect(order.report.ahead == layers, "run of \(run), layered \(layered)")
            #expect(abs(order.report.span - Self.time(run).seconds) < 0.001, "run of \(run), layered \(layered)")
        }
    }

    /// The most the two formats allow: sixteen pictures come before one that is shown before all of them.
    @Test func aPictureOvertakenBySixteenIsStillSeenComing() throws {
        let film = [0] + Array(2...17) + [1] + Array(18...40), queue = try Self.queue(film)
        var order = NativeEnginePictureOrder(), promises: [Promise] = []
        for picture in film.prefix(19) {
            if let promise = order.promise(queue.toCome) { promises.append(promise) }
            #expect(queue.pop() != nil)
            order.handedOver(Self.time(picture), known: true)
        }
        #expect(promises == [.nothingBefore(Self.time(0)), .nothingBefore(Self.time(1)), .nothingBefore(Self.time(18))])
        #expect(order.report.ahead == 16)
    }

    @Test func nothingIsPromisedWhileTooFewAreWaiting() throws {
        let window = NativeEnginePictureOrder.window
        let queue = try Self.queue(Array(1..<window))
        #expect(queue.toCome == ToCome(earliest: Self.time(1), isCertain: false), "one that is shown before all of these could be next")
        queue.append(try Self.sample(0), generation: 0)
        #expect(queue.toCome == ToCome(earliest: Self.time(0), isCertain: true))
        _ = queue.pop()
        #expect(!queue.toCome.isCertain)
        queue.markEnded(generation: 0)
        #expect(queue.toCome == ToCome(earliest: Self.time(0), isCertain: true), "the film ends here: these are all there are")
        while queue.pop() != nil {}
        #expect(queue.toCome == .nothing)
        queue.reset()
        #expect(queue.toCome == ToCome(earliest: nil, isCertain: false), "after a jump nothing is known yet")

        var order = NativeEnginePictureOrder()
        let told: [(toCome: ToCome, promise: Promise?, why: Comment)] = [
            (.init(earliest: Self.time(2), isCertain: true), .nothingBefore(Self.time(2)), "the first"),
            (.init(earliest: Self.time(3), isCertain: false), nil, "not sure"),
            (.init(earliest: Self.time(2), isCertain: true), nil, "told already"),
            (.init(earliest: Self.time(1), isCertain: true), nil, "never taken back"),
            (.nothing, .nothingMore, "the end"), (.nothing, nil, "told already"),
        ]
        for (toCome, expected, why) in told {
            let promise = order.promise(toCome)
            #expect(promise == expected, why)
        }
        #expect(order.report.promises == 2)
    }

    /// Kept back until enough are waiting, but never until it is late.
    @Test func aPictureIsKeptBackForAMomentOnly() {
        let due = CMTime(value: 10, timescale: 1), few = ToCome(earliest: due, isCertain: false)
        let looks: [(toCome: ToCome, time: Double, rate: Double, now: TimeInterval, waits: Bool, why: Comment)] = [
            (few, 0, 0, 100, true, "the clock stands, before a film starts or after a jump, and can be far behind"),
            (few, 0, 0, 100.2, true, "a moment"),
            (few, 0, 0, 100.3, false, "long enough"),
            (few, 0, 0, 200, false, "the patience does not come back while it is still uncertain"),
            (.init(earliest: due, isCertain: true), 0, 0, 200, false, "now it is known"),
            (few, 0, 0, 200, true, "and now it isn't, a new moment"),
            (few, 9.5, 1, 300, true, "it runs: only how soon the picture is due counts"),
            (few, 9.8, 1, 300, false, "due soon"),
            (few, 9.5, 2, 300, false, "at double speed due in half the time"),
            (.init(earliest: nil, isCertain: false), 0, 0, 300, false, "nothing to keep back"),
            (.nothing, 0, 0, 300, false, "the end"),
        ]
        var order = NativeEnginePictureOrder()
        for (toCome, time, rate, now, expected, why) in looks {
            let waits = order.waits(toCome, time: time, rate: rate, now: now)
            #expect(waits == expected, why)
        }
    }

    // MARK: Playing

    /// Takes pictures by itself, twenty ahead of its clock, and writes down what it is promised and whether what it is
    /// given keeps to that. (The system's asks for nothing while it has no window to show them in.)
    private final class Renderer: AVSampleBufferVideoRenderer, @unchecked Sendable {
        struct Seen {
            var promise = CMTime.negativeInfinity, times: [CMTime] = []
            var promises = 0, broken: [String] = [], late: [String] = [], toldTheEnd = false
            /// Taken far ahead of its time before anything was promised: the renderer may already have shown it.
            var early: [String] = []
        }
        let seen = OSAllocatedUnfairLock(initialState: Seen())
        private var asking: DispatchSourceTimer?

        override var isReadyForMoreMediaData: Bool {
            let now = CMTimebaseGetTime(timebase)
            return seen.withLock { $0.times.count { $0 > now } < 20 }
        }
        override func requestMediaDataWhenReady(on queue: DispatchQueue, using block: @escaping @Sendable () -> Void) {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(10))
            timer.setEventHandler { [weak self] in if self?.isReadyForMoreMediaData == true { block() } }
            asking = timer
            timer.resume()
        }
        override func stopRequestingMediaData() { asking?.cancel(); asking = nil }
        override func enqueue(_ sampleBuffer: CMSampleBuffer) {
            let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer), now = CMTimebaseGetTime(timebase)
            // Those before a jump's target are decoded only.
            let isShown = CMTimebaseGetRate(timebase) != 0 && !NativeEngineSamples.isHidden(sampleBuffer)
            seen.withLock {
                if time < $0.promise { $0.broken.append("\(time.seconds) after \($0.promise.seconds)") }
                if isShown, $0.promises == 0, time.seconds - now.seconds > 0.7 { $0.early.append("\(time.seconds) at \(now.seconds)") }
                if isShown, time < now { $0.late.append("\(time.seconds) at \(now.seconds)") }
                $0.times.append(time)
            }
        }
        override func flush(removingDisplayedImage: Bool, completionHandler handler: (@Sendable () -> Void)? = nil) {
            seen.withLock { $0 = Seen(broken: $0.broken, late: $0.late) }
            handler?()
        }
        override func __expectMinimumUpcomingSampleBufferPresentationTime(_ time: CMTime) {
            seen.withLock { $0.promise = time; $0.promises += 1 }
        }
        override func __expectMonotonicallyIncreasingUpcomingSampleBufferPresentationTimes() {
            seen.withLock { $0.promise = $0.times.max() ?? $0.promise; $0.toldTheEnd = true }
        }
    }

    @Test(arguments: [("layered-pictures.mp4", 2, 8.0), ("layered-pictures-hevc.mkv", 3, 7)])
    @MainActor func theRendererIsNeverToldWrong(film: String, layers: Int, run: Double) async throws {
        let player = NativeEnginePlayer(muted: true), renderer = Renderer()
        player.attachVideoRenderer(renderer)
        defer { player.close() }
        await player.open(try await NativeEngineFixtures.input(film))
        #expect(await NativeEngineFixtures.wait(10) { player.state == .playing && player.currentTime > 1 }, "\(player.diagnostics)")
        let report = try #require(player.pictureOrder)
        #expect(report.ahead == layers && (report.span * 24).rounded() == run && report.promises > 5, "\(report)")
        #expect(renderer.seen.withLock { $0.promises } > 5)

        player.seek(to: 6.3)
        #expect(await NativeEngineFixtures.wait(10) { player.state == .playing && player.currentTime > 6.8 }, "\(player.diagnostics)")
        player.seek(to: 2.7)
        #expect(await NativeEngineFixtures.wait(10) { player.state == .playing && player.currentTime > 3 }, "\(player.diagnostics)")
        #expect(renderer.seen.withLock { $0.promises } > 5, "after a jump as well")
        player.pause()
        player.seek(to: 5)
        #expect(await NativeEngineFixtures.wait(10) { player.state == .paused }, "\(player.diagnostics)")
        player.play()
        player.seek(to: 8.8)
        #expect(await NativeEngineFixtures.wait(10) { player.state == .ended }, "\(player.diagnostics)")
        let seen = renderer.seen.withLock { $0 }
        #expect(seen.toldTheEnd && seen.broken.isEmpty && seen.late.isEmpty, "\(seen.broken) \(seen.late)")
    }

    /// One episode of a combined file ends before the file does.
    @Test @MainActor func theEndOfAnEpisodeIsToldToo() async throws {
        let player = NativeEnginePlayer(muted: true), renderer = Renderer()
        player.attachVideoRenderer(renderer)
        defer { player.close() }
        await player.open(try await NativeEngineFixtures.input("layered-pictures.mp4"), autoplay: false)
        try #require(await NativeEngineFixtures.wait(10) { player.state == .paused }, "\(player.diagnostics)")
        player.setPresentationEnd(4)
        player.seek(to: 3)
        player.play()
        #expect(await NativeEngineFixtures.wait(10) { player.state == .ended }, "\(player.diagnostics)")
        let seen = renderer.seen.withLock { $0 }
        #expect(seen.toldTheEnd && seen.broken.isEmpty, "\(seen.broken)")
    }

    /// Pictures decoded by the app come in the order they are shown: nothing to say about them.
    @Test @MainActor func picturesDecodedHereNeedNoPromise() async throws {
        let player = NativeEnginePlayer(muted: true), renderer = Renderer()
        player.attachVideoRenderer(renderer)
        defer { player.close() }
        player.hardwareDecodingEnabled = false
        await player.open(try await NativeEngineFixtures.input("layered-pictures.mp4"))
        #expect(await NativeEngineFixtures.wait(10) { player.state == .playing && player.currentTime > 1 }, "\(player.diagnostics)")
        try #require(player.info?.decodesVideo == true)
        #expect(player.pictureOrder == nil && renderer.seen.withLock { $0.promises == 0 && !$0.toldTheEnd })
    }

    /// Gives out a file as a slow link does, a little at a time.
    private final class SlowReader: NativeMediaByteReader, @unchecked Sendable {
        private let bytes: Data, perSecond: Double, isStopped = OSAllocatedUnfairLock(initialState: false)
        private var index = 0
        init(_ bytes: Data, perSecond: Double) { (self.bytes, self.perSecond) = (bytes, perSecond) }
        func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
            let length = min(count, bytes.count - index, 128)
            guard length > 0 else { return 0 }
            Thread.sleep(forTimeInterval: Double(length) / perSecond)
            if isStopped.withLock({ $0 }) { throw CancellationError() }
            bytes.copyBytes(to: UnsafeMutableBufferPointer(start: buffer, count: length), from: index..<index + length)
            index += length
            return length
        }
        func seek(to offset: Int64, relativeTo origin: Int32) throws -> Int64 {
            index = min(bytes.count, max(0, Int(offset) + (origin == SEEK_CUR ? index : origin == SEEK_END ? bytes.count : 0)))
            return Int64(index)
        }
        func size() throws -> Int64 { Int64(bytes.count) }
        func cancel() { isStopped.withLock { $0 = true } }
    }

    /// Twice as fast as the film plays: the first pictures go out before enough have been read to know what is coming,
    /// later there is time. None may be late for having been kept back, and the trace counts the unsure ones.
    @Test @MainActor func overASlowLinkNoPictureIsLate() async throws {
        let bytes = try Data(contentsOf: NativeEngineFixtures.url("layered-pictures-hevc.mkv"))
        let input = try await Task.detached {
            try NativeMediaInput(reader: SlowReader(bytes, perSecond: Double(bytes.count) / 5), container: .matroska)
        }.value
        let player = NativeEnginePlayer(muted: true), renderer = Renderer()
        player.attachVideoRenderer(renderer)
        defer { player.close() }
        await player.open(input)
        #expect(await NativeEngineFixtures.wait(25) { player.state == .ended }, "\(player.diagnostics)")
        let seen = renderer.seen.withLock { $0 }
        #expect(seen.times.count == 240 && seen.broken.isEmpty && seen.late.isEmpty, "\(seen.times.count) \(seen.broken) \(seen.late)")
        #expect(seen.promises > 5)
        // Not yet knowing what comes, a running film gets a picture 0.3 s before the earliest one is due: at most that and a run.
        #expect(seen.early.isEmpty, "\(seen.early)")
        let report = try #require(player.pictureOrder)
        #expect((1..<240).contains(report.unsure), "\(report)")
    }

    #if DEBUG
    /// Beside the system's own count of dropped pictures, in words the log keeps.
    @Test @MainActor func theTraceSaysHowFarAFilmIsOutOfTurn() async throws {
        let player = NativeEnginePlayer(muted: true)
        player.attachVideoRenderer(Renderer())
        defer { player.close() }
        var lines: [String] = []
        player.trace = { lines.append($0) }
        player.reportInterval = 0.5
        await player.open(try await NativeEngineFixtures.input("layered-pictures.mp4"))
        func order() -> [String] { lines.filter { $0.hasPrefix("picture order") } }
        #expect(await NativeEngineFixtures.wait(10) { order().count >= 2 }, "\(lines)")
        let line = try #require(order().last)
        #expect(line.hasPrefix("picture order ahead=2 span=333ms promises=") && line.hasSuffix(" since the last jump"), "\(line)")
        #expect(!line.contains("promises=0") && line.contains(" unsure="), "\(line)")
        #expect(!IndexerLogSanitizer.redactedMessage(line).contains("REDACTED"))
    }
    #endif
}
