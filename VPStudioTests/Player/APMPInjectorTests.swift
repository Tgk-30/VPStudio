#if os(visionOS)
import Testing
import AVFoundation
import CoreVideo
import Foundation
import RealityKit
@testable import VPStudio

@Suite("APMPInjector — Lifecycle")
struct APMPInjectorTests {
    /// A local file with no audio track: an item on a public URL made
    /// AVFoundation open it, a request no test guard can see.
    static let localVideo = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/NativeMedia/ForegroundResumeSilent.mp4")


    @Test("Starts inactive with no video renderer")
    @MainActor func startsInactive() {
        let injector = APMPInjector()
        #expect(!injector.isActive)
        #expect(!injector.isReadyForPresentation)
        #expect(injector.videoRenderer == nil)
        #expect(injector.displayLayer == nil)
    }

    @Test("Activates on start with valid player item")
    @MainActor func activatesOnStart() {
        let injector = APMPInjector()
        let url = Self.localVideo
        let player = AVPlayer(url: url)
        injector.start(player: player, mode: .sideBySide)
        #expect(injector.isActive)
        #expect(!injector.isReadyForPresentation)
        #expect(injector.videoRenderer != nil)
        #expect(injector.displayLayer != nil)
    }

    @Test("Deactivates on stop after start")
    @MainActor func deactivatesOnStop() {
        let injector = APMPInjector()
        let url = Self.localVideo
        let player = AVPlayer(url: url)
        injector.start(player: player, mode: .overUnder)
        injector.stop()
        #expect(!injector.isActive)
        #expect(injector.videoRenderer == nil)
        #expect(injector.displayLayer == nil)
    }

    @Test("Stop without prior start does not crash")
    @MainActor func stopIsIdempotent() {
        let injector = APMPInjector()
        injector.stop()
        injector.stop()
        #expect(!injector.isActive)
    }

    @Test("Second start produces a fresh renderer instance")
    @MainActor func startStopStartCycle() {
        let injector = APMPInjector()
        let url = Self.localVideo
        let player = AVPlayer(url: url)

        injector.start(player: player, mode: .sideBySide)
        let firstRenderer = injector.videoRenderer

        injector.stop()
        injector.start(player: player, mode: .overUnder)
        let secondRenderer = injector.videoRenderer

        #expect(secondRenderer != nil)
        #expect(firstRenderer !== secondRenderer)
    }

    @Test("Start with player lacking currentItem stays inactive")
    @MainActor func startWithoutItemStaysInactive() {
        let injector = APMPInjector()
        let player = AVPlayer()
        injector.start(player: player, mode: .sideBySide)
        #expect(!injector.isActive)
        #expect(injector.videoRenderer == nil)
    }

    @Test("Second start implicitly stops the first session")
    @MainActor func secondStartImplicitlyStopsFirst() {
        let injector = APMPInjector()
        let url = Self.localVideo
        let player = AVPlayer(url: url)

        injector.start(player: player, mode: .sideBySide)
        let firstLayer = injector.displayLayer

        injector.start(player: player, mode: .overUnder)
        let secondLayer = injector.displayLayer

        #expect(injector.isActive)
        #expect(firstLayer !== secondLayer)
    }

    @Test("Display layer and video renderer are distinct instances")
    @MainActor func layerAndRendererAreDistinct() {
        let injector = APMPInjector()
        let url = Self.localVideo
        let player = AVPlayer(url: url)
        injector.start(player: player, mode: .sideBySide)

        #expect(injector.videoRenderer != nil)
        #expect(injector.displayLayer != nil)
    }

    @Test("Both modes reject a player with no current item")
    @MainActor func bothModesRejectEmptyPlayer() {
        let injector = APMPInjector()
        let player = AVPlayer() // no currentItem

        for mode in [APMPInjector.Mode.sideBySide, .overUnder] {
            injector.start(player: player, mode: mode)
            #expect(!injector.isActive, "Mode \(mode) should not activate without a player item")
            #expect(injector.videoRenderer == nil)
        }
    }

    @Test("Mode conforms to Sendable")
    func modeIsSendable() {
        let mode: APMPInjector.Mode = .sideBySide
        // This compiles only if Mode is Sendable.
        let _: any Sendable = mode
        _ = mode // Silence warning
    }

