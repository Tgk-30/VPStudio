#if os(visionOS)
import AVFoundation
import CoreMedia
import CoreVideo
import IOSurface
import os
import QuartzCore

private let logger = Logger(subsystem: "com.vpstudio", category: "KSCinemaFrameBridge")

/// Mirrors VPStudio Player's presented pictures into an
/// `AVSampleBufferVideoRenderer`, so RealityKit's `VideoMaterial(videoRenderer:)`
/// can show the title on the VPStudio Cinema screen (and the window's stereo
/// screen). The session stays the clock and the audio output: each picture is
/// enqueued for immediate display when the window renderer shows it.
@MainActor
final class KSCinemaFrameBridge {
    private(set) var renderer: AVSampleBufferVideoRenderer?
    var hasPublishedFrame: Bool { publisher.hasPublishedFrame }
    var droppedFrames: Int { publisher.droppedFrames }
    private let publisher = RoomFramePublisher()
    #if DEBUG
    /// Tests: every picture prepared for this screen, whichever session it is from.
    func observePublishedSources(_ observer: (@Sendable (CVPixelBuffer) -> Void)?) {
        publisher.observePublishedSources(observer)
    }
    #endif

    /// Frame-packed 3D: each frame is tagged so RealityKit shows the two eye
    /// views in stereo. Nil shows the picture as it is.
    var packing: StereoFramePacking? {
        didSet { if packing != oldValue { publisher.setPacking(packing) } }
    }

    var isActive: Bool { renderer != nil }

    /// Starts a new surface and hands it to `onReady` at once. A renderer
    /// that isn't attached to a VideoMaterial yet never reports itself ready
    /// for data, so waiting for a first accepted frame would never finish.
    func start(onReady: @escaping () -> Void) {
        stop()
        let renderer = AVSampleBufferVideoRenderer()
        self.renderer = renderer
        publisher.begin(renderer: renderer, packing: packing)
        onReady()
    }

    func stop() {
        publisher.end()
        renderer = nil
    }

    /// Mirrors the session's picture. The session keeps playing on the
    /// window's renderer (system decode, HDR and Dolby Vision, synchronised
    /// with sound); each new picture it shows is pushed to the screen as it
    /// appears. A RealityKit renderer joined to the playback clock showed only
    /// its first frame.
    @discardableResult
    func attach(to session: VPPlaybackSession, onReady: @escaping () -> Void) -> Bool {
        if nativeTarget === session, nativeMirror != nil, isActive { return true }
        if isFrozen, isActive {
            // The same film, opened again: the screen keeps its renderer, and
            // the old picture on it, until the new session's first one.
            isFrozen = false
            nativeTarget = session
            startNativeMirror(session)
            return true
        }
        detach()
        start(onReady: onReady)
        nativeTarget = session
        startNativeMirror(session)
        return true
    }

    /// Stops following the session and leaves its last picture on the screen,
    /// for the session that `attach` brings next.
    func freeze() {
        guard isActive, nativeMirror != nil else { return }
        rotationRefresh?.invalidate()
        rotationRefresh = nil
        nativeMirror?.stop()
        nativeMirror = nil
        isFrozen = true
    }

    private var isFrozen = false
    private weak var nativeTarget: VPPlaybackSession?
    private var nativeMirror: RoomNativeMirror?
    private var rotationRefresh: Timer?

