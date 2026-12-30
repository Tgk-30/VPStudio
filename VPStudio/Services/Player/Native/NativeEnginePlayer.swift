import AVFoundation
import CoreMedia
import Foundation
import Observation
#if os(visionOS)
import UIKit
#endif

/// VPStudio's own playback engine: FFmpeg (LGPL) demux and audio decode,
/// system hardware video decode and HDR presentation, and one system clock
/// (AVSampleBufferRenderSynchronizer) for picture, sound, speed and seeking.
@MainActor @Observable
final class NativeEnginePlayer: PlayerSoundStageTarget {
    enum State: Equatable {
        case idle, opening, buffering, playing, paused, ended
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var currentTime: Double = 0
    private(set) var duration: Double?
    private(set) var info: NativeEnginePipeline.Opened?
    private(set) var baseViewReason: NativeMVCFallback?
    var isPlayingBaseView: Bool { baseViewReason != nil }
    private(set) var rate: Float = 1
    /// Frames handed to the video renderer since the last seek (diagnostics/tests).
    @ObservationIgnored private(set) var enqueuedVideoFrames = 0
    @ObservationIgnored private(set) var enqueuedAudioBuffers = 0

    /// One-line engine snapshot for logs and test failures.
    var diagnostics: String {
        let v = pipeline?.video.level, a = pipeline?.audio.level
        return "state=\(state) t=\(String(format: "%.3f", currentTime)) sync=\(String(format: "%.3f", synchronizer.currentTime().seconds)) "
            + "rate=\(synchronizer.rate) vq=\(v?.count ?? -1)/\(v?.ended ?? false) aq=\(a?.count ?? -1)/\(a?.ended ?? false) "
            + "venq=\(counters.video) aenq=\(counters.audio) vEnd=\(String(format: "%.3f", counters.videoEnd)) "
            + "aEnd=\(String(format: "%.3f", counters.audioEnd)) vr=\(videoRenderer.status.rawValue) ar=\(audioRenderer.status.rawValue) "
            + "vtb=\(String(format: "%.3f", CMTimebaseGetTime(videoRenderer.timebase).seconds))@\(CMTimebaseGetRate(videoRenderer.timebase)) "
            + "vready=\(videoRenderer.isReadyForMoreMediaData) shown=\(videoRenderer.displayedPixelBuffer() != nil)"
    }

    @ObservationIgnored let synchronizer = AVSampleBufferRenderSynchronizer()
    @ObservationIgnored let audioRenderer = AVSampleBufferAudioRenderer()
    @ObservationIgnored private(set) var videoRenderer: AVSampleBufferVideoRenderer
    @ObservationIgnored private let videoFeed = DispatchQueue(label: "VPStudio.native.video", qos: .userInteractive)
    @ObservationIgnored private let audioFeed = DispatchQueue(label: "VPStudio.native.audio", qos: .userInteractive)
    @ObservationIgnored private(set) var pipeline: NativeEnginePipeline?
    @ObservationIgnored private var tick: Timer?
    @ObservationIgnored private var audioPump: DispatchSourceTimer?
    @ObservationIgnored private var wantsPlay = false
    @ObservationIgnored private var seekTarget: Double?
    /// A seek's target while the video renderer is still flushing.
    @ObservationIgnored private var flushPendingTarget: Double?
    /// Paused after a seek: the position the user sees. The renderers' clock
    /// stays where it was until playback starts (see `flushThenRefill`).
    @ObservationIgnored private var heldClock: Double?
    @ObservationIgnored private var flushGeneration: UInt64 = 0
    @ObservationIgnored private var refilledPicture: (generation: UInt64, picture: CVPixelBuffer?)?
    /// Tests can hold the completion independently of the renderer's speed.
    @ObservationIgnored var flushVideo: (AVSampleBufferVideoRenderer, @escaping @Sendable () -> Void) -> Void = {
        renderer, done in renderer.flush(removingDisplayedImage: false) { done() }
    }
    /// What the video renderer says went wrong.
    enum RendererTrouble: Equatable {
        case none, failed(String)
        /// The system took the decoder away, usually because the app left the display. The renderer reports it as a
        /// failure, but only needs a flush and the film again from the picture on screen. `asked`: it said so itself.
        case needsFlush(String, asked: Bool = true)
    }
    /// Tests put a stand-in here.
    @ObservationIgnored var rendererTrouble: @MainActor (AVSampleBufferVideoRenderer) -> RendererTrouble = { renderer in
        guard renderer.status == .failed else { return .none }
        return NativeEnginePlayer.trouble(error: renderer.error, asksForFlush: renderer.requiresFlushToResumeDecoding)
    }
    /// The error is asked too: failure and "needs a flush" do not have to change at the same instant.
    nonisolated static func trouble(error: (any Error)?, asksForFlush: Bool) -> RendererTrouble {
        let reason = error.map { "\($0)" } ?? "video renderer failed"
        let code = error.map { $0 as NSError }
        let interrupted = code?.domain == AVFoundationErrorDomain && code?.code == AVError.Code.operationInterrupted.rawValue
        return asksForFlush || interrupted ? .needsFlush(reason, asked: asksForFlush) : .failed(reason)
    }
    /// Off the display the app gets no decoder: a flush there would only fail again. The app's state, not the player
    /// window's: the system gives decoders to the app, and a film in a room has no window in front. It can say yes too
    /// early; `recoverDecoder` waits then.
    @ObservationIgnored var mayDecode: @MainActor () -> Bool = { NativeEnginePlayer.appStage != "background" }
    private static var appStage: String {
        #if os(visionOS)
        switch UIApplication.shared.applicationState {
        case .active: return "active"
        case .inactive: return "inactive"
        case .background: return "background"
        @unknown default: return "unknown"
        }
        #else
        return "active"
        #endif
    }
    /// The film is without the decoder, or has only just got it back.
    private struct DecoderOutage {
        /// Where the decoder was lost, or where the viewer jumped to since. The clock cannot say it: a renderer may report
        /// its failure only after the film has started again.
        var place: Double
        /// Looks since the last flush that saw nothing wrong, counted from the first picture handed over.
        var goodLooks = 0
        /// Times it was asked for since the app came back to the display.
        var tries = 0
        var lastTry = -TimeInterval.infinity
        var isAway = false
        /// The app has been off the display since the loss.
        var wasAway = false
        /// Since when the film stands or runs again.
        var backSince: TimeInterval?
    }
    @ObservationIgnored private var decoderOutage: DecoderOutage?
    /// The film waits for the decoder, or has only just got it back.
    var isWaitingForDecoder: Bool { decoderOutage != nil }
    /// The last look saw a plain failure.
    @ObservationIgnored private var sawFailure = false
    /// The decoder can come back a moment after the app does.
    nonisolated static let decoderRetryPause: TimeInterval = 1
    /// Tries without the film going on between them: at least 25 s on the display, as long as a stream may stay silent.
    /// Counted, not timed: a slow link and an app that was put to sleep must not use them up.
    nonisolated static let decoderTriesAllowed = 25
    /// The same for a two-view film whose decoder reports a malfunction with the app on the display all the time: that is more
    /// likely a damaged picture, and every try meets it again.
    nonisolated static let decoderTriesForAPicture = 5
    /// Why the film ends then. The failure screen has its own words for it.
    nonisolated static let decoderWithheld = "The system has not given the video decoder back."
    /// The film must stand or run this long before a loss counts as a new one.
    nonisolated static let decoderSettled: TimeInterval = 2
    /// The clock starts after this many good looks, 0.3 s: a renderer that fails again by then is not heard without a picture.
    nonisolated static let decoderProof = 6
    /// Tests listen here.
    @ObservationIgnored var trace: (String) -> Void = { PlaybackTrace.emit($0) }
    @ObservationIgnored private let counters = Counters()
    /// Audio delay in seconds (positive plays sound later), within ±2 s.
    private(set) var audioDelay: Double = 0
    /// True while E-AC-3 plays compressed (Dolby Atmos objects preserved).
    var isPassingThroughAudio: Bool { pipeline?.usesPassthrough ?? false }

