#if os(visionOS)
import AVFoundation
import CoreMedia
import CoreVideo
import os
import QuartzCore

private let logger = Logger(subsystem: "com.vpstudio", category: "APMPInjector")

/// Injects spatial-video metadata into frames from an `AVPlayer` item so that
/// an `AVSampleBufferVideoRenderer` (used by RealityKit `VideoMaterial`) and an
/// `AVSampleBufferDisplayLayer` (used in the PlayerView window) both receive
/// properly-tagged sample buffers for side-by-side or over-under 3D content.
///
/// ## Stereo Tagging
/// Each sample buffer's format description includes `ProjectionKind`,
/// `ViewPackingKind`, `HasLeftStereoEyeView`, `HasRightStereoEyeView`, and
/// `HeroEye` extensions matching the configured `Mode`. This tells the
/// visionOS spatial compositor how to present the two eye views.
///
/// ## Buffer Isolation
/// The renderer and display layer each receive their own `CMSampleBuffer`
/// instance (backed by the same pixel buffer). This prevents one consumer's
/// lifecycle from affecting the other.
@MainActor
final class APMPInjector {
    enum Mode: Sendable { case sideBySide, overUnder }

    private(set) var isActive = false
    private(set) var hasPublishedFrame = false
    private var presentationReadyCallback: (() -> Void)?

    /// One-shot notification for the first frame successfully submitted to an
    /// APMP presentation surface. Registering after the first frame invokes the
    /// callback immediately, so callers cannot miss the readiness transition.
    /// Replacing the callback before readiness replaces the previous observer.
    var onPresentationReady: (() -> Void)? {
        get { presentationReadyCallback }
        set {
            guard !isReadyForPresentation else {
                presentationReadyCallback = nil
                newValue?()
                return
            }
            presentationReadyCallback = newValue
        }
    }

    var isReadyForPresentation: Bool {
        APMPFramePublishingPolicy.isPresentationReady(
            isActive: isActive,
            hasPublishedFrame: hasPublishedFrame
        )
    }
    private(set) var videoRenderer: AVSampleBufferVideoRenderer?
    private(set) var displayLayer: AVSampleBufferDisplayLayer?

    private var displayLink: CADisplayLink?
    private var videoOutput: AVPlayerItemVideoOutput?
    private weak var weakPlayer: AVPlayer?
    /// Strong reference to the player item that owns our `videoOutput`.
    /// Stored directly so `stop()` can reliably remove the output even if the
    /// player's `currentItem` has changed since `start()`.
    private var trackedItem: AVPlayerItem?

    @MainActor deinit {
        stop()
    }

    /// `rightEyeFirst`: the file stores the right eye's view first; its halves
    /// are swapped so RealityKit's first view is the left eye.
    func start(player: AVPlayer, mode: Mode, rightEyeFirst: Bool = false) {
        stop()
        guard let item = player.currentItem else { return }
        weakPlayer = player
        trackedItem = item

        // Preserve the decoder's native NV12/P010-family output. Forcing BGRA
        // adds a costly 4K color-conversion copy and can collapse HDR metadata.
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        item.add(output)
        videoOutput = output

        let renderer = AVSampleBufferVideoRenderer()
        videoRenderer = renderer

        let layer = AVSampleBufferDisplayLayer()
        displayLayer = layer

        let target = DisplayLinkTarget(
            output: output,
            renderer: renderer,
            layer: layer,
            mode: mode,
            rightEyeFirst: rightEyeFirst,
            onFirstPublishedFrame: { [weak self] in
                self?.markPresentationReady()
            }
        )
        let link = CADisplayLink(target: target, selector: #selector(DisplayLinkTarget.tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
        isActive = true
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        if let item = trackedItem, let output = videoOutput {
            item.remove(output)
        }
        videoOutput = nil
        trackedItem = nil
        weakPlayer = nil
        videoRenderer?.flush()
        videoRenderer = nil
        displayLayer?.sampleBufferRenderer.flush()
        displayLayer = nil
        presentationReadyCallback = nil
        hasPublishedFrame = false
        isActive = false
    }

    private func markPresentationReady() {
        guard isActive, !hasPublishedFrame else { return }
        hasPublishedFrame = true
        let callback = presentationReadyCallback
        presentationReadyCallback = nil
        callback?()
    }

    /// Flushes both presentation surfaces immediately, dropping any queued
    /// sample buffers. Call at the start of an immersive dismissal so no stale
    /// stereo frames linger while the scene tears down (and so a large 4K
    /// SBS/OU queue is released promptly rather than at `stop()` time).
    func flushRenderers() {
        videoRenderer?.flush()
        displayLayer?.sampleBufferRenderer.flush()
    }

#if DEBUG
    func _testMarkPresentationReady() {
        markPresentationReady()
    }
#endif

    nonisolated static func stereoMetadataExtensions(for mode: APMPInjector.Mode) -> [String: Any] {
        // CoreMedia's own keys: a hand-typed "HeroStereoEye" was silently ignored.
        var extensions: [String: Any] = [
            kCMFormatDescriptionExtension_ProjectionKind as String: kCMFormatDescriptionProjectionKind_Rectilinear as String,
            kCMFormatDescriptionExtension_HasLeftStereoEyeView as String: true,
            kCMFormatDescriptionExtension_HasRightStereoEyeView as String: true,
            kCMFormatDescriptionExtension_HeroEye as String: kCMFormatDescriptionHeroEye_Left as String
        ]

        switch mode {
        case .sideBySide:
            extensions[kCMFormatDescriptionExtension_ViewPackingKind as String] = kCMFormatDescriptionViewPackingKind_SideBySide as String
        case .overUnder:
            extensions[kCMFormatDescriptionExtension_ViewPackingKind as String] = kCMFormatDescriptionViewPackingKind_OverUnder as String
        }

        return extensions
    }
}

enum APMPFramePublishingPolicy {
    static func isPresentationReady(isActive: Bool, hasPublishedFrame: Bool) -> Bool {
        isActive && hasPublishedFrame
    }