    /// The pictures are read and pushed on the mirror's own thread. On the
    /// main thread, every busy SwiftUI or RealityKit update in the room held
    /// the screen on an old picture.
    private func startNativeMirror(_ session: VPPlaybackSession) {
        publisher.setRotation(session.pictureRotation)
        nativeMirror = RoomNativeMirror(source: session.displayedPictureRenderer, publisher: publisher,
                                        processing: session.frameEffects.processing, held: session.heldStill)
        // A recording's rotation is a property of the file: a cheap check is enough.
        rotationRefresh = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let session = self.nativeTarget else { return }
                self.publisher.setRotation(session.pictureRotation)
            }
        }
    }

    func detach() {
        rotationRefresh?.invalidate()
        rotationRefresh = nil
        nativeMirror?.stop()
        nativeMirror = nil
        nativeTarget = nil
        isFrozen = false
        stop()
    }

    func enqueue(_ pixelBuffer: CVPixelBuffer, time: CMTime) {
        publisher.publish(pixelBuffer, time: time)
    }

    /// Wraps a decoded frame for immediate display, tagged as stereo when a
    /// packing is given. The format description is reused while the frame
    /// shape, pixel format, colour description and packing stay the same.
    nonisolated static func sampleBuffer(_ pixelBuffer: CVPixelBuffer, time: CMTime, packing: StereoFramePacking? = nil,
                                         cache: inout CMVideoFormatDescription?) -> CMSampleBuffer? {
        if cache == nil || !Self.reuses(cache!, for: pixelBuffer, packing: packing) {
            var description: CMVideoFormatDescription?
            if let packing {
                description = packing.formatDescription(for: pixelBuffer)
            } else if CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer,
                                                                   formatDescriptionOut: &description) != noErr {
                return nil
            }
            guard description != nil else { return nil }
            cache = description
        }
        guard let format = cache else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time.isValid ? time : .zero,
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer,
                                                       formatDescription: format, sampleTiming: &timing,
                                                       sampleBufferOut: &sample) == noErr, let sample else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dictionary, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        NativeEngineFrameMetadata.attachDynamicData(from: pixelBuffer, to: sample)
        return sample
    }

    nonisolated private static func reuses(_ description: CMVideoFormatDescription, for pixelBuffer: CVPixelBuffer,
                                           packing: StereoFramePacking?) -> Bool {
        // Size alone misses e.g. an HLG → PQ transition in packed video.
        StereoFramePacking.tagged(in: description) == packing?.arrangement
            && NativeEngineFrameMetadata.matches(description, imageBuffer: pixelBuffer)
    }
}

/// The room renderer and everything a frame needs on its way there: the
/// stereo packing, the recording's rotation, the reused format description
/// and the counters. Usable from any thread; the main thread starts and
/// stops it, and pictures arrive on `RoomNativeMirror`'s thread (tests and
/// `enqueue` may publish from the main thread).
final class RoomFramePublisher: @unchecked Sendable {
    private struct State {
        var renderer: AVSampleBufferVideoRenderer?
        var packing: StereoFramePacking?
        var rotation = 0
        var formatDescription: CMVideoFormatDescription?
        var hasPublishedFrame = false
        var droppedFrames = 0
        /// Bumped by every begin and end, so a mirror that read a picture for
        /// one renderer can't push it into the next room's.
        var generation: UInt64 = 0
    }
    private let lock = NSLock()
    private var state = State()
    private let rotator = NativePictureRotator()

    private func withState<T>(_ body: (inout State) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&state)
    }

    var hasPublishedFrame: Bool { withState { $0.hasPublishedFrame } }
    var droppedFrames: Int { withState { $0.droppedFrames } }
    var rotation: Int { withState { $0.rotation } }
    /// The current renderer's generation, for `publish(_:time:applyingRotation:generation:)`.
    var generation: UInt64 { withState { $0.generation } }

    #if DEBUG
    /// Tests: each picture `publish` prepares for the current renderer (after
    /// rotation and eye order, before the renderer's own acceptance). Called
    /// under the publisher's lock, so it must not call back into it.
    private var sourceObserver: (@Sendable (CVPixelBuffer) -> Void)?
    func observePublishedSources(_ observer: (@Sendable (CVPixelBuffer) -> Void)?) { withState { _ in sourceObserver = observer } }
    #endif

    @discardableResult
    func begin(renderer: AVSampleBufferVideoRenderer, packing: StereoFramePacking?) -> UInt64 {
        withState { state in
            let generation = state.generation &+ 1
            state = State(renderer: renderer, packing: packing, generation: generation)
            return generation
        }
    }

    func end() {
        let renderer = withState { state -> AVSampleBufferVideoRenderer? in
            defer { state = State(packing: state.packing, generation: state.generation &+ 1) }
            return state.renderer
        }
        renderer?.flush()
    }

    func setPacking(_ packing: StereoFramePacking?) {
        withState {
            guard $0.packing != packing else { return }
            $0.packing = packing
            $0.formatDescription = nil
        }
    }

    func setRotation(_ rotation: Int) { withState { $0.rotation = rotation } }

    /// Turns the picture upright and swaps the eyes when needed, then queues
    /// it for immediate display. Frames the renderer can't take are dropped.
    /// A `generation` other than the current one is a picture read for an
    /// earlier renderer: it is ignored, checked under the same lock as the
    /// renderer swap.
    func publish(_ source: CVPixelBuffer, time: CMTime, applyingRotation: Bool = false,
                 generation: UInt64? = nil, generatedStereo: Bool = false) {
        withState { state in
            guard let renderer = state.renderer, generation.map({ $0 == state.generation }) ?? true else { return }
            guard !generatedStereo || (state.packing == nil && state.rotation == 0) else { return }
            let packing = generatedStereo ? StereoFramePacking(.sideBySide, isHalf: false) : state.packing
            var pixelBuffer = source
            if applyingRotation, state.rotation != 0 {
                guard let upright = rotator.rotate(pixelBuffer, clockwise: state.rotation) else {
                    state.droppedFrames += 1
                    return
                }
                pixelBuffer = upright
            }
            if let packing, packing.rightEyeFirst {
                guard let swapped = rotator.swapEyes(pixelBuffer, sideBySide: packing.arrangement == .sideBySide) else {
                    state.droppedFrames += 1
                    return
                }
                pixelBuffer = swapped
            }
            if let packing, packing.singleEye {
                guard let single = rotator.duplicateFirstEye(pixelBuffer, sideBySide: packing.arrangement == .sideBySide) else {
                    state.droppedFrames += 1
                    return
                }
                pixelBuffer = single
            }
            #if DEBUG
            sourceObserver?(pixelBuffer)
            #endif
            if renderer.status == .failed {
                logger.error("Cinema renderer failed; flushing")
                renderer.flush()
            }
            guard renderer.isReadyForMoreMediaData else {
                state.droppedFrames += 1
                return
            }
            guard let sample = KSCinemaFrameBridge.sampleBuffer(pixelBuffer, time: time, packing: packing,
                                                                cache: &state.formatDescription) else {
                state.droppedFrames += 1
                return
            }
            renderer.enqueue(sample)
            state.hasPublishedFrame = true
        }
    }
}