    /// The end of what has been read ahead, on the playback clock: the
    /// timeline's buffer bar. Never behind the clock; the duration once the
    /// file has been read to its end.
    /// Seconds of video read ahead of the picture (0 while the source is
    /// still opening), or nil once the file was read to its end.
    var videoReadAhead: Double? {
        guard let pipeline else { return 0 }
        guard !pipeline.video.level.ended else { return nil }
        return (pipeline.videoBufferedUntil ?? currentTime) - currentTime
    }

    var bufferedTime: Double {
        guard let pipeline else { return currentTime }
        let ended = pipeline.video.level.ended && (info?.selectedAudio == nil || pipeline.audio.level.ended)
        let edge = ended ? (duration ?? currentTime) : (pipeline.bufferedUntil ?? currentTime)
        return max(currentTime, duration.map { min($0, edge) } ?? edge)
    }
    let pcmBoost = PlayerPCMBoost()
    @ObservationIgnored private let audioOffset = AudioOffset()
    @ObservationIgnored private let limit = PresentationLimit()

    /// Where presentation stops instead of the end of the file, for one
    /// episode of a combined file. Nothing at or past it is shown or heard,
    /// and playback ends there. nil plays the whole file.
    var presentationEnd: Double? { limit.end }

    /// Takes effect for everything not yet handed to a renderer. Call it
    /// before a seek so the refill obeys the new limit.
    func setPresentationEnd(_ end: Double?) {
        limit.set(end.flatMap { $0.isFinite && $0 > 0 ? $0 : nil })
    }

    /// Read-ahead needed before playback starts or resumes after a stall.
    static let startAudioSeconds = 1.0
    /// Fail (so the caller can re-resolve the link or fall back) when no new
    /// data arrives for this long while waiting. Matches the existing
    /// continuous-playback failover window.
    static let noProgressTimeout: TimeInterval = 25

    /// The window picture. Its renderer is the default video destination;
    /// RealityKit screens attach their own renderer with `attachVideoRenderer`.
    @ObservationIgnored let displayLayer = AVSampleBufferDisplayLayer()

    init(muted: Bool = false) {
        displayLayer.videoGravity = .resizeAspect
        self.videoRenderer = displayLayer.sampleBufferRenderer
        audioRenderer.isMuted = muted
        synchronizer.addRenderer(videoRenderer)
        synchronizer.addRenderer(audioRenderer)
        audioRenderer.audioTimePitchAlgorithm = Self.timePitchAlgorithm(forRate: rate)
        // Stereo is placed on the same stage as surround (the window, or a
        // room's front), as KSMEPlayer placed it.
        audioRenderer.allowedAudioSpatializationFormats = .monoStereoAndMultichannel
        synchronizer.delaysRateChangeUntilHasSufficientMediaData = false
        #if DEBUG
        emptiedWatch = .init(audioRenderer, probe: audioProbe)
        #endif
    }

    // MARK: Subtitles

    /// Whether a subtitle track is on screen (see the pipeline's
    /// `setSubtitlesShown`). Set before `open` for the title's saved choice.
    var showsSubtitles = true {
        didSet { if showsSubtitles != oldValue { pipeline?.setSubtitlesShown(showsSubtitles, tracks: shownSubtitleTracks) } }
    }

    /// Which tracks those are; nil until something was chosen. After a skip only their lines are looked for.
    @ObservationIgnored var shownSubtitleTracks: Set<Int32>? {
        didSet { if shownSubtitleTracks != oldValue { pipeline?.setSubtitlesShown(showsSubtitles, tracks: shownSubtitleTracks) } }
    }

    // MARK: Sound stage

    /// Where this player's sound sits (see `PlayerSoundStage`). Applies to
    /// the audio renderer through the synchronizer.
    func setSoundStage(_ stage: PlayerSoundStage) {
        #if os(visionOS)
        synchronizer.intendedSpatialAudioExperience = stage.experience
        #endif
    }

    // MARK: Opening

    /// Applied when opening the next source; never switch decoders mid-GOP.
    var hardwareDecodingEnabled = true
    /// Tests put a stand-in here before opening.
    @ObservationIgnored var av1Hardware: NativeEnginePipeline.AV1Hardware = { try NativeAV1HardwareDecoder.make($0) }

    /// Opens `input` and starts at `time`. Playback starts once both sides
    /// have enough data (preroll), unless `autoplay` is false.
    /// - Parameter resolveStart: chooses the start from the opened file (its
    ///   chapters and duration) instead of `time`, before anything is read.
    func open(_ input: NativeMediaInput, at time: Double = 0, autoplay: Bool = true,
              preferredAudio: Int32? = nil, limits: NativeEnginePipeline.Limits = .init(),
              selectAudio: NativeEnginePipeline.AudioSelection? = nil,
              resolveStart: ((NativeEnginePipeline.Opened) -> Double)? = nil) async {
        close()
        limit.set(nil)
        state = .opening
        var limits = limits
        if input.readsFromNetwork, limits.videoSecondsAhead == nil {
            limits.videoSecondsAhead = NativeEnginePipeline.Limits.network.videoSecondsAhead
        }
        #if DEBUG
        lookedAtDisplay = false
        #endif
        let pipeline = NativeEnginePipeline(input: input, limits: limits, hardwareDecodingEnabled: hardwareDecodingEnabled,
                                            av1Hardware: av1Hardware)
        pipeline.setPlayhead(time)
        pipeline.setSubtitlesShown(showsSubtitles, tracks: shownSubtitleTracks)
        self.pipeline = pipeline
        do {
            let opened = try await Task.detached(priority: .userInitiated) {
                try pipeline.open(preferredAudio: preferredAudio, selectAudio: selectAudio)
            }.value
            guard self.pipeline === pipeline else { return }
            baseViewReason = pipeline.baseViewReason
            info = opened
            duration = opened.duration
        } catch {
            guard self.pipeline === pipeline else { return }
            fail((error as? NativeSourceFailure)?.localizedDescription
                ?? (error as? NativeDiscSource.Failure)?.errorDescription
                ?? (error as? NativeEngineVideoFormat.Failure)?.errorDescription ?? "\(error)")
            return
        }
        wantsPlay = autoplay
        let start = clamp(info.flatMap { opened in resolveStart?(opened) } ?? time)
        synchronizer.setRate(0, time: CMTime(seconds: start, preferredTimescale: 90_000))
        seekTarget = start
        currentTime = start
        state = .buffering
        pipeline.setPlayhead(start)
        pipeline.start(at: start)
        awaitPicture()
        startFeeding()
        startTicking()
    }