    static func shouldEnqueueRendererBuffer(status: OSStatus, hasBuffer: Bool, isReadyForMoreMediaData: Bool) -> Bool {
        status == noErr && hasBuffer && isReadyForMoreMediaData
    }

    static func shouldEnqueueLayerBuffer(status: OSStatus, hasBuffer: Bool, isReadyForMoreMediaData: Bool) -> Bool {
        status == noErr && hasBuffer && isReadyForMoreMediaData
    }
}

enum APMPStereoFormatCachePolicy {
    static func shouldReuseFormatDescription(
        cachedWidth: Int,
        cachedHeight: Int,
        cachedMode: APMPInjector.Mode?,
        cachedPixelFormat: OSType = 0,
        cachedMetadataHash: Int = 0,
        pixelWidth: Int,
        pixelHeight: Int,
        mode: APMPInjector.Mode,
        pixelFormat: OSType = 0,
        metadataHash: Int = 0
    ) -> Bool {
        cachedWidth == pixelWidth
            && cachedHeight == pixelHeight
            && cachedMode == mode
            && cachedPixelFormat == pixelFormat
            && cachedMetadataHash == metadataHash
    }

    static func resetStateAfterFormatDescriptionFailure() -> (
        width: Int,
        height: Int,
        mode: APMPInjector.Mode?,
        pixelFormat: OSType,
        metadataHash: Int
    ) {
        (width: 0, height: 0, mode: nil, pixelFormat: 0, metadataHash: 0)
    }
}

enum APMPSampleTimingPolicy {
    static func timingInfo(for itemTime: CMTime) -> CMSampleTimingInfo {
        CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: itemTime,
            decodeTimeStamp: .invalid
        )
    }
}

enum APMPStereoFormatDescriptionFactory {
    static func make(
        pixelFormat: OSType,
        width: Int,
        height: Int,
        mode: APMPInjector.Mode,
        propagatedExtensions: [String: Any] = [:]
    ) -> (status: OSStatus, description: CMVideoFormatDescription?) {
        guard width > 0, height > 0 else {
            return (kCMFormatDescriptionError_InvalidParameter, nil)
        }

        var extensions = propagatedExtensions
        extensions.merge(APMPInjector.stereoMetadataExtensions(for: mode)) { _, stereoValue in
            stereoValue
        }
        var description: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(
            allocator: nil,
            codecType: CMVideoCodecType(pixelFormat),
            width: Int32(width),
            height: Int32(height),
            extensions: extensions as CFDictionary,
            formatDescriptionOut: &description
        )
        return (status, description)
    }
}

// MARK: - CADisplayLink trampoline (avoids retain cycle)

