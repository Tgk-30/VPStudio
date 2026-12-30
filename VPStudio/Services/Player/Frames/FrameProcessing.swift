import CoreMedia
import CoreVideo
import Foundation

struct FrameSize: Equatable, Sendable {
    let width: Int
    let height: Int

    init(_ width: Int, _ height: Int) {
        self.width = width
        self.height = height
    }

    init(_ buffer: CVPixelBuffer) {
        self.init(CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer))
    }
}

/// Immutable after delivery. The frame and its attachments stay retained through GPU completion.
struct FramePicture: @unchecked Sendable {
    let buffer: CVPixelBuffer
    let time: CMTime
    var sideBySide = false
}

enum FrameProcessingError: String, Error, Sendable {
    case unsupported = "AI upscaling isn’t supported on this device."
    case simulator = "AI upscaling isn’t available in the simulator."
    case size = "AI upscaling isn’t available at this video size."
    case room = "AI upscaling is available only in the movie window."
    case smallWindow = "The picture already fits this window without upscaling."
    case signal = "The original picture is needed to preserve its colour or format."
    case changed = "Picture processing stopped because the video format changed."
    case unavailable = "Estimated depth isn’t available for this video."
    case failed = "Picture processing stopped. The original picture is playing."
    case overloaded = "Picture processing turned off to keep playback smooth."
    case memory = "Picture processing turned off to free up memory."
    case hot = "Picture processing turned off because the device is getting warm."
}

struct FrameSignal: Equatable, Sendable {
    let size: FrameSize
    let format: OSType

    /// No tone mapping, range conversion, cropped sources or reconstruction of HDR metadata.
    init?(_ buffer: CVPixelBuffer) {
        let format = CVPixelBufferGetPixelFormatType(buffer)
        guard [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
               kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_32BGRA].contains(format),
              CVPixelBufferGetIOSurface(buffer) != nil,
              !CVBufferHasAttachment(buffer, kCVImageBufferMasteringDisplayColorVolumeKey),
              !CVBufferHasAttachment(buffer, kCVImageBufferContentLightLevelInfoKey),
              !CVBufferHasAttachment(buffer, kCMSampleAttachmentKey_HDR10PlusPerFrameData) else { return nil }
        if let transfer = CVBufferCopyAttachment(buffer, kCVImageBufferTransferFunctionKey, nil) as? String,
           ![kCVImageBufferTransferFunction_ITU_R_709_2, kCVImageBufferTransferFunction_sRGB,
             kCVImageBufferTransferFunction_SMPTE_240M_1995].contains(where: { $0 as String == transfer }) {
            return nil
        }
        let size = FrameSize(buffer)
        guard size.width > 0, size.height > 0, size.width.isMultiple(of: 2), size.height.isMultiple(of: 2),
              CVImageBufferGetCleanRect(buffer) == CGRect(x: 0, y: 0, width: size.width, height: size.height)
        else { return nil }
        self.format = format
        self.size = size
    }

    static func copyAttachments(from source: CVPixelBuffer, to target: CVPixelBuffer) {
        CVBufferRemoveAllAttachments(target)
        for mode in [CVAttachmentMode.shouldPropagate, .shouldNotPropagate] {
            if let attachments = CVBufferCopyAttachments(source, mode) {
                CVBufferSetAttachments(target, attachments, mode)
            }
        }
        // A full-frame aperture on the old raster would crop the new one.
        if FrameSize(source) != FrameSize(target) {
            CVBufferRemoveAttachment(target, kCVImageBufferCleanApertureKey)
            CVBufferRemoveAttachment(target, kCVImageBufferPreferredCleanApertureKey)
        }
    }
}

/// A pool per processor/raster. Do not accumulate surfaces if the renderer stops returning them.
final class FramePool {
    private let pool: CVPixelBufferPool

    init(_ attributes: [String: Any]) throws {
        var result: CVPixelBufferPool?
        guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &result) == kCVReturnSuccess,
              let result else { throw FrameProcessingError.failed }
        pool = result
    }

    func take(maximum: Int = 6) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let limit = [kCVPixelBufferPoolAllocationThresholdKey: maximum] as CFDictionary
        guard CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limit, &buffer) == kCVReturnSuccess,
              let buffer else { throw FrameProcessingError.overloaded }
        CVBufferRemoveAllAttachments(buffer)
        return buffer
    }
}

protocol FrameDepthProviding: Sendable {
    func estimate(_ picture: FramePicture) async throws -> FrameDepth
}

protocol FrameSynthesizing: Sendable {
    func stereo(_ picture: FramePicture, depth: FrameDepth?, strength: Float) async throws -> FramePicture
}