    /// `keepingPicture` leaves the last picture on the layer, for a film that
    /// is opened again at the same place.
    func close(keepingPicture: Bool = false) {
        tick?.invalidate(); tick = nil
        stopFeeding()
        pcmBoost.reset(interrupted: true)
        pipeline?.stop()
        pipeline = nil
        flushGeneration &+= 1
        flushPendingTarget = nil
        heldClock = nil
        seekTarget = nil
        resumingAfterStall = false
        stall = Stall()
        decoderOutage = nil
        refilledPicture = nil
        awaitsPicture = false
        pictureAwaited = nil
        waitedInVain = false
        sawFailure = false
        refilled = false
        soundWasAway = false; missesSound = false
        lastProgress = -1
        counters.reset()
        synchronizer.setRate(0, time: .zero)
        videoFeed.sync { videoRenderer.flush(removingDisplayedImage: !keepingPicture) {} }
        audioFeed.sync { audioRenderer.flush() }
        baseViewReason = nil
        info = nil; duration = nil; currentTime = 0
        state = .idle
    }

    // MARK: Transport

    /// Play does not lead away from a film's end, as in Apple's player; a jump does. It can come late, from a page that
    /// has yet to hear of the end or from the system after an interruption, and must not start the film over. Replay jumps first.
    func play() {
        wantsPlay = true
        if state == .paused { resume() }
    }

    func pause() {
        wantsPlay = false
        // A pending refill still determines when Play may start the clock.
        guard state == .playing else { return }
        synchronizer.rate = 0
        state = .paused
    }

    /// At normal speed the sound is passed through untouched; only another
    /// speed needs the pitch-preserving stretcher. `.spectral` is a phase
    /// vocoder that also processes at 1×, and it was fed one 10.7 ms DTS frame
    /// at a time: static for the whole film on the headset.
    static func timePitchAlgorithm(forRate rate: Float) -> AVAudioTimePitchAlgorithm {
        rate == 1 ? .varispeed : .spectral
    }

    func setRate(_ value: Float) {
        guard value.isFinite, value >= 0.25, value <= 4 else { return }
        let algorithm = Self.timePitchAlgorithm(forRate: value)
        if audioRenderer.audioTimePitchAlgorithm != algorithm { audioRenderer.audioTimePitchAlgorithm = algorithm }
        rate = value
        clockWatch.restart()
        if state == .playing { synchronizer.rate = value }
    }

    func adjacentFrame(_ direction: PlayerPictureTimes.Direction) -> Double? {
        guard state == .paused, let end = presentationEnd ?? duration else { return nil }
        return counters.pictureTimes.adjacent(direction, clock: clockSeconds, firstVisible: counters.firstVisibleTime,
                                              rate: info?.frameRate, end: end)
    }

    /// Consider both the renderer and the read-ahead queue. A paused
    /// renderer need not have accepted the following picture yet.
    func nextFrameTarget() -> Double? {
        guard state == .paused, let end = presentationEnd ?? duration else { return nil }
        let clock = max(clockSeconds, counters.firstVisibleTime ?? 0)
        let known = adjacentFrame(.forward)
        guard let queued = pipeline?.video.nextPicture(after: clock), queued < end else { return known }
        return min(known ?? queued, queued)
    }

    var waitingForNextPicture: Bool {
        state == .paused && !limit.videoReached && pipeline?.video.level.ended == false
    }

    /// Only for an explicit Next Frame action. After a running pause the
    /// screen can be on the picture the clock is in, or one or two pictures
    /// past it (measured: the display is handed pictures up to ~43 ms early
    /// and still shows them after both clocks stop). The displayed buffer has
    /// no PTS, and moving the stopped clock to a picture's time does not
    /// reliably present it, so nothing here is decided by a picture *not*
    /// appearing. Each candidate is shown by a picture-accurate paused seek,
    /// which must put a new surface on screen, and its pixels are compared
    /// with the original: equal means the viewer was already looking at it.
    func forwardStep(before end: Double, from original: CVPixelBuffer) async -> Double? {
        var generation = flushGeneration
        let deadline = ContinuousClock.now + .seconds(noProgressTimeout)
        func valid() -> Bool {
            !Task.isCancelled && generation == flushGeneration && state == .paused && !wantsPlay
        }
        func next() async -> Double? {
            while valid() {
                if let target = nextFrameTarget() { return target < end ? target : nil }
                // Read-ahead and decode already run on their own workers. Wait
                // for a real presentation time, never issue speculative seeks.
                guard waitingForNextPicture, ContinuousClock.now < deadline else { break }
                try? await Task.sleep(for: .milliseconds(25))
            }
            return nil
        }
        // Rate changes propagate to the renderer asynchronously.
        while valid(), CMTimebaseGetRate(videoRenderer.timebase) != 0 {
            guard ContinuousClock.now < deadline else { return nil }
            try? await Task.sleep(for: .milliseconds(10))
        }
        guard let target = await next(), valid() else { return nil }
        // A paused seek presents exactly its target, and a picture the
        // renderer hasn't been given can't be on screen: nothing to resolve.
        guard heldClock == nil, let first = counters.firstVisibleTime, clockSeconds > first,
              adjacentFrame(.forward) == target else { return target }
        var candidate = target
        for _ in 0..<2 {
            guard let shown = await presentPausedPicture(at: candidate, until: deadline) else { return nil }
            generation = flushGeneration
            guard valid() else { return nil }
            let viewerWasOnCandidate = DisplayedPictureProbe.sameContent(original, shown)
            guard let following = await next(), valid() else { return viewerWasOnCandidate ? nil : target }
            if viewerWasOnCandidate { return following }
            candidate = following
        }
        // Neither the next picture nor the one after it is what was on screen.
        return target
    }

