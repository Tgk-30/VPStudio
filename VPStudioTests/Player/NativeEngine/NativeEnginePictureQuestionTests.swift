import AVFoundation
import os
import Testing
@testable import VPStudio

/// The renderer is asked which picture is on screen away from the main thread. The question must have ended before the
/// renderer is flushed or taken away.
@Suite("Questions to the video renderer")
@MainActor
struct NativeEnginePictureQuestionTests {
    /// Writes down the order in which the renderer is asked and flushed.
    private final class Renderer: AVSampleBufferVideoRenderer, @unchecked Sendable {
        let steps = OSAllocatedUnfairLock(initialState: [String]())
        func note(_ step: String) { steps.withLock { $0.append(step) } }
        override func flush(removingDisplayedImage: Bool, completionHandler handler: (@Sendable () -> Void)? = nil) {
            note("flush")
            super.flush(removingDisplayedImage: removingDisplayedImage, completionHandler: handler)
        }
    }

    /// A question that is under way when this returns and goes on for another 0.3 s.
    private func ask(_ engine: NativeEnginePlayer, _ renderer: Renderer) throws {
        let isAsking = DispatchSemaphore(value: 0)
        let synchronizer = engine.synchronizer
        engine.askVideoRenderer { asked in
            renderer.note(asked === renderer ? "asked" : "asked another")
            isAsking.signal()
            Thread.sleep(forTimeInterval: 0.3)
            renderer.note(synchronizer.renderers.contains { $0 === renderer } ? "answered" : "answered when taken away")
        }
        try #require(isAsking.wait(timeout: .now() + 5) == .success)
    }

    @Test func aCloseWaitsForTheQuestionBeforeItFlushes() throws {
        let engine = NativeEnginePlayer(muted: true), renderer = Renderer()
        engine.attachVideoRenderer(renderer)
        try ask(engine, renderer)
        engine.close()
        #expect(renderer.steps.withLock { $0 } == ["asked", "answered", "flush"])
    }

    /// The picture moves to a room, and back to the window.
    @Test func aChangeOfScreenWaitsForTheQuestionBeforeItTakesTheRendererAway() throws {
        let engine = NativeEnginePlayer(muted: true), renderer = Renderer(), room = Renderer()
        engine.attachVideoRenderer(renderer)
        try ask(engine, renderer)
        engine.attachVideoRenderer(room)
        #expect(renderer.steps.withLock { $0 } == ["asked", "answered"])
        try ask(engine, room)
        engine.attachVideoRenderer(engine.displayLayer.sampleBufferRenderer)
        #expect(room.steps.withLock { $0 } == ["asked", "answered"])
        engine.close()
    }
}