/// Polls the native engine's window renderer for the picture it shows and
/// pushes each new one into the room, on a dedicated thread with its own
/// display link. The playback clock is the window renderer's timebase.
final class RoomNativeMirror: NSObject, @unchecked Sendable {
    private let source: AVSampleBufferVideoRenderer
    private let publisher: RoomFramePublisher
    /// The renderer this mirror feeds. A tick that passed its stop check just
    /// before the room changed still can't reach the next renderer.
    private let generation: UInt64
    private var thread: Thread?
    // Touched only on the mirror thread.
    private var link: CADisplayLink?
    private var lastPicture: CVPixelBuffer?
    private var lastSurface: IOSurfaceID?
    private let processing: FrameProcessing?
    /// A frame step's held picture: the room shows it instead of the
    /// candidates the step presents on the way to its final picture.
    private let held: HeldFrameStepPicture?
    private var lastRevision: UInt64 = 0
    private var lastOffer: TimeInterval = 0
    private var stats: RoomMirrorStats
    private var display = DisplayRate()
    private let report: @Sendable (String) -> Void
    private let stopLock = NSLock()
    private var isStopped = false
    private var stopped: Bool {
        stopLock.lock()
        defer { stopLock.unlock() }
        return isStopped
    }

    init(source: AVSampleBufferVideoRenderer, publisher: RoomFramePublisher, generation: UInt64? = nil,
         processing: FrameProcessing? = nil, held: HeldFrameStepPicture? = nil,
         report: @escaping @Sendable (String) -> Void = { PlaybackTrace.emit("room mirror \($0)") }) {
        self.report = report
        self.processing = processing
        self.held = held
        self.source = source
        self.publisher = publisher
        self.generation = generation ?? publisher.generation
        stats = RoomMirrorStats(refusedBefore: publisher.droppedFrames)
        super.init()
        let thread = Thread { [weak self] in self?.run() }
        thread.name = "com.vpstudio.room-frame-mirror"
        thread.qualityOfService = .userInteractive
        self.thread = thread
        thread.start()
    }