    /// The first new surface after this paused seek's flush. Earlier pictures
    /// are decode-only, so it can only be the picture at `time`. Waits for
    /// that presentation, which must happen, within the no-progress limit.
    private func presentPausedPicture(at time: Double, until deadline: ContinuousClock.Instant) async -> CVPixelBuffer? {
        guard pipeline != nil else { return nil }
        seek(to: time, frameStep: true)
        let generation = flushGeneration
        while !Task.isCancelled, generation == flushGeneration, !wantsPlay, ContinuousClock.now < deadline {
            if case .failed = state { return nil }
            if state == .paused, let baseline = refilledPicture, baseline.generation == generation {
                let shown = videoRenderer.displayedPixelBuffer()
                if let shown, DisplayedPictureProbe.changed(from: baseline.picture, to: shown) { return shown }
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    /// Seeks with picture accuracy: the first frame shown is the one at the
    /// target, and audio starts at the same sample. The picture on screen
    /// stays until the target's picture replaces it; nothing else is shown.
    func seek(to time: Double, frameStep: Bool = false) {
        // A known final picture may be inside the normal 50 ms end margin.
        let target = clamp(time)
        let exact = time > target && state == .paused && (frameStep || adjacentFrame(.forward) == time)
        decoderOutage?.place = exact ? time : target
        refill(at: exact ? time : target) { $0.seek(to: $1) }
    }

    /// Every change that restarts the demuxer must cross the same flush
    /// boundary. Never let a feed from the last generation pull new samples.
    /// `keepingStop`: nobody asked to be elsewhere, so a stop for want of film
    /// goes on by its own rule, and is still remembered afterwards.
    private func refill(at target: Double, keepingStop: Bool = false, restart: (NativeEnginePipeline, Double) -> Void) {
        guard let pipeline else { return }
        synchronizer.rate = 0
        stopFeeding()
        limit.resetReached()
        counters.reset(holding: target)
        restart(pipeline, target)
        pipeline.setPlayhead(target)
        seekTarget = target
        currentTime = target
        if keepingStop { stall.readAgain() } else { resumingAfterStall = false; stall = Stall() }
        refilled = true
        soundWasAway = false
        lastProgress = -1
        state = .buffering
        flushThenRefill(at: target)
    }

    /// Only the target picture may replace the one on screen. The video
    /// renderer keeps pictures it decoded ahead of the old position through a
    /// flush and shows one as soon as its clock passes it (measured: after a
    /// completed flush, moving a paused clock forward alone showed the old
    /// position's third picture every time). So a forward seek leaves the
    /// clock behind every new picture until playback starts, and the paused
    /// renderer shows the first picture it's given: the target. A backward
    /// seek moves the clock back to the target, which leaves every old
    /// picture ahead of it. Refilling starts once the flush has finished.
    private func flushThenRefill(at target: Double) {
        flushGeneration &+= 1
        sawFailure = false
        decoderOutage?.goodLooks = 0
        let generation = flushGeneration
        flushPendingTarget = target
        let video = videoRenderer, audio = audioRenderer, flush = flushVideo
        audioFeed.sync { audio.flush() }
        videoFeed.sync {
            flush(video) { [weak self] in
                DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.flushFinished(generation) } }
            }
        }
        // Only completion can release the feeds. If the renderer never
        // replies, the buffering watchdog fails the seek instead.
    }

    private func flushFinished(_ generation: UInt64) {
        guard generation == flushGeneration, let target = flushPendingTarget, pipeline != nil else { return }
        flushPendingTarget = nil
        if target < synchronizer.currentTime().seconds {
            synchronizer.setRate(0, time: CMTime(seconds: target, preferredTimescale: 90_000))
        }
        heldClock = target
        // What a refill's first new picture must replace: taken before
        // feeding restarts, so a picture that arrived during the flush
        // can't pass for the new one.
        awaitPicture()
        if info?.decodesVideo == false {
            if wantsPlay { pipeline?.video.preparePlayingSeek(to: target) } else { pipeline?.video.preparePausedSeek() }
        }
        startFeeding()
    }

    /// The clock as the user sees it: a seek's target until playback moves
    /// the renderers' clock there.
    private var clockSeconds: Double { flushPendingTarget ?? heldClock ?? synchronizer.currentTime().seconds }

    func selectAudioTrack(_ index: Int32) {
        guard pipeline != nil, info?.audioTracks.contains(where: { $0.index == index }) == true else { return }
        if info?.selectedAudio != index { pcmBoost.reset(interrupted: true) }
        refill(at: clockSeconds) { $0.seek(to: $1, audioTrack: index) }
        info?.selectedAudio = index
    }

    /// Shifts sound against picture. Takes effect from the current time,
    /// with a short refill, like a track switch.
    @discardableResult
    func setAudioDelay(_ seconds: Double) -> Bool {
        guard seconds.isFinite, abs(seconds) <= 2 else { return false }
        guard abs(seconds - audioDelay) > 0.0005 else { return true }
        audioDelay = seconds
        audioOffset.seconds = seconds
        if pipeline != nil, state != .opening, state != .idle {
            let wasPaused = state == .paused
            seek(to: clockSeconds)
            if wasPaused { wantsPlay = false }
        }
        return true
    }

    /// Moves the picture to another renderer (window layer ↔ RealityKit
    /// screen). The renderer is refilled from the current time.
    func attachVideoRenderer(_ renderer: AVSampleBufferVideoRenderer) {
        guard renderer !== videoRenderer else { return }
        let time = clockSeconds
        stopFeeding()
        synchronizer.removeRenderer(videoRenderer, at: .invalid)
        videoRenderer = renderer
        refilledPicture = nil
        waitedInVain = false
        synchronizer.addRenderer(renderer)
        if pipeline != nil { seek(to: time) }
    }

    // MARK: Feeding

    /// Puts a question to the renderer on the queue that hands it pictures and flushes it. A close, a jump and a change
    /// of screen wait for that queue first (`stopFeeding`), so a question never meets a flush or a removal. Only the
    /// main thread asks, so that none slips in between. A slow question holds the pictures back.
    func askVideoRenderer(_ question: @escaping @Sendable (AVSampleBufferVideoRenderer) -> Void) {
        nonisolated(unsafe) let renderer = videoRenderer
        videoFeed.async { question(renderer) }
    }

    private func startFeeding() {
        guard let pipeline else { return }
        let video = pipeline.video, audio = pipeline.audio, counters = counters
        let videoRenderer = videoRenderer, audioRenderer = audioRenderer, offset = audioOffset, limit = limit
        let probe = audioProbe, boost = pcmBoost
        probe.resetJoin()
        // Pictures decoded here come in the order they are shown. Every feed begins after a flush, which forgets the
        // last feed's promises.
        var order = info?.decodesVideo == false ? NativeEnginePictureOrder() : nil
        videoRenderer.requestMediaDataWhenReady(on: videoFeed) {
            while NativeEnginePlayer.feedsPicture(status: videoRenderer.status, ready: videoRenderer.isReadyForMoreMediaData),
                  !limit.videoReached {
                let toCome = video.toCome
                if let promise = order?.promise(toCome) { videoRenderer.expect(promise) }
                if order?.waits(toCome, clock: videoRenderer.timebase) == true { break }
                guard let sample = video.pop() else { break }
                pipeline.consumed()
                guard limit.admitVideo(sample) else { break }
                videoRenderer.enqueue(sample)
                counters.recordVideo(sample)
                order?.handedOver(CMSampleBufferGetPresentationTimeStamp(sample), known: toCome.isCertain)
            }
            if limit.videoReached, let promise = order?.promise(.nothing) { videoRenderer.expect(promise) }
            if let order { counters.pictureOrder = order.report }
            // While the renderer wants pictures and none are waiting it calls
            // back at once, over and over. Don't spend a core on that.
            if videoRenderer.isReadyForMoreMediaData, !limit.videoReached {
                Thread.sleep(forTimeInterval: NativeEnginePlayer.emptyFeedPause)
            }
        }
        // Sound is fed on a short timer, not on the renderer's request. Left
        // to ask, the renderer let itself run dry before each refill
        // (measured: the sound ahead of the clock swung from a second to
        // nothing and back, with seconds of decoded sound waiting), and with
        // nothing waiting it called back over a million times in 5 s.
        let pump = DispatchSource.makeTimerSource(queue: audioFeed)
        pump.schedule(deadline: .now(), repeating: NativeEnginePlayer.audioPumpInterval, leeway: .milliseconds(2))
        pump.setEventHandler {
            while !limit.audioReached {
                guard NativeEnginePlayer.feedsMoreSound(rendererReady: audioRenderer.isReadyForMoreMediaData,
                                          lead: counters.feedLead(audioRenderer)) else { break }
                guard let source = audio.pop() else { probe.noteStarved(); break }
                pipeline.consumed()
                guard let admitted = limit.admitAudio(source) else { break }
                audioRenderer.enqueue(offset.apply(to: boost.apply(to: admitted)))
                counters.recordAudio(admitted)
                probe.note(admitted)
            }
        }
        audioPump = pump
        pump.resume()
    }

    private func stopFeeding() {
        videoRenderer.stopRequestingMediaData()
        audioPump?.cancel()
        audioPump = nil
        // Let a feed that is already running finish before the caller
        // flushes or seeks.
        videoFeed.sync {}
        audioFeed.sync {}
    }

    /// Sound kept handed over ahead of the clock (seconds), whatever the
    /// renderer has asked for.
    nonisolated static let audioLeadSeconds = 1.0
    nonisolated static let audioPumpInterval: DispatchTimeInterval = .milliseconds(20)
    nonisolated static let emptyFeedPause: TimeInterval = 0.002

    /// A failed renderer gets nothing: its pictures would be lost, and the film read on without end behind them.
    nonisolated static func feedsPicture(status: AVQueuedSampleBufferRenderingStatus, ready: Bool) -> Bool {
        status != .failed && ready
    }

    /// Whether to hand the renderer another buffer now: when it asks, and
    /// also whenever less than `audioLeadSeconds` is ahead of the clock.
    nonisolated static func feedsMoreSound(rendererReady: Bool, lead: Double) -> Bool {
        rendererReady || !(lead >= audioLeadSeconds)
    }

    /// Seconds of sound handed to the renderer ahead of the clock.
    var audioLead: Double { counters.audioEnd - clockSeconds }
    var audioPumpLead: Double { counters.feedLead(audioRenderer) }
    var firstAudioTime: Double? { counters.firstAudioTime }
    var firstVisibleTime: Double? { counters.firstVisibleTime }
    /// How far the film's pictures come out of their turn, since the last jump. Nil: they are decoded here.
    var pictureOrder: NativeEnginePictureOrder.Report? { counters.pictureOrder }
    /// The format of the film's first picture; a jump keeps it.
    var pictureFormat: CMFormatDescription? { counters.pictureFormat }

    // MARK: Clock

    private func startTicking() {
        tick?.invalidate()
        tick = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { MainThreadWork.timed(.engine) { self?.update() } }
        }
    }