protocol FrameScaling: Sendable {
    func scale(_ picture: FramePicture, target: FrameSize) async throws -> FramePicture
}

/// Only the mirror uses this processor. The decoder, synchronizer and window's underlying
/// layer never wait for inference, a scaler session, a Metal command or a display surface.
final class FrameProcessing: @unchecked Sendable {
    enum Effect: Sendable {
        case depth(any FrameDepthProviding, any FrameSynthesizing)
        case upscale(FrameUpscaling)
    }
    /// A cheap synchronous SDR stage on the mirror thread. Return a fresh, complete
    /// raster in the same format, or the original for identity. Never mutate the source.
    typealias PicturePreparation = @Sendable (CVPixelBuffer) -> CVPixelBuffer
    typealias Deliver = @Sendable (FramePicture) -> Void
    typealias Stopped = @Sendable (FrameProcessingError) -> Void
    private struct Run {
        let effect: Effect
        let signal: FrameSignal
        let stopped: Stopped
        var ready: (@Sendable () -> Void)?
        var strength: Float
        var depth: FrameDepth?
        var requested: TimeInterval?
        var received: TimeInterval?
        var started: TimeInterval?
        var late = 0
        var hasOutput = false
        var neutralPool: FramePool?
    }

    private let lock = NSLock()
    private var run: Run?
    // A failure is reported to the main actor. Do not send mono into the
    // still-stereo surface until the owner acknowledges it with close/start.
    private var awaitingDepthStop = false
    private var preparation: PicturePreparation?
    private var generation: UInt64 = 0
    private var serial: UInt64 = 0
    private var revision: UInt64 = 0
    var stamp: (active: Bool, revision: UInt64, epoch: UInt64, rendering: Bool) {
        lock.withLock { (run != nil || preparation != nil, revision, generation, render != nil) }
    }
    // A cancelled worker keeps its slot until the underlying device call has returned.
    private var inference: Task<Void, Never>?
    private var render: Task<Void, Never>?
    private let now: @Sendable () -> TimeInterval

    init(now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
    }

    deinit {
        inference?.cancel()
        render?.cancel()
    }

    func start(_ effect: Effect, signal: FrameSignal, strength: Float = 0.35,
               ready: @escaping @Sendable () -> Void = {}, stopped: @escaping Stopped) {
        lock.withLock {
            invalidate()
            revision &+= 1
            awaitingDepthStop = false
            run = Run(effect: effect, signal: signal, stopped: stopped, ready: ready, strength: strength)
        }
    }

    func setStrength(_ strength: Float) {
        lock.withLock {
            guard run != nil else { return }
            run?.strength = strength
            revision &+= 1
        }
    }

    func setPicturePreparation(_ stage: PicturePreparation?) {
        lock.withLock {
            preparation = stage
            revision &+= 1
            resetHistory()
        }
    }

    func seek() {
        lock.withLock { resetHistory() }
    }

    private func resetHistory() {
        invalidate()
        if let old = run {
            run = Run(effect: old.effect, signal: old.signal, stopped: old.stopped, ready: old.ready, strength: old.strength,
                      neutralPool: old.neutralPool)
        }
    }

    func close(keepingPreparation: Bool = false) {
        lock.withLock {
            if !keepingPreparation, preparation != nil {
                preparation = nil
                revision &+= 1
            }
            if run != nil || awaitingDepthStop { revision &+= 1 }
            awaitingDepthStop = false
            invalidate()
            run = nil
        }
    }

    private func invalidate() {
        generation &+= 1
        inference?.cancel()
        render?.cancel()
    }

    private func fail(_ reason: FrameProcessingError) {
        revision &+= 1
        if case .depth = run?.effect { awaitingDepthStop = true }
        let stopped = run?.stopped
        invalidate()
        run = nil
        stopped?(reason)
    }

