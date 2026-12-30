#if os(visionOS)
import AVFoundation
import CoreMedia
import CoreVideo
import Testing
@testable import VPStudio

@Suite("VPStudio Player frames on the Cinema screen")
@MainActor
struct KSCinemaFrameBridgeTests {
    private func frame(_ width: Int, _ height: Int, format: OSType = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        #expect(CVPixelBufferCreate(nil, width, height, format, attributes, &buffer) == kCVReturnSuccess)
        return try #require(buffer)
    }

    @Test func framesBecomeImmediateSamplesAndReuseTheirFormat() throws {
        var cache: CMVideoFormatDescription?
        let first = try #require(KSCinemaFrameBridge.sampleBuffer(try frame(1920, 1080), time: CMTime(value: 1, timescale: 24), cache: &cache))
        let format = try #require(cache)
        _ = try #require(KSCinemaFrameBridge.sampleBuffer(try frame(1920, 1080), time: CMTime(value: 2, timescale: 24), cache: &cache))
        #expect(cache === format)
        let attachments = try #require(CMSampleBufferGetSampleAttachmentsArray(first, createIfNecessary: false) as? [[CFString: Any]])
        #expect(attachments.first?[kCMSampleAttachmentKey_DisplayImmediately] as? Bool == true)
        #expect(CMSampleBufferGetPresentationTimeStamp(first) == CMTime(value: 1, timescale: 24))

        // A new shape (for example after a source switch) gets a new description.
        _ = try #require(KSCinemaFrameBridge.sampleBuffer(try frame(1280, 720), time: .invalid, cache: &cache))
        #expect(cache !== format)
        #expect(CMVideoFormatDescriptionGetDimensions(try #require(cache)).width == 1280)
    }

    @Test func publishesTheRendererAtOnceAndStopsCleanly() throws {
        let bridge = KSCinemaFrameBridge()
        var published = 0
        bridge.start { published += 1 }
        #expect(bridge.isActive && published == 1)
        // Unattached renderers may refuse data; frames are dropped, never queued.
        for index in 0..<3 { bridge.enqueue(try frame(640, 360), time: CMTime(value: CMTimeValue(index), timescale: 30)) }
        #expect(bridge.hasPublishedFrame || bridge.droppedFrames == 3)
        bridge.detach()
        #expect(!bridge.isActive && bridge.renderer == nil && bridge.droppedFrames == 0)
        bridge.enqueue(try frame(640, 360), time: .zero)
        #expect(published == 1 && !bridge.hasPublishedFrame)
    }

    /// A room mirrors VPStudio Player's session: one renderer per attach,
    /// reused while the same session stays attached, released on detach.
    @Test func aRoomMirrorsTheSessionAndLetsGo() async throws {
        let session = VPPlaybackSession(muted: true)
        defer { session.shutdown() }
        session.prepare(.init(stream: .nativeLocal(try NativeEngineFixtures.url("NativeMediaTwoEpisodes.mkv")), autoplay: true))
        let bridge = KSCinemaFrameBridge()
        var ready = 0
        #expect(bridge.attach(to: session) { ready += 1 })
        let renderer = try #require(bridge.renderer)
        #expect(ready == 1 && bridge.isActive)
        #expect(bridge.attach(to: session) { ready += 1 })
        #expect(bridge.renderer === renderer && ready == 1, "the same session keeps its screen")
        let other = VPPlaybackSession(muted: true)
        #expect(bridge.attach(to: other) { ready += 1 })
        #expect(bridge.renderer !== renderer && ready == 2, "a new session gets a new screen")
        bridge.detach()
        #expect(bridge.renderer == nil && !bridge.isActive)
        other.shutdown()
    }

    /// A film that is closed and opened again keeps its screen: the frozen
    /// bridge publishes nothing, and the next session goes on in the same
    /// renderer. After a detach a frozen bridge is like any other.
    @Test func aFrozenScreenKeepsItsRendererForTheNextSession() async throws {
        let first = VPPlaybackSession(muted: true), second = VPPlaybackSession(muted: true)
        defer { first.shutdown(); second.shutdown() }
        let bridge = KSCinemaFrameBridge()
        var ready = 0
        bridge.freeze()
        #expect(!bridge.isActive, "nothing to freeze")
        #expect(bridge.attach(to: first) { ready += 1 })
        let renderer = try #require(bridge.renderer)
        bridge.freeze()
        #expect(bridge.isActive && bridge.renderer === renderer)
        #expect(bridge.attach(to: second) { ready += 1 })
        #expect(bridge.renderer === renderer && ready == 1, "no new screen for the same film")
        bridge.freeze()
        bridge.detach()
        #expect(bridge.renderer == nil)
        #expect(bridge.attach(to: second) { ready += 1 })
        #expect(bridge.renderer !== renderer && ready == 2)
        bridge.detach()
    }
}
#endif