    func fallbackToDecodedAudio() {
        // The renderer refused compressed E-AC-3: decode it instead, same position.
        refill(at: clockSeconds, keepingStop: true) { $0.disablePassthrough(resumingAt: $1) }
    }

    private func update() {
        guard let pipeline else { return }
        enqueuedVideoFrames = counters.video
        enqueuedAudioBuffers = counters.audio
        // A failed film stays failed: only a jump, an open or a close leads out of it.
        if case .failed = state { return }
        if pipeline.currentFailure == .protectedDisc {
            fail(NativeDiscSource.Failure.encrypted.localizedDescription)
            return
        }
        if let failure = pipeline.currentFailure, pipeline.video.isDrained {
            if case .source(let issue) = failure { fail(issue.localizedDescription) }
            else { fail("\(failure)") }
            return
        }
        // A flush on its way answers any failure, and what the renderer says meanwhile can be half changed.
        if flushPendingTarget != nil {
            sawFailure = false
        } else {
            // Films with two views are decoded here, by a session the system takes back in the same way.
            let loss = pipeline.decoderLoss.map { RendererTrouble.needsFlush("multiview decoder lost status=\($0)", asked: false) }
            switch loss ?? rendererTrouble(videoRenderer) {
            case .none:
                sawFailure = false
                noteDecoderIsBack()
            case .failed(let reason) where decoderOutage == nil:
                // Believed at the second look: "needs a flush" can follow the failure.
                guard sawFailure else { sawFailure = true; return }
                fail(info?.dolbyVisionProfile == 5 ? NativeEngineVideoFormat.Failure.systemHDRRequired.localizedDescription : reason)
                return
            case .failed(let reason):
                guard state != .ended else { break }
                recoverDecoder(reason, asked: false)
                return
            case .needsFlush(let reason, let asked):
                sawFailure = false
                // At the film's end no picture is wanted; a jump from there flushes.
                guard state != .ended else { break }
                recoverDecoder(reason, asked: asked)
                return
            }
        }
        // The headset's AV1 decoder stopped in mid-film: read again from the
        // picture on screen, which stays up until its replacement is ready.
        if flushPendingTarget == nil, pipeline.takeDecoderRefill() {
            refill(at: clockSeconds, keepingStop: true) { $0.seek(to: $1) }
            return
        }
        if audioRenderer.status == .failed, flushPendingTarget == nil {
            if pipeline.usesPassthrough {
                fallbackToDecodedAudio()
                return
            }
            // Sound failed but picture can continue; keep the clock running without audio.
            synchronizer.removeRenderer(audioRenderer, at: .invalid)
        }

        #if DEBUG
        if state == .playing {
            let level = pipeline.video.level
            pictureStand.look(now: clockSeconds, next: pipeline.video.toCome.earliest?.seconds, waiting: level.count,
                              readTo: pipeline.videoBufferedUntil, ended: level.ended || limit.videoReached)
        }
        if state == .playing, let line = feedReport(every: reportInterval) {
            if let line = pictureStand.takeLine() { PlaybackTrace.emit(line) }
            PlaybackTrace.emit(pipeline.gridReport.counts().map { "\(line) \($0)" } ?? line)
            if let line = pipeline.gridReport.openingLine() { PlaybackTrace.emit(line) }
            if let line = pictureOrder?.line { trace(line) }
            reportShownPictures { PlaybackTrace.emit($0) }
        }
        #if os(visionOS)
        if state == .playing, !lookedAtDisplay {
            lookedAtDisplay = true
            DisplayRateLook.take { PlaybackTrace.emit("\($0) film start") }
        }
        #endif
        #endif
        if !isPlayingBaseView, let reason = pipeline.baseViewReason {
            // The decode worker can be several pictures ahead of the renderer.
            // Never switch the eye split off while a packed picture is visible.
            if info?.stereo?.fullResolutionPerEye != true ||
                videoRenderer.displayedPixelBuffer().map({ CVPixelBufferGetWidth($0) == Int(info?.width ?? 0) }) == true {
                baseViewReason = reason
            }
        }
        let now = clockSeconds
        if now.isFinite, seekTarget == nil, state != .ended { currentTime = now; pipeline.setPlayhead(now) }
        let progress = counters.video + counters.audio + pipeline.video.level.count + pipeline.audio.level.count
        let uptime = machineClock()
        // What was read counts too: a film whose pictures are decoded here keeps
        // only a few waiting, so without sound a long wait would look dead.
        let read = [pipeline.videoBufferedUntil, pipeline.bufferedUntil]
        // A picture that goes from the queue to the renderer leaves the sum as it is, and can be all that happens.
        let takesPictures = pictureAwaited.map { $0.taken != counters.video } ?? false
        if progress != lastProgress || read != lastRead || takesPictures || state != .buffering {
            lastProgress = progress; lastRead = read; lastProgressAt = uptime
        }
        if state == .buffering, uptime - lastProgressAt > noProgressTimeout {
            fail(pipeline.currentFailure.map { "\($0)" } ?? "The stream stopped responding."); return
        }
        let hasAudio = info?.selectedAudio != nil && synchronizer.renderers.contains { $0 === audioRenderer }
        // Asked before the level: sound that is back then waits there, or is handed over by the next look.
        let soundIsAway = pipeline.soundIsAway
        let audioLevel = pipeline.audio.level, videoLevel = pipeline.video.level
        let audioEnded = !hasAudio || audioLevel.ended || limit.audioReached || soundIsAway || soundWasAway
        soundWasAway = soundIsAway
        noteMissingSound(soundIsAway, at: now)
        let videoEnded = videoLevel.ended || limit.videoReached
        // A previously enqueued frame is not evidence of a refill. In
        // particular, a video-only stall has no audio threshold to hold it.
        let videoReady = videoEnded || (resumingAfterStall ? counters.videoEnd > now + 0.05 : counters.video > 0)

        switch state {
        case .buffering:
            // Nothing is fed until a seek's flush has finished.
            guard flushPendingTarget == nil else { return }
            let start = seekTarget ?? now
            let sound = audioEnded ? .infinity : max(0, counters.audioEnd - start) + audioLevel.seconds
            let picture = videoEnded ? .infinity : max(0, (pipeline.videoBufferedUntil ?? start) - start)
            let ready: Bool
            if resumingAfterStall {
                ready = stall.isOver(sound: sound, picture: picture, readTo: pipeline.bufferedUntil,
                                     resting: pipeline.isReaderResting, rate: Double(rate), at: uptime)
            } else {
                // Without sound a jump would start on its first picture and stop again at once.
                let waitsForPicture = !hasAudio && refilled && wantsPlay && !pipeline.isReaderResting
                ready = sound >= Self.startAudioSeconds && (!waitsForPicture || picture >= Self.startAudioSeconds)
            }
            guard videoReady, ready else { return }
            if let outage = decoderOutage, outage.goodLooks < Self.decoderProof { return }
            guard !wantsPlay || firstPictureIsOut(at: uptime) else { return }
            seekTarget = nil
            resumingAfterStall = false
            if wantsPlay {
                startClock(at: start)
            } else {
                state = .paused
            }
        case .playing:
            if let end = limit.end, now >= end - 0.05, seekTarget == nil {
                synchronizer.setRate(0, time: CMTime(seconds: end, preferredTimescale: 90_000))
                currentTime = end
                state = .ended
                return
            }
            let drained = pipeline.video.isDrained && (!hasAudio || pipeline.audio.isDrained)
            let presentedEnd = max(counters.videoEnd, hasAudio ? counters.audioEnd : 0)
            if drained, now >= presentedEnd - 0.05 {
                synchronizer.rate = 0
                // A skip past the last picture left nothing to present, at most
                // hidden pictures from before it: the clock stays at the skip's
                // place instead of falling back to them, or to 0.
                let presented = counters.firstVisibleTime != nil || (hasAudio && counters.audio > 0)
                let end = presented ? presentedEnd : now
                currentTime = duration.map { min($0, end) } ?? end
                state = .ended
                return
            }
            // Starved before the end (slow network): hold the clock and refill.
            #if DEBUG
            if hasAudio { audioProbe.noteLead(counters.audioEnd - now) }
            watchClock()
            #endif
            let soundRanOut = Self.isStarved(clock: now, fedUntil: counters.audioEnd, sideEnded: audioEnded, waiting: audioLevel.count)
            if soundRanOut || Self.isStarved(clock: now, fedUntil: counters.videoEnd, sideEnded: videoEnded, waiting: videoLevel.count) {
                audioProbe.noteHold()
                synchronizer.rate = 0
                seekTarget = now
                resumingAfterStall = true
                let slowLink = Stall.isForWantOfFilm(readAhead: (pipeline.bufferedUntil ?? now) - now, soundRanOut: soundRanOut,
                                                     decoderHasWork: pipeline.decoderHasWork)
                stall.begin(film: now, forWantOfFilm: slowLink, at: uptime)
                state = .buffering
            }
        default:
            break
        }
    }