    private func run() {
        guard !stopped else { return }
        let link = CADisplayLink(target: RoomMirrorLinkTarget(self), selector: #selector(RoomMirrorLinkTarget.tick(_:)))
        link.add(to: .current, forMode: .common)
        // A port keeps the run loop waiting between ticks instead of spinning.
        RunLoop.current.add(NSMachPort(), forMode: .default)
        self.link = link
        while !stopped {
            _ = autoreleasepool { RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.25)) }
        }
        link.invalidate()
        self.link = nil
        lastPicture = nil
        lastSurface = nil
    }

    func stop() {
        stopLock.lock()
        isStopped = true
        stopLock.unlock()
        processing?.seek()
        thread = nil
    }

    fileprivate func tick(_ link: CADisplayLink) {
        guard !stopped else { return }
        if let line = display.note(link.timestamp) { report("\(line) room opened") }
        let start = RoomMirrorStats.now()
        var mirrored = false
        // Each read can hand back a new buffer object for the same picture
        // (24 fps showed up as 60 pushes a second); compare what it shows.
        let stamp = processing?.stamp
        let refresh = stamp.map { !$0.rendering && $0.revision != lastRevision } ?? false
        // A renderer not yet on its screen refuses pictures. A paused picture
        // appears once, so offer it again a few times a second until the
        // renderer takes one: a Swap Eyes or a new room while paused begins a
        // new renderer, which otherwise stayed black until playback resumed.
        let now = ProcessInfo.processInfo.systemUptime
        let offerAgain = lastPicture != nil && !publisher.hasPublishedFrame && now - lastOffer >= 0.1
        if offerAgain { lastOffer = now }
        if let picture = held?.picture ?? source.displayedPixelBuffer(), picture !== lastPicture || refresh || offerAgain {
            lastPicture = picture
            let surface = CVPixelBufferGetIOSurface(picture).map { IOSurfaceGetID($0.takeUnretainedValue()) }
            if surface == nil || surface != lastSurface || refresh || offerAgain {
                lastSurface = surface
                if refresh { lastRevision = stamp?.revision ?? 0 }
                let time = CMTimebaseGetTime(source.timebase)
                // Even when idle, honour a pending stereo stop and reject
                // pictures read before a layout change.
                if let processing, let stamp {
                    processing.submit(FramePicture(buffer: picture, time: time), epoch: stamp.epoch) {
                        [publisher, generation] frame in
                        publisher.publish(frame.buffer, time: frame.time, applyingRotation: true,
                                          generation: generation, generatedStereo: frame.sideBySide)
                    }
                } else {
                    publisher.publish(picture, time: time, applyingRotation: true, generation: generation)
                }
                mirrored = true
            }
        }
        if let summary = stats.record(tickStart: start, end: RoomMirrorStats.now(), linkTimestamp: link.timestamp,
                                      linkDuration: link.duration, mirrored: mirrored,
                                      refused: publisher.droppedFrames) {
            report(summary)
        }
    }
}

/// CADisplayLink retains its target; this breaks the cycle with the mirror.
private final class RoomMirrorLinkTarget: NSObject {
    private weak var mirror: RoomNativeMirror?
    init(_ mirror: RoomNativeMirror) { self.mirror = mirror }
    @objc func tick(_ link: CADisplayLink) { mirror?.tick(link) }
}

/// Room-playback timing, summarised in the playback trace every few seconds:
/// display-link ticks, pictures mirrored, time spent per tick, and late ticks
/// (a tick more than 1.5 frames after the previous one: the mirror's thread
/// was busy, so the room screen held a picture too long). `frames/s` counts
/// pictures offered; `refused` says how many of them the room did not take.
struct RoomMirrorStats: Sendable {
    static let interval: UInt64 = 5_000_000_000
    var ticks = 0, frames = 0, late = 0
    var busy: UInt64 = 0, longest: UInt64 = 0
    private var windowStart: UInt64 = 0
    private var lastTimestamp: CFTimeInterval = 0
    private var refusedBefore: Int

    init(refusedBefore: Int = 0) { self.refusedBefore = refusedBefore }

    static func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    /// Returns a summary once per interval, then starts a new one. `refused`
    /// is a running total, read only when a summary is due.
    mutating func record(tickStart: UInt64, end: UInt64, linkTimestamp: CFTimeInterval, linkDuration: CFTimeInterval,
                         mirrored: Bool, refused: @autoclosure () -> Int? = nil) -> String? {
        if windowStart == 0 { windowStart = tickStart }
        ticks += 1
        if mirrored { frames += 1 }
        let spent = end &- tickStart
        busy &+= spent
        longest = max(longest, spent)
        if lastTimestamp > 0, linkDuration > 0, linkTimestamp - lastTimestamp > linkDuration * 1.5 { late += 1 }
        lastTimestamp = linkTimestamp
        guard end &- windowStart >= Self.interval else { return nil }
        let seconds = Double(end &- windowStart) / 1e9
        var summary = String(format: "ticks/s=%.1f frames/s=%.1f late=%d avgTick=%.0fus maxTick=%.0fus",
                             Double(ticks) / seconds, Double(frames) / seconds, late,
                             ticks > 0 ? Double(busy) / Double(ticks) / 1000 : 0, Double(longest) / 1000)
        let total = refused()
        // A new screen counts from nothing again.
        if let total { summary += " refused=\(total >= refusedBefore ? total - refusedBefore : total)" }
        self = RoomMirrorStats(refusedBefore: total ?? 0)
        return summary
    }
}
#endif
