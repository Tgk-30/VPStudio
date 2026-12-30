import AVFoundation
import CoreVideo
import Foundation
import os
import Testing
@testable import VPStudio

/// How long the clock, and with it the sound, waits for the first picture. The engine's clock for waits stands still here unless the
/// test moves it, so "playing" without moving it means that nothing was waited for.
@Suite("How long the sound waits for its picture", .serialized)
@MainActor
struct NativePictureWaitTests {
    private static let film = NativePictureFirstTests.film

    /// Moved only by the test. Each look at it is one look of the engine.
    @MainActor private final class HeldClock {
        var time = ProcessInfo.processInfo.systemUptime
        private(set) var looks = 0
        func look() -> TimeInterval { looks += 1; return time }
    }

    /// Takes pictures by itself, as many as `limit` allows and twenty ahead of its clock, and shows what the test puts there.
    private final class Screen: AVSampleBufferVideoRenderer, @unchecked Sendable {
        private struct Taken { var count = 0, visible: [CMTime] = [] }
        private let given = OSAllocatedUnfairLock(initialState: Taken())
        private let picture = OSAllocatedUnfairLock<CVPixelBuffer?>(uncheckedState: nil)
        /// It takes no more than this: a slow decoder.
        let limit = OSAllocatedUnfairLock(initialState: Int.max)
        private var asking: DispatchSourceTimer?

        var taken: Int { given.withLock { $0.count } }
        func show(_ new: CVPixelBuffer?) { picture.withLockUnchecked { $0 = new } }
        override func displayedPixelBuffer() -> CVPixelBuffer? { picture.withLockUnchecked { $0 } }