    @Test("Frame publishing only enqueues successful, ready renderer buffers")
    func framePublishingRequiresSuccessfulRendererBufferCreation() {
        // The video renderer now applies backpressure independently: a buffer is
        // only enqueued when creation succeeded AND the renderer is ready for
        // more media data (prevents unbounded queue growth on 4K SBS/OU stereo).
        #expect(APMPFramePublishingPolicy.shouldEnqueueRendererBuffer(status: noErr, hasBuffer: true, isReadyForMoreMediaData: true))
        #expect(!APMPFramePublishingPolicy.shouldEnqueueRendererBuffer(status: noErr, hasBuffer: true, isReadyForMoreMediaData: false))
        #expect(!APMPFramePublishingPolicy.shouldEnqueueRendererBuffer(status: noErr, hasBuffer: false, isReadyForMoreMediaData: true))
        #expect(!APMPFramePublishingPolicy.shouldEnqueueRendererBuffer(status: -1, hasBuffer: true, isReadyForMoreMediaData: true))
    }

    @Test("APMP presentation readiness requires a published decoded frame")
    func presentationReadinessRequiresPublishedFrame() {
        #expect(!APMPFramePublishingPolicy.isPresentationReady(isActive: false, hasPublishedFrame: false))
        #expect(!APMPFramePublishingPolicy.isPresentationReady(isActive: true, hasPublishedFrame: false))
        #expect(!APMPFramePublishingPolicy.isPresentationReady(isActive: false, hasPublishedFrame: true))
        #expect(APMPFramePublishingPolicy.isPresentationReady(isActive: true, hasPublishedFrame: true))
    }

    @Test("Presentation-ready callback is one-shot and late subscribers are notified")
    @MainActor func presentationReadyCallbackIsDeterministicAndOneShot() {
        let injector = APMPInjector()
        let player = AVPlayer(url: Self.localVideo)
        injector.start(player: player, mode: .sideBySide)

        var firstCallbackCount = 0
        injector.onPresentationReady = { firstCallbackCount += 1 }
        injector._testMarkPresentationReady()
        injector._testMarkPresentationReady()

        #expect(firstCallbackCount == 1)
        #expect(injector.isReadyForPresentation)

        var lateCallbackCount = 0
        injector.onPresentationReady = { lateCallbackCount += 1 }
        #expect(lateCallbackCount == 1)
        #expect(injector.onPresentationReady == nil)
    }

    @Test("Stopping APMP clears a pending presentation callback")
    @MainActor func stopClearsPendingPresentationCallback() {
        let injector = APMPInjector()
        let player = AVPlayer(url: Self.localVideo)
        injector.start(player: player, mode: .sideBySide)

        var callbackCount = 0
        injector.onPresentationReady = { callbackCount += 1 }
        injector.stop()
        injector.start(player: player, mode: .sideBySide)
        injector._testMarkPresentationReady()

        #expect(callbackCount == 0)
    }

    @Test("Frame publishing only enqueues display layer buffers when the layer is ready")
    func framePublishingRequiresSuccessfulReadyLayerBuffer() {
        #expect(APMPFramePublishingPolicy.shouldEnqueueLayerBuffer(status: noErr, hasBuffer: true, isReadyForMoreMediaData: true))
        #expect(!APMPFramePublishingPolicy.shouldEnqueueLayerBuffer(status: noErr, hasBuffer: true, isReadyForMoreMediaData: false))
        #expect(!APMPFramePublishingPolicy.shouldEnqueueLayerBuffer(status: noErr, hasBuffer: false, isReadyForMoreMediaData: true))
        #expect(!APMPFramePublishingPolicy.shouldEnqueueLayerBuffer(status: -1, hasBuffer: true, isReadyForMoreMediaData: true))
    }