    /// Called on the single mirror thread. The sink only enqueues to the publisher.
    /// Never enqueue a late completion over a newer picture or across a seek.
    func submit(_ source: FramePicture, epoch expected: UInt64? = nil, deliver: @escaping Deliver) {
        let (stage, ticket) = lock.withLock { (preparation, generation) }
        guard expected == nil || expected == ticket else { return }
        let picture = preparePicture(source, with: stage)
        var fallback: (number: UInt64, pool: FramePool?)?
        lock.withLock {
            guard ticket == generation, !awaitingDepthStop else { return }
            guard var current = run else { deliver(picture); return }
            guard FrameSignal(picture.buffer) == current.signal else {
                fail(.changed)
                if !awaitingDepthStop { deliver(picture) }
                return
            }
            serial &+= 1
            let instant = now()
            let age = instant - (current.started ?? instant)
            let warming = current.started == nil
            if warming { current.started = instant }
            let epoch = generation
            if case let .depth(provider, _) = current.effect {
                // Give cold model loading more time than a warm prediction.
                if inference != nil, let requested = current.requested,
                   instant - requested > (current.received == nil ? 5 : 0.85) {
                    fail(.overloaded)
                    return
                }
                if inference == nil, instant - (current.requested ?? -.infinity) >= 0.10 {
                    current.requested = instant
                    let previous = current.depth
                    inference = Task.detached(priority: .userInitiated) { [weak self] in
                        do {
                            try Task.checkCancellation()
                            let map = try await provider.estimate(picture).smoothed(after: previous)
                            self?.finishDepth(map, epoch: epoch)
                        } catch {
                            self?.finishDepth(nil, epoch: epoch)
                        }
                    }
                }
            }
            let busy = render != nil
            if busy {
                current.late += 1
                if (current.hasOutput && current.late >= 6) || (!current.hasOutput && age > 3) {
                    fail(.overloaded)
                    if !awaitingDepthStop { deliver(picture) }
                    return
                }
            }
            run = current
            if warming || busy {
                switch current.effect {
                case .depth: fallback = (serial, current.neutralPool)
                case .upscale: deliver(picture)
                }
            }
            guard !busy else { return }
            let number = serial
            render = Task.detached(priority: .high) { [weak self, current] in
                do {
                    try Task.checkCancellation()
                    let result: FramePicture
                    switch current.effect {
                    case let .depth(_, renderer):
                        result = try await renderer.stereo(picture, depth: current.depth, strength: current.strength)
                        let size = current.signal.size
                        guard result.sideBySide, FrameSize(result.buffer) == FrameSize(size.width * 2, size.height),
                              CVPixelBufferGetPixelFormatType(result.buffer) == current.signal.format
                        else { throw FrameProcessingError.failed }
                    case let .upscale(plan):
                        result = try await plan.process(picture)
                    }
                    self?.finishRender(result, epoch: epoch, number: number, warming: warming,
                                       ready: !result.sideBySide || current.depth != nil, deliver: deliver)
                } catch {
                    self?.finishRender(picture, epoch: epoch, number: number, warming: warming,
                                       failure: error as? FrameProcessingError ?? .failed, deliver: deliver)
                }
            }
        }

        // Never hold the state lock during allocation or row copies. A seek,
        // switch or close during the copy invalidates it just like a GPU job.
        guard let fallback else { return }
        do {
            let pool = try fallback.pool ?? FrameStereo.eyePool(for: picture.buffer)
            let pair = try FrameStereo.neutral(picture, pool: pool)
            lock.withLock {
                guard generation == ticket, serial == fallback.number else { return }
                run?.neutralPool = pool
                deliver(pair)
            }
        } catch {
            lock.withLock {
                guard generation == ticket, serial == fallback.number else { return }
                fail(error as? FrameProcessingError ?? .failed)
            }
        }
    }

    /// The only pre-stage. Depth inference, synthesis and scaling all see its result.
    private func preparePicture(_ source: FramePicture, with stage: PicturePreparation?) -> FramePicture {
        guard let stage, FrameSignal(source.buffer) != nil else { return source }
        let result = stage(source.buffer)
        guard result !== source.buffer, FrameSize(result) == FrameSize(source.buffer),
              CVPixelBufferGetPixelFormatType(result) == CVPixelBufferGetPixelFormatType(source.buffer)
        else { return source }
        FrameSignal.copyAttachments(from: source.buffer, to: result)
        return FramePicture(buffer: result, time: source.time)
    }

    private func finishDepth(_ depth: FrameDepth?, epoch: UInt64) {
        lock.withLock {
            inference = nil
            guard epoch == generation else {
                if run?.started != nil { revision &+= 1 }
                return
            }
            guard let depth else { fail(.unavailable); return }
            // A paused source may not produce another surface after warm-up.
            if run?.depth == nil { revision &+= 1 }
            run?.depth = depth
            run?.received = now()
        }
    }

    private func finishRender(_ picture: FramePicture, epoch: UInt64, number: UInt64, warming: Bool,
                              ready: Bool = false, failure: FrameProcessingError? = nil, deliver: Deliver) {
        lock.withLock {
            render = nil
            guard epoch == generation else {
                if run?.started != nil { revision &+= 1 }
                return
            }
            if let failure { fail(failure) }
            guard number == serial, !awaitingDepthStop else { return }
            if warming {
                // A paused window needs a fresh poll once the scaler is warm.
                // Depth has a separate first-map refresh in finishDepth.
                if ready { revision &+= 1 }
                return
            }
            run?.late = 0
            run?.hasOutput = true
            deliver(picture)
            if ready {
                run?.ready?()
                run?.ready = nil
            }
        }
    }
}