        override var isReadyForMoreMediaData: Bool {
            let now = CMTimebaseGetTime(timebase), limit = limit.withLock { $0 }
            return given.withLock { $0.count < limit && $0.visible.count { $0 > now } < 20 }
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
            let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer), isVisible = !NativeEngineSamples.isHidden(sampleBuffer)
            given.withLock { $0.count += 1; if isVisible { $0.visible.append(time) } }
        }
        override func flush(removingDisplayedImage: Bool, completionHandler handler: (@Sendable () -> Void)? = nil) {
            given.withLock { $0 = Taken() }
            handler?()
        }
        // Accept what the engine says about the order of its pictures; it is not looked at here.
        override func __expectMinimumUpcomingSampleBufferPresentationTime(_ time: CMTime) {}
        override func __expectMonotonicallyIncreasingUpcomingSampleBufferPresentationTimes() {}
    }

    private func picture() throws -> CVPixelBuffer {
        var picture: CVPixelBuffer?
        CVPixelBufferCreate(nil, 16, 16, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &picture)
        return try #require(picture)
    }

    /// Second by second, and the engine looks after each one.
    private func pass(_ seconds: Int, on clock: HeldClock) async throws {
        for _ in 0..<seconds {
            let looks = clock.looks
            clock.time += 1
            try #require(await NativeEngineFixtures.wait(10) { clock.looks > looks + 1 })
        }
    }

    /// All it can take before the clock runs is there, and the engine has looked since.
    private func settled(_ screen: Screen, _ clock: HeldClock) async throws {
        try #require(await NativeEngineFixtures.wait(10) { screen.taken > 0 && !screen.isReadyForMoreMediaData })
        try await pass(1, on: clock)
    }

    private func onScreen() -> (NativeEnginePlayer, Screen, HeldClock) {
        let engine = NativeEnginePlayer(muted: true), screen = Screen(), clock = HeldClock()
        engine.machineClock = { clock.look() }
        engine.attachVideoRenderer(screen)
        return (engine, screen, clock)
    }

    @Test func theFirstPictureStartsTheClockOnce() async throws {
        let (engine, screen, clock) = onScreen()
        defer { engine.close() }
        await engine.open(try await NativeEngineFixtures.input(Self.film))
        try await settled(screen, clock)
        #expect(engine.state == .buffering, "no picture yet: \(engine.diagnostics)")
        screen.show(try picture())
        #expect(await NativeEngineFixtures.wait(5) { engine.state == .playing }, "\(engine.diagnostics)")
        // Away from the display and back a screen can be empty. A film that has begun is not kept waiting for that.
        screen.show(nil)
        engine.pause()
        engine.play()
        #expect(engine.state == .playing, "\(engine.diagnostics)")

        screen.show(try picture())
        engine.seek(to: 4)
        try await settled(screen, clock)
        #expect(engine.state == .buffering, "the old picture is not the new one: \(engine.diagnostics)")
        screen.show(try picture())
        #expect(await NativeEngineFixtures.wait(5) { engine.state == .playing }, "\(engine.diagnostics)")
    }

    /// A film whose picture never comes plays on without it, five seconds late, and is not kept waiting at every jump.
    @Test(arguments: [false, true])
    func aScreenThatStaysAsItIsIsWaitedForOnce(empty: Bool) async throws {
        let (engine, screen, clock) = onScreen()
        defer { engine.close() }
        if !empty { screen.show(try picture()) }
        await engine.open(try await NativeEngineFixtures.input(Self.film))
        try await settled(screen, clock)
        try await pass(3, on: clock)
        #expect(engine.state == .buffering, "four of five seconds: \(engine.diagnostics)")
        try await pass(2, on: clock)
        #expect(engine.state == .playing, "\(engine.diagnostics)")
        engine.seek(to: 4)
        #expect(await NativeEngineFixtures.wait(10) { engine.state == .playing && engine.currentTime > 4 }, "\(engine.diagnostics)")
        // Once it shows something new it is waited for again.
        screen.show(try picture())
        engine.seek(to: 2)
        try await settled(screen, clock)
        #expect(engine.state == .buffering, "\(engine.diagnostics)")
        screen.show(try picture())
        #expect(await NativeEngineFixtures.wait(5) { engine.state == .playing }, "\(engine.diagnostics)")
    }

    /// The five seconds are for a picture that does not come. A decoder that is on its way there gets all the time it needs.
    @Test func aSlowDecoderIsWaitedForAsLongAsItGetsOn() async throws {
        let (engine, screen, clock) = onScreen()
        defer { engine.close() }
        screen.limit.withLock { $0 = 0 }
        await engine.open(try await NativeEngineFixtures.input(Self.film), at: 8.3)
        // 199 pictures to decode first: here 20 of them in four seconds, 36 s in all. A film that gets nothing at all fails after 25.
        for taken in stride(from: 20, through: 180, by: 20) {
            screen.limit.withLock { $0 = taken }
            try #require(await NativeEngineFixtures.wait(10) { screen.taken == taken }, "\(engine.diagnostics)")
            try await pass(4, on: clock)
            #expect(engine.state == .buffering, "after \(taken) pictures: \(engine.diagnostics)")
        }
        // It takes no more, and nothing is on it.
        try await pass(2, on: clock)
        #expect(engine.state == .playing, "\(engine.diagnostics)")
    }

    @Test func nothingIsWaitedForWhereNoPictureCanCome() async throws {
        let engine = NativeEnginePlayer(muted: true), clock = HeldClock()
        engine.machineClock = { clock.look() }
        defer { engine.close() }
        await engine.open(try await NativeEngineFixtures.input(Self.film))
        #expect(await NativeEngineFixtures.wait(10) { engine.state == .playing }, "outside of a window: \(engine.diagnostics)")

        // An episode that ends before the place asked for has no picture there.
        engine.attachVideoRenderer(Screen())
        engine.setPresentationEnd(3)
        engine.seek(to: 5)
        #expect(await NativeEngineFixtures.wait(10) { engine.state == .ended }, "past the last picture: \(engine.diagnostics)")
    }

    /// Paused, the film is ready before its picture is there. Play pressed in between waits for it, after a jump and after a paused
    /// start.
    @Test(arguments: [false, true])
    func playPressedBeforeThePictureIsThereWaitsForIt(atTheStart: Bool) async throws {
        let (engine, screen, clock) = onScreen()
        defer { engine.close() }
        await engine.open(try await NativeEngineFixtures.input(Self.film), at: atTheStart ? 8.3 : 0, autoplay: false)
        try #require(await NativeEngineFixtures.wait(10) { engine.state == .paused }, "\(engine.diagnostics)")
        if !atTheStart {
            engine.seek(to: 8.3)
            try #require(await NativeEngineFixtures.wait(10) { engine.state == .paused }, "\(engine.diagnostics)")
        }
        engine.play()
        #expect(engine.state == .buffering)
        try await settled(screen, clock)
        #expect(engine.state == .buffering, "\(engine.diagnostics)")
        // Pause is not kept waiting for a picture.
        engine.pause()
        #expect(await NativeEngineFixtures.wait(5) { engine.state == .paused }, "\(engine.diagnostics)")
        engine.play()
        screen.show(try picture())
        #expect(await NativeEngineFixtures.wait(5) { engine.state == .playing }, "\(engine.diagnostics)")
        #expect(abs(engine.currentTime - 8.3) < 1, "\(engine.currentTime)")
    }
}