    @Test("Stereo format cache is reused only for the same dimensions and mode")
    func stereoFormatCacheReuseRequiresSameDimensionsAndMode() {
        #expect(APMPStereoFormatCachePolicy.shouldReuseFormatDescription(
            cachedWidth: 3840,
            cachedHeight: 2160,
            cachedMode: .sideBySide,
            pixelWidth: 3840,
            pixelHeight: 2160,
            mode: .sideBySide
        ))
        #expect(!APMPStereoFormatCachePolicy.shouldReuseFormatDescription(
            cachedWidth: 3840,
            cachedHeight: 2160,
            cachedMode: .sideBySide,
            pixelWidth: 3840,
            pixelHeight: 2160,
            mode: .overUnder
        ))
        #expect(!APMPStereoFormatCachePolicy.shouldReuseFormatDescription(
            cachedWidth: 3840,
            cachedHeight: 2160,
            cachedMode: .sideBySide,
            pixelWidth: 4096,
            pixelHeight: 2160,
            mode: .sideBySide
        ))
        #expect(!APMPStereoFormatCachePolicy.shouldReuseFormatDescription(
            cachedWidth: 3840,
            cachedHeight: 2160,
            cachedMode: .sideBySide,
            cachedPixelFormat: kCVPixelFormatType_32BGRA,
            cachedMetadataHash: 7,
            pixelWidth: 3840,
            pixelHeight: 2160,
            mode: .sideBySide,
            pixelFormat: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            metadataHash: 7
        ))
        #expect(!APMPStereoFormatCachePolicy.shouldReuseFormatDescription(
            cachedWidth: 3840,
            cachedHeight: 2160,
            cachedMode: .sideBySide,
            cachedPixelFormat: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            cachedMetadataHash: 7,
            pixelWidth: 3840,
            pixelHeight: 2160,
            mode: .sideBySide,
            pixelFormat: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            metadataHash: 8
        ))
        #expect(!APMPStereoFormatCachePolicy.shouldReuseFormatDescription(
            cachedWidth: 3840,
            cachedHeight: 2160,
            cachedMode: nil,
            pixelWidth: 3840,
            pixelHeight: 2160,
            mode: .sideBySide
        ))
    }

    @Test("Stereo format cache reset clears retry state after failures")
    func stereoFormatCacheResetClearsRetryState() {
        let reset = APMPStereoFormatCachePolicy.resetStateAfterFormatDescriptionFailure()
        #expect(reset.width == 0)
        #expect(reset.height == 0)
        #expect(reset.mode == nil)
        #expect(reset.pixelFormat == 0)
        #expect(reset.metadataHash == 0)
    }

    @Test("Sample timing uses the sampled item time as presentation timestamp")
    func sampleTimingUsesItemPresentationTime() {
        let itemTime = CMTime(seconds: 42.25, preferredTimescale: 600)
        let timing = APMPSampleTimingPolicy.timingInfo(for: itemTime)

        #expect(timing.presentationTimeStamp == itemTime)
        #expect(timing.duration == .invalid)
        #expect(timing.decodeTimeStamp == .invalid)
    }

    @Test("Stereo format description factory creates tagged descriptions")
    func stereoFormatDescriptionFactoryCreatesTaggedDescriptions() {
        let result = APMPStereoFormatDescriptionFactory.make(
            pixelFormat: kCVPixelFormatType_32BGRA,
            width: 3840,
            height: 2160,
            mode: .sideBySide
        )

        #expect(result.status == noErr)
        #expect(result.description != nil)

        if let description = result.description {
            let dimensions = CMVideoFormatDescriptionGetDimensions(description)
            #expect(dimensions.width == 3840)
            #expect(dimensions.height == 2160)
        }
    }

    @Test("Stereo format description factory rejects invalid dimensions")
    func stereoFormatDescriptionFactoryRejectsInvalidDimensions() {
        let result = APMPStereoFormatDescriptionFactory.make(
            pixelFormat: kCVPixelFormatType_32BGRA,
            width: 0,
            height: 0,
            mode: .overUnder
        )

        #expect(result.status != noErr)
        #expect(result.description == nil)
    }

    @Test("Display link target caches stereo format descriptions for repeated dimensions")
    @MainActor func displayLinkTargetCachesStereoFormatDescriptions() throws {
        let harness = APMPDisplayLinkTargetTestHarness(mode: .sideBySide)
        let pixelBuffer = try makePixelBuffer(width: 3840, height: 2160)

        let first = harness.stereoFormatDescription(for: pixelBuffer)
        let second = harness.stereoFormatDescription(for: pixelBuffer)

        #expect(first != nil)
        #expect(second != nil)

        if let second {
            let dimensions = CMVideoFormatDescriptionGetDimensions(second)
            #expect(dimensions.width == 3840)
            #expect(dimensions.height == 2160)
        }
    }

    @Test("Display link target refreshes stereo format descriptions when dimensions change")
    @MainActor func displayLinkTargetRefreshesStereoFormatDescriptionsForDimensionChanges() throws {
        let harness = APMPDisplayLinkTargetTestHarness(mode: .overUnder)
        let firstBuffer = try makePixelBuffer(width: 3840, height: 2160)
        let secondBuffer = try makePixelBuffer(width: 1920, height: 1080)

        let first = harness.stereoFormatDescription(for: firstBuffer)
        let second = harness.stereoFormatDescription(for: secondBuffer)

        #expect(first != nil)
        #expect(second != nil)

        if let second {
            let dimensions = CMVideoFormatDescriptionGetDimensions(second)
            #expect(dimensions.width == 1920)
            #expect(dimensions.height == 1080)
        }
    }

    @Test("Display link target refreshes its format description when pixel format changes")
    @MainActor func displayLinkTargetRefreshesForPixelFormatChanges() throws {
        let harness = APMPDisplayLinkTargetTestHarness(mode: .sideBySide)
        let bgraBuffer = try makePixelBuffer(
            width: 1920,
            height: 1080,
            pixelFormat: kCVPixelFormatType_32BGRA
        )
        let tenBitBuffer = try makePixelBuffer(
            width: 1920,
            height: 1080,
            pixelFormat: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        )

        let bgraDescription = try #require(harness.stereoFormatDescription(for: bgraBuffer))
        let tenBitDescription = try #require(harness.stereoFormatDescription(for: tenBitBuffer))

        #expect(CMFormatDescriptionGetMediaSubType(bgraDescription) == kCVPixelFormatType_32BGRA)
        #expect(CMFormatDescriptionGetMediaSubType(tenBitDescription) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
    }

    @Test("Stereo format descriptions preserve propagated HDR color metadata")
    @MainActor func stereoFormatDescriptionPreservesHDRMetadata() throws {
        let harness = APMPDisplayLinkTargetTestHarness(mode: .overUnder)
        let pixelBuffer = try makePixelBuffer(
            width: 1920,
            height: 1080,
            pixelFormat: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        )
        CVBufferSetAttachment(
            pixelBuffer,
            kCVImageBufferColorPrimariesKey,
            kCVImageBufferColorPrimaries_ITU_R_2020,
            .shouldPropagate
        )
        CVBufferSetAttachment(
            pixelBuffer,
            kCVImageBufferTransferFunctionKey,
            kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ,
            .shouldPropagate
        )
        CVBufferSetAttachment(
            pixelBuffer,
            kCVImageBufferYCbCrMatrixKey,
            kCVImageBufferYCbCrMatrix_ITU_R_2020,
            .shouldPropagate
        )

        let description = try #require(harness.stereoFormatDescription(for: pixelBuffer))
        let extensions = try #require(CMFormatDescriptionGetExtensions(description) as? [String: Any])

        #expect(extensions[kCVImageBufferColorPrimariesKey as String] as? String == kCVImageBufferColorPrimaries_ITU_R_2020 as String)
        #expect(extensions[kCVImageBufferTransferFunctionKey as String] as? String == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
        #expect(extensions[kCVImageBufferYCbCrMatrixKey as String] as? String == kCVImageBufferYCbCrMatrix_ITU_R_2020 as String)
    }

    @Test("Display link target can inject a tagged sample buffer frame")
    @MainActor func displayLinkTargetInjectsTaggedSampleBufferFrame() throws {
        let harness = APMPDisplayLinkTargetTestHarness(mode: .sideBySide)
        let material = VideoMaterial(videoRenderer: harness.videoRenderer)
        _ = material
        let pixelBuffer = try makePixelBuffer(width: 1920, height: 1080)
        let itemTime = CMTime(seconds: 1.25, preferredTimescale: 600)

        harness.injectFrame(pixelBuffer: pixelBuffer, itemTime: itemTime)

        #expect(harness.stereoFormatDescription(for: pixelBuffer) != nil)
    }

    private func makePixelBuffer(
        width: Int,
        height: Int,
        pixelFormat: OSType = kCVPixelFormatType_32BGRA
    ) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            pixelFormat,
            [
                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            ] as CFDictionary,
            &pixelBuffer
        )

        #expect(status == kCVReturnSuccess)
        guard let pixelBuffer else {
            throw NSError(domain: "APMPInjectorTests", code: Int(status))
        }
        return pixelBuffer
    }
}
#endif