    /// One line when the film goes on without its sound and one when sound is fed again. A jump alone says neither.
    private func noteMissingSound(_ isAway: Bool, at time: Double) {
        guard isAway != missesSound, isAway || counters.audio > 0 else { return }
        missesSound = isAway
        trace("sound \(isAway ? "away" : "back") place=\(String(format: "%.1f", time)) "
            + "read=\(String(format: "%.1f", pipeline?.videoBufferedUntil ?? time))")
    }

    /// Playing or paused stays as it was, and so does the place. The picture stays up until its replacement is ready.
    /// Off the display it waits. On it, it asks for the decoder once a second until the film goes on or the tries are used up.
    private func recoverDecoder(_ reason: String, asked: Bool) {
        let now = machineClock()
        var outage = decoderOutage ?? DecoderOutage(place: clockSeconds)
        if decoderOutage == nil {
            trace("video decoder lost app=\(Self.appStage) film=\(state == .playing ? "playing" : wantsPlay ? "waiting" : "paused") "
                + "place=\(String(format: "%.1f", outage.place)) asked=\(asked) reason: \(reason)")
        }
        outage.backSince = nil
        outage.goodLooks = 0
        let onDisplay = mayDecode()
        if onDisplay == outage.isAway {
            trace("video decoder \(onDisplay ? "on the display again" : "waits off the display") app=\(Self.appStage)")
        }
        if !onDisplay { outage = DecoderOutage(place: outage.place) }
        outage.isAway = !onDisplay
        if !onDisplay { outage.wasAway = true }
        decoderOutage = outage
        guard onDisplay, now - outage.lastTry >= Self.decoderRetryPause else {
            // The clock must not run on without pictures.
            if state == .playing {
                seekTarget = outage.place
                heldClock = outage.place
                currentTime = outage.place
                synchronizer.rate = 0
                state = .buffering
            }
            return
        }
        let blamesPicture = !outage.wasAway
            && pipeline?.decoderLoss.map { NativeMVHEVCDecoder.Failure.mayBeThePicture.contains($0) } == true
        guard outage.tries < (blamesPicture ? Self.decoderTriesForAPicture : Self.decoderTriesAllowed) else {
            trace("video decoder not given back tries=\(outage.tries) reason: \(reason)")
            // For a damaged picture the reason the film ends with without any tries: another copy is the better advice.
            fail(blamesPicture ? "\(NativeEnginePipeline.Failure.unsupportedVideo("mv-hevc"))" : Self.decoderWithheld)
            return
        }
        decoderOutage?.tries += 1
        decoderOutage?.lastTry = now
        trace("video decoder asked for again app=\(Self.appStage) place=\(String(format: "%.1f", outage.place)) try=\(outage.tries + 1)")
        refill(at: outage.place, keepingStop: true) { $0.seek(to: $1) }
    }

    /// One good look is not enough: a renderer says nothing is wrong until it has been given a picture.
    private func noteDecoderIsBack() {
        guard let outage = decoderOutage else { return }
        // On a slow link the first picture can come long after the flush. Where the film has none left, none is waited for.
        if counters.video > 0 || limit.videoReached || pipeline?.video.isDrained == true { decoderOutage?.goodLooks += 1 }
        guard state == .playing || state == .paused else { decoderOutage?.backSince = nil; return }
        let now = machineClock()
        guard let since = outage.backSince else { decoderOutage?.backSince = now; return }
        guard now - since >= Self.decoderSettled else { return }
        trace("video decoder back tries=\(outage.tries)")
        decoderOutage = nil
    }

    /// Whether playback ran out of what it was fed and must wait for more.
    /// Sound (or picture) that is decoded and waiting is not a stall: the
    /// renderer just hasn't taken it yet. Stopping the clock then, and
    /// restarting it a tick later because plenty is queued, cuts the sound
    /// for a moment each time.
    nonisolated static func isStarved(clock: Double, fedUntil: Double, sideEnded: Bool, waiting: Int) -> Bool {
        !sideEnded && fedUntil > 0 && clock >= fedUntil - 0.05 && waiting == 0
    }

    /// How long a stop for want of data lasts. The first one ends with three
    /// seconds ready. Another within five minutes of film means the link is
    /// slower than the film, and three seconds would only bring the next stop:
    /// then ten, for one longer stop instead of many short ones. Ten seconds
    /// last over two minutes on a link five per cent too slow, hence the five.
    struct Stall {
        static let enough = 3.0, enoughWhenRepeated = 10.0
        /// Seconds of film played since the last stop that make a stop the first again.
        static let memory = 300.0
        /// A repeated stop ends after this long, once `enough` is ready.
        static let longest: TimeInterval = 12
        /// Times the playing speed at which film must arrive for `enough` to do.
        static let fastLink = 1.5
        /// Film from one network piece is read within this time.
        static let onePiece: TimeInterval = 0.25

        private var lastStop: Double?
        private(set) var isRepeated = false
        private var began: TimeInterval = 0
        private var edge: Double?
        private var firstPiece: (at: TimeInterval, edge: Double?)?