/// `NSObject` subclass used as the `CADisplayLink` target.
/// Holds strong references to the output and renderers so they survive even if
/// `APMPInjector` is stopped and released during a tick. This object is pinned
/// to the main actor because `CADisplayLink` runs on the main run loop.
@MainActor
private final class DisplayLinkTarget: NSObject {
    let output: AVPlayerItemVideoOutput
    let renderer: AVSampleBufferVideoRenderer
    let layer: AVSampleBufferDisplayLayer
    let mode: APMPInjector.Mode
    let rightEyeFirst: Bool
    private lazy var eyeSwapper = NativePictureRotator()
    private let onFirstPublishedFrame: () -> Void
    private var didPublishFirstFrame = false

    /// Cached stereo format description. Built once on first frame to avoid
    /// re-creating it every tick.
    private var stereoFormatDesc: CMVideoFormatDescription?
    private var cachedWidth: Int = 0
    private var cachedHeight: Int = 0
    private var cachedMode: APMPInjector.Mode? = nil
    private var cachedPixelFormat: OSType = 0
    private var cachedMetadataHash: Int = 0

    init(
        output: AVPlayerItemVideoOutput,
        renderer: AVSampleBufferVideoRenderer,
        layer: AVSampleBufferDisplayLayer,
        mode: APMPInjector.Mode,
        rightEyeFirst: Bool = false,
        onFirstPublishedFrame: @escaping () -> Void = {}
    ) {
        self.output = output
        self.renderer = renderer
        self.layer = layer
        self.mode = mode
        self.rightEyeFirst = rightEyeFirst
        self.onFirstPublishedFrame = onFirstPublishedFrame
    }

    @objc func tick(_ link: CADisplayLink) {
        // Use link.timestamp (current vsync) rather than targetTimestamp
        // (next vsync prediction) for accurate current-frame sampling.
        let itemTime = output.itemTime(forHostTime: link.timestamp)
        guard output.hasNewPixelBuffer(forItemTime: itemTime),
              let pixelBuffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil)
        else { return }
        injectFrame(pixelBuffer: pixelBuffer, itemTime: itemTime)
    }

#if DEBUG
    func _testInjectFrame(pixelBuffer: CVPixelBuffer, itemTime: CMTime) {
        injectFrame(pixelBuffer: pixelBuffer, itemTime: itemTime)
    }

    func _testStereoFormatDescription(for pixelBuffer: CVPixelBuffer) -> CMVideoFormatDescription? {
        stereoFormatDescription(for: pixelBuffer)
    }
#endif

    private func injectFrame(pixelBuffer source: CVPixelBuffer, itemTime: CMTime) {
        let layerRenderer = layer.sampleBufferRenderer
        guard let pixelBuffer = rightEyeFirst ? eyeSwapper.swapEyes(source, sideBySide: mode == .sideBySide) : source
        else { return }

        // Recover a faulted surface before sampling: a `.failed` renderer drops
        // every subsequent enqueue silently, so flush BOTH queues to resume
        // decoding cleanly (a single pixel buffer backs both consumers).
        if renderer.status == .failed || layerRenderer.status == .failed {
            renderer.flush()
            layerRenderer.flush()
        }

        let formatDesc = stereoFormatDescription(for: pixelBuffer)
        guard let formatDesc else { return }

        let timingInfo = APMPSampleTimingPolicy.timingInfo(for: itemTime)
        var didPublish = false

        // Apply backpressure to EACH consumer independently: only build and
        // enqueue a sample buffer for a renderer that is ready for more media
        // data. Unconditionally enqueuing into a renderer that has fallen behind
        // grows its queue without bound — on 4K SBS/OU stereo (two large sample
        // buffers per frame) that is a memory blowup. Dropping this consumer's
        // frame when it is not ready keeps memory flat; the other consumer is
        // unaffected because each holds its own CMSampleBuffer (P1-IM-002).
        if renderer.isReadyForMoreMediaData {
            var mutableTiming = timingInfo
            var rendererBuffer: CMSampleBuffer?
            let rendererStatus = CMSampleBufferCreateReadyWithImageBuffer(
                allocator: nil,
                imageBuffer: pixelBuffer,
                formatDescription: formatDesc,
                sampleTiming: &mutableTiming,
                sampleBufferOut: &rendererBuffer
            )
            if APMPFramePublishingPolicy.shouldEnqueueRendererBuffer(
                status: rendererStatus,
                hasBuffer: rendererBuffer != nil,
                isReadyForMoreMediaData: renderer.isReadyForMoreMediaData
            ), let rendererBuffer {
                renderer.enqueue(rendererBuffer)
                didPublish = true
            }
        }

        if layerRenderer.isReadyForMoreMediaData {
            var mutableTiming = timingInfo
            var layerBuffer: CMSampleBuffer?
            let layerStatus = CMSampleBufferCreateReadyWithImageBuffer(
                allocator: nil,
                imageBuffer: pixelBuffer,
                formatDescription: formatDesc,
                sampleTiming: &mutableTiming,
                sampleBufferOut: &layerBuffer
            )
            if APMPFramePublishingPolicy.shouldEnqueueLayerBuffer(
                status: layerStatus,
                hasBuffer: layerBuffer != nil,
                isReadyForMoreMediaData: layerRenderer.isReadyForMoreMediaData
            ), let layerBuffer {
                layerRenderer.enqueue(layerBuffer)
                didPublish = true
            }
        }

        if didPublish, !didPublishFirstFrame {
            didPublishFirstFrame = true
            onFirstPublishedFrame()
        }
    }

    /// Returns a `CMVideoFormatDescription` with stereo packing extensions
    /// matching the configured `mode`. Cached after the first call and
    /// invalidated if the pixel buffer dimensions change.
    private func stereoFormatDescription(for pixelBuffer: CVPixelBuffer) -> CMVideoFormatDescription? {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let pixelFormat = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let propagatedAttachments = CVBufferCopyAttachments(pixelBuffer, .shouldPropagate)
        let propagatedExtensions = propagatedAttachments as? [String: Any] ?? [:]
        let metadataHash = propagatedAttachments.map { Int(CFHash($0)) } ?? 0

        if let cached = stereoFormatDesc,
           APMPStereoFormatCachePolicy.shouldReuseFormatDescription(
               cachedWidth: cachedWidth,
               cachedHeight: cachedHeight,
               cachedMode: cachedMode,
               cachedPixelFormat: cachedPixelFormat,
               cachedMetadataHash: cachedMetadataHash,
               pixelWidth: width,
               pixelHeight: height,
               mode: mode,
               pixelFormat: pixelFormat,
               metadataHash: metadataHash
           ) {
            return cached
        }

        cachedWidth = width
        cachedHeight = height
        cachedMode = mode
        cachedPixelFormat = pixelFormat
        cachedMetadataHash = metadataHash

        let result = APMPStereoFormatDescriptionFactory.make(
            pixelFormat: pixelFormat,
            width: width,
            height: height,
            mode: mode,
            propagatedExtensions: propagatedExtensions
        )
        let status = result.status
        let desc = result.description

        if status == noErr {
            stereoFormatDesc = desc
        } else {
            // Reset caches so the next frame retries from scratch.
            let reset = APMPStereoFormatCachePolicy.resetStateAfterFormatDescriptionFailure()
            stereoFormatDesc = nil
            cachedWidth = reset.width
            cachedHeight = reset.height
            cachedMode = reset.mode
            cachedPixelFormat = reset.pixelFormat
            cachedMetadataHash = reset.metadataHash
            logger.warning(
                "Failed to create stereo format description: OSStatus \(status), \(width)x\(height)"
            )
        }
        return desc
    }
}

#if DEBUG
@MainActor
final class APMPDisplayLinkTargetTestHarness {
    private let target: DisplayLinkTarget

    var videoRenderer: AVSampleBufferVideoRenderer {
        target.renderer
    }

    init(mode: APMPInjector.Mode) {
        target = DisplayLinkTarget(
            output: AVPlayerItemVideoOutput(outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            ]),
            renderer: AVSampleBufferVideoRenderer(),
            layer: AVSampleBufferDisplayLayer(),
            mode: mode
        )
    }

    func stereoFormatDescription(for pixelBuffer: CVPixelBuffer) -> CMVideoFormatDescription? {
        target._testStereoFormatDescription(for: pixelBuffer)
    }

    func injectFrame(pixelBuffer: CVPixelBuffer, itemTime: CMTime) {
        target._testInjectFrame(pixelBuffer: pixelBuffer, itemTime: itemTime)
    }
}
#endif
#endif