        /// A jump, another track and a reconnect start with a new `Stall`.
        /// A stop that is not for want of film leaves no trace.
        mutating func begin(film: Double, forWantOfFilm: Bool, at time: TimeInterval) {
            isRepeated = forWantOfFilm && lastStop.map { film - $0 < Self.memory } ?? false
            if forWantOfFilm { lastStop = film }
            began = time
            readAgain()
        }

        /// The same film is read once more: how fast it comes is measured anew.
        mutating func readAgain() { edge = nil; firstPiece = nil }

        /// Whether the link was late, and not the decoder. Not the link: with
        /// enough film read to go on, or with pictures still waiting to be
        /// decoded. A decoder with many threads keeps a second or two for
        /// itself, so film read and not shown says nothing by itself.
        static func isForWantOfFilm(readAhead: Double, soundRanOut: Bool, decoderHasWork: Bool) -> Bool {
            readAhead < enough && (soundRanOut || !decoderHasWork)
        }

        /// - Parameters:
        ///   - sound: seconds of sound ready.
        ///   - picture: seconds of picture read. Both are infinite when there is no more.
        ///   - readTo: how far the film has been read.
        ///   - resting: nothing more is being read, so waiting brings nothing.
        mutating func isOver(sound: Double, picture: Double, readTo: Double?, resting: Bool, rate: Double,
                             at time: TimeInterval) -> Bool {
            let fast = arrivesFast(readTo: readTo, rate: rate, at: time)
            if resting, min(sound, picture) >= 0.5 { return true }
            guard sound >= Self.enough else { return false }
            if !isRepeated || min(sound, picture) >= Self.enoughWhenRepeated { return true }
            return picture >= Self.enough && (fast || time - began >= Self.longest)
        }

        /// Measured from the end of the first new piece: most of that one had arrived before the stop.
        private mutating func arrivesFast(readTo: Double?, rate: Double, at time: TimeInterval) -> Bool {
            guard let readTo else { return false }
            defer { edge = readTo }
            guard let first = firstPiece else {
                if let edge, readTo > edge { firstPiece = (time, nil) }
                return false
            }
            guard let from = first.edge else {
                if time - first.at >= Self.onePiece { firstPiece = (first.at, readTo) }
                return false
            }
            return readTo > from && (readTo - from) / (time - first.at) >= Self.fastLink * rate
        }
    }

    #if DEBUG
    /// Seconds between the trace's lines. A test that reads them itself turns this off.
    @ObservationIgnored var reportInterval: TimeInterval = 5
    /// The line about sound, pictures and the clock.
    func feedReport(every interval: TimeInterval) -> String? {
        audioProbe.takeReport(every: interval, pictures: counters.picturesInAll,
                              volume: audioRenderer.isMuted ? 0 : audioRenderer.volume,
                              rendererReady: audioRenderer.isReadyForMoreMediaData,
                              rendererFailed: audioRenderer.status == .failed)
    }

    /// Asked with the five-second line and answered whenever the system does,
    /// on a thread of its own choice: a line of its own, so that a missing
    /// answer can't hold the other one back.
    func reportShownPictures(_ say: @escaping @Sendable (String) -> Void) {
        let id = ObjectIdentifier(videoRenderer)
        askShownPictures(videoRenderer) { [shownPictures] in say(shownPictures.line($0, from: id)) }
    }
    @ObservationIgnored private let shownPictures = NativeEngineAudioProbe.ShownPictures()
    @ObservationIgnored private var lookedAtDisplay = false
    @ObservationIgnored private var pictureStand = NativeEnginePictureStand()
    /// Tests put a stand-in here.
    @ObservationIgnored var askShownPictures: NativeEngineAudioProbe.ShownPictures.Ask = NativeEngineAudioProbe.ShownPictures.system

    /// A thread put aside between the two readings would look like a stumble.
    private func watchClock() {
        let before = ProcessInfo.processInfo.systemUptime
        let film = synchronizer.currentTime().seconds
        guard ProcessInfo.processInfo.systemUptime - before < 0.001 else { return }
        if let off = clockWatch.look(film: film, machine: before, rate: Double(rate)) { audioProbe.noteStumble(off) }
    }
    @ObservationIgnored private var emptiedWatch: NativeEngineAudioProbe.EmptiedWatch?
    #endif
    @ObservationIgnored private var clockWatch = NativeEngineAudioProbe.ClockWatch()

    /// What the renderers are being fed (DEBUG builds trace it every 5 s).
    @ObservationIgnored let audioProbe = NativeEngineAudioProbe()
    @ObservationIgnored private var resumingAfterStall = false
    @ObservationIgnored private var stall = Stall()
    /// The film was refilled since it opened: a jump, another track or screen.
    @ObservationIgnored private var refilled = false
    /// The last look found the chosen sound away.
    @ObservationIgnored private var soundWasAway = false
    /// Said in the trace, and no sound has been fed since.
    @ObservationIgnored private var missesSound = false
    @ObservationIgnored private var lastProgress = -1
    @ObservationIgnored private var lastRead: [Double?] = []
    @ObservationIgnored private var lastProgressAt: TimeInterval = 0
    /// The clock a wait is measured with. Tests hold it; the app uses the machine's.
    @ObservationIgnored var machineClock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// Tests shorten the watchdog; the app uses the default.
    @ObservationIgnored var noProgressTimeout: TimeInterval = NativeEnginePlayer.noProgressTimeout

    private func resume() {
        // Paused during a seek's flush, or before its picture was there: update() starts playback once it is.
        if flushPendingTarget != nil || !firstPictureIsOut(at: machineClock()) { state = .buffering; return }
        startClock(at: clockSeconds)
    }

    /// Called before the feeds of a start or a refill: what is on screen now is the old picture.
    private func awaitPicture() {
        let shown = MainThreadWork.shownPicture(videoRenderer)
        if DisplayedPictureProbe.changed(from: refilledPicture?.picture, to: shown) { waitedInVain = false }
        refilledPicture = (flushGeneration, shown)
        awaitsPicture = true
        pictureAwaited = nil
    }

    /// Whether the clock, and with it the sound, may start: the first picture after a start or a refill is on screen. Between
    /// the last key picture and the place asked for lie up to ten seconds of pictures that are decoded first, and a clock that
    /// runs meanwhile plays the sound over the old picture. True as well where no picture can come: outside of a window, past
    /// the last one, or after `pictureWait`.
    private func firstPictureIsOut(at now: TimeInterval) -> Bool {
        guard awaitsPicture, let pipeline, videoRenderer !== displayLayer.sampleBufferRenderer || isSeen(),
              counters.firstVisibleTime != nil || !(pipeline.video.isDrained || limit.videoReached) else { return true }
        if DisplayedPictureProbe.changed(from: refilledPicture?.picture, to: MainThreadWork.shownPicture(videoRenderer)) { return true }
        if waitedInVain { return true }
        // As long as pictures are taken it is on its way.
        let taken = counters.video
        if pictureAwaited?.taken != taken { pictureAwaited = (now, taken) }
        guard let since = pictureAwaited?.since, now - since >= Self.pictureWait else { return false }
        waitedInVain = true
        trace("clock starts without a new picture place=\(String(format: "%.1f", clockSeconds))")
        return true
    }
    /// How long the sound waits at most, once all else is ready and the renderer takes no more pictures.
    nonisolated static let pictureWait: TimeInterval = 5
    /// Whether the window's own picture can be seen. A renderer from elsewhere always counts as seen.
    @ObservationIgnored var isSeen: @MainActor () -> Bool = { false }
    /// From a start or a refill until the clock runs.
    @ObservationIgnored private var awaitsPicture = false
    /// Since when, and how many pictures the renderer had taken by then.
    @ObservationIgnored private var pictureAwaited: (since: TimeInterval, taken: Int)?
    /// The screen had its time and kept its old picture, or none. Not waited for again until it shows something new.
    @ObservationIgnored private var waitedInVain = false

    private func startClock(at time: Double) {
        synchronizer.setRate(rate, time: CMTime(seconds: time, preferredTimescale: 90_000))
        clockWatch.restart()
        counters.releaseClock()
        heldClock = nil
        awaitsPicture = false
        pictureAwaited = nil
        state = .playing
    }

    private func fail(_ message: String) {
        flushGeneration &+= 1
        flushPendingTarget = nil
        decoderOutage = nil
        sawFailure = false
        synchronizer.rate = 0
        state = .failed(message)
    }

    private func clamp(_ time: Double) -> Double {
        guard time.isFinite else { return 0 }
        if let duration, duration > 0 { return min(max(0, time), max(0, duration - 0.05)) }
        return max(0, time)
    }

    /// The audio delay applied to presentation times as buffers are enqueued.
    final class AudioOffset: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0.0
        var seconds: Double { get { lock.withLock { value } } set { lock.withLock { value = newValue } } }

        func apply(to sample: CMSampleBuffer) -> CMSampleBuffer {
            let delay = seconds
            guard delay != 0 else { return sample }
            var timing = CMSampleTimingInfo()
            guard CMSampleBufferGetSampleTimingInfo(sample, at: 0, timingInfoOut: &timing) == noErr else { return sample }
            timing.presentationTimeStamp = CMTimeAdd(timing.presentationTimeStamp, CMTime(seconds: delay, preferredTimescale: 48_000))
            var copy: CMSampleBuffer?
            guard CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: sample,
                                                        sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                                        sampleBufferOut: &copy) == noErr, let copy else { return sample }
            return copy
        }
    }

    /// The presentation end shared with the renderer queues.
    final class PresentationLimit: @unchecked Sendable {
        private let lock = NSLock()
        private var _end: Double?
        private var _videoReached = false, _audioReached = false
        var end: Double? { lock.withLock { _end } }
        var videoReached: Bool { lock.withLock { _videoReached } }
        var audioReached: Bool { lock.withLock { _audioReached } }

        func set(_ end: Double?) { lock.withLock { _end = end; _videoReached = false; _audioReached = false } }
        func resetReached() { lock.withLock { _videoReached = false; _audioReached = false } }

        /// Compressed video arrives in decode order, so a frame shown after the
        /// end can still be a reference for one shown before it: it is decoded
        /// but hidden. Feeding stops once decode order passes the end, since
        /// every later frame is shown later still.
        func admitVideo(_ sample: CMSampleBuffer) -> Bool {
            guard let end else { return true }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            let dts = CMSampleBufferGetDecodeTimeStamp(sample)
            let decode = dts.isValid ? dts.seconds : pts.seconds
            if decode.isFinite, decode >= end - 0.0005 {
                lock.withLock { _videoReached = true }
                return false
            }
            if pts.isValid, pts.seconds >= end - 0.0005 {
                NativeEngineSamples.hide(sample)
            }
            return true
        }

        /// Audio past the end isn't fed; a buffer that crosses it is trimmed.
        func admitAudio(_ sample: CMSampleBuffer) -> CMSampleBuffer? {
            guard let end else { return sample }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            guard pts.isValid, pts.seconds.isFinite else { return sample }
            if pts.seconds >= end - 0.0005 {
                lock.withLock { _audioReached = true }
                return nil
            }
            let duration = CMSampleBufferGetDuration(sample)
            if duration.isValid, pts.seconds + duration.seconds > end {
                let over = CMTime(seconds: pts.seconds + duration.seconds - end, preferredTimescale: duration.timescale)
                CMSetAttachment(sample, key: kCMSampleBufferAttachmentKey_TrimDurationAtEnd,
                                value: CMTimeCopyAsDictionary(over, allocator: kCFAllocatorDefault),
                                attachmentMode: kCMAttachmentMode_ShouldPropagate)
                lock.withLock { _audioReached = true }
            }
            return sample
        }
    }

    /// Counters touched from the renderer queues.
    private final class Counters: @unchecked Sendable {
        private let lock = NSLock()
        private var _video = 0, _audio = 0, _videoEnd = 0.0, _audioEnd = 0.0
        private var firstAudio: Double?, firstVisible: Double?
        private var _pictureOrder: NativeEnginePictureOrder.Report?
        var pictureOrder: NativeEnginePictureOrder.Report? {
            get { lock.withLock { _pictureOrder } }
            set { lock.withLock { _pictureOrder = newValue } }
        }
        private var _picturesInAll = 0
        /// Pictures to be seen, handed over since the player was made. No reset.
        var picturesInAll: Int { lock.withLock { _picturesInAll } }
        private var pictures = PlayerPictureTimes()
        var pictureTimes: PlayerPictureTimes { lock.withLock { pictures } }
        var firstAudioTime: Double? { lock.withLock { firstAudio } }
        var firstVisibleTime: Double? { lock.withLock { firstVisible } }

        // The forward-seek timebase stays behind until Play. The audio
        // pump runs off-main, so publish its effective clock under this lock.
        private var heldTime: Double?
        func releaseClock() { lock.withLock { heldTime = nil } }
        func feedLead(_ renderer: AVSampleBufferAudioRenderer) -> Double {
            let now = CMTimebaseGetTime(renderer.timebase).seconds
            return lock.withLock { _audioEnd - (heldTime ?? now) }
        }
        var video: Int { lock.withLock { _video } }
        var audio: Int { lock.withLock { _audio } }
        /// Presentation end of the latest picture / sound handed to a renderer.
        var videoEnd: Double { lock.withLock { _videoEnd } }
        var audioEnd: Double { lock.withLock { _audioEnd } }
        private var format: CMFormatDescription?
        var pictureFormat: CMFormatDescription? { lock.withLock { format } }

        func recordVideo(_ sample: CMSampleBuffer) {
            let end = Self.end(sample)
            lock.withLock {
                _video += 1
                if format == nil, !NativeEngineSamples.isHidden(sample) { format = CMSampleBufferGetFormatDescription(sample) }
                if let end { _videoEnd = max(_videoEnd, end) }
                if !NativeEngineSamples.isHidden(sample) {
                    let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                    pictures.record(time)
                    _picturesInAll += 1
                    if firstVisible == nil { firstVisible = time }
                }
            }
        }

        func recordAudio(_ sample: CMSampleBuffer) {
            let end = Self.end(sample)
            lock.withLock {
                _audio += 1
                if let end { _audioEnd = max(_audioEnd, end) }
                if firstAudio == nil { firstAudio = CMSampleBufferGetPresentationTimeStamp(sample).seconds }
            }
        }

        func reset(holding time: Double? = nil) {
            lock.withLock {
                if time == nil { pictures = .init() }
                if time == nil { format = nil }
                _pictureOrder = nil
                heldTime = time
                _video = 0; _audio = 0; _videoEnd = 0; _audioEnd = 0
                firstAudio = nil; firstVisible = nil
            }
        }

        private static func end(_ sample: CMSampleBuffer) -> Double? {
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            guard pts.isValid else { return nil }
            let duration = CMSampleBufferGetDuration(sample)
            let end = duration.isValid ? CMTimeAdd(pts, duration).seconds : pts.seconds
            return end.isFinite ? end : nil
        }
    }
}
