import AVFoundation
import Foundation
import Observation
import UIKit
import VideoToolbox

/// VPStudio's own playback session over the native engine (Stage B, step 3a).
/// It replaces KSPlayer's coordinator, layer and player protocol for the
/// player screen, and is written fresh: no KSPlayer types or code.
///
/// One session plays one stream. It reports state, time and the end of
/// playback through callbacks, keeps the embedded subtitles in a
/// `VPSubtitleModel`, and applies the caller's authored-episode rules (one
/// episode inside a combined file).
@MainActor
@Observable
final class VPPlaybackSession {
    enum State: Equatable {
        case idle, preparing, buffering, seeking, playing, paused, ended
        case failed(String)
    }

    struct Chapter: Equatable, Sendable {
        let start: TimeInterval
        let end: TimeInterval
        let title: String?
    }

    /// An audio track of the open file. One object per open, so a choice
    /// made from an earlier open (or another session) can't apply here.
    final class AudioTrack: Identifiable, VPPlaybackTrack {
        let id: Int32
        let name: String
        let languageCode: String?
        let channels: Int32
        var isEnabled: Bool

        /// "Title · FORMAT 5.1", the label the dock and the audio menu show.
        init(_ track: NativeEnginePipeline.Track, selected: Bool = false) {
            id = track.index
            name = Self.label(for: track)
            languageCode = track.language
            channels = track.channels
            isEnabled = selected
        }

        nonisolated static func label(for track: NativeEnginePipeline.Track) -> String {
            let layout = track.channels >= 8 ? "7.1" : track.channels >= 6 ? "5.1" : track.channels == 2 ? "Stereo"
                : track.channels == 1 ? "Mono" : "\(track.channels) channels"
            // AAC's plain profiles are called "LC" or "Main": the kind of AAC, not a name anybody knows.
            // TV streams carry the same AAC as "aac_latm".
            let isAAC = track.codec == "aac" || track.codec == "aac_latm"
            let format = isAAC && track.profile?.contains("AAC") != true ? "AAC" : (track.profile ?? track.codec).uppercased()
            var label = [track.title, "\(format) \(layout)"].compactMap { $0 }.joined(separator: " · ")
            // The container's role flags, unless the title already says so.
            let lower = label.lowercased()
            if track.isAudioDescription, !lower.contains("description"), !lower.contains("described") {
                label += " (Audio Description)"
            } else if track.isCommentary, !lower.contains("commentary") {
                label += " (Commentary)"
            }
            return label
        }

        var trackID: Int32 { id }
        var description: String { name }
        var isImageSubtitle: Bool { false }
        var mediaType: AVMediaType { .audio }
        var sourceChannelCount: Int? { Int(channels) }
    }

    /// Why a saved position was refused before playback started.
    enum StartRefusal: Error, Equatable {
        case atOrBeyondEnd(requested: TimeInterval, duration: TimeInterval)
        case outsideEpisode(requested: TimeInterval, duration: TimeInterval, episodeStart: TimeInterval)
    }

    /// The caller's rules for one episode of a combined file, evaluated once the
    /// file's chapters and duration are known.
    struct AuthoredRules {
        /// Where to start when nothing was saved.
        var start: (([Chapter], TimeInterval) -> TimeInterval?)?
        /// Refuses a saved position that belongs to another episode.
        var validate: ((TimeInterval, [Chapter], TimeInterval) -> StartRefusal?)?
        /// The episode's span; playback stops at its end.
        var section: (([Chapter], TimeInterval) -> Range<TimeInterval>?)?
        /// Refuse a saved position at or past the end when the duration is exact.
        var refusesStartAtEnd = false
    }

    struct Request {
        var stream: StreamInfo
        var start: TimeInterval = 0
        var autoplay = false
        var preferredAudio: Int32?
        var selectAudio: NativeEnginePipeline.AudioSelection?
        var rules = AuthoredRules()
        /// Show the file's default (or forced) subtitle track when the viewer
        /// has no saved choice, as the container intends.
        var selectsDefaultSubtitle = false
        /// Until the track list arrives, only an explicit Off can skip preroll.
        var startsWithSubtitlesOff = false
    }

    // MARK: Observable state

    private(set) var state: State = .idle
    private(set) var duration: TimeInterval = 0
    private(set) var chapters: [Chapter] = []
    private(set) var audioTracks: [AudioTrack] = []
    private(set) var selectedAudio: Int32?
    private(set) var initialPosition: TimeInterval = 0
    let subtitles = VPSubtitleModel()
    /// Names this session's embedded-text copies (Translate, batch 53c).
    let subtitleCopyIdentity = UUID()
    /// The request the open file came from (rebuilds reopen it).
    private(set) var request: Request?
    /// The file is open and its first picture or sound is ready.
    private(set) var isReadyToPlay = false
    /// Playback has run since the last prepare (a paused open before that is
    /// "ready", not a viewer's pause).
    private(set) var hasStartedPlaying = false

    /// The window-player state machine PlayerView's readiness and progress
    /// policies were written against.
    var decoderState: PlayerDecoderState {
        switch state {
        case .idle: .initialized
        case .preparing: .preparing
        case .buffering, .seeking: isReadyToPlay ? .buffering : .preparing
        case .playing: .bufferFinished
        case .paused: hasStartedPlaying ? .paused : .readyToPlay
        case .ended: .playedToTheEnd
        case .failed: .error
        }
    }

    /// The playback clock; the episode end once playback stopped there. While
    /// a newer seek target waits its turn (`heldSeek`), that target: it is
    /// where the viewer asked to be, as it was when every seek went straight
    /// to the engine.
    var currentTime: TimeInterval { heldSeek?.target ?? completedSectionEnd ?? engine.currentTime }

    /// The end of the read-ahead buffer on the same clock (the buffer bar).
    var bufferedTime: TimeInterval { max(currentTime, engine.bufferedTime) }

    /// The system keeps the picture decoder: neither the link nor the copy is known to be at fault.
    var isWaitingForDecoder: Bool { engine.isWaitingForDecoder }

    /// Video read ahead of the picture from a network source (0 while it is
    /// still opening); nil for a local file, before any prepare, or once the
    /// whole file has been read.
    var networkVideoReadAhead: TimeInterval? {
        guard let request, !request.stream.streamURL.isFileURL else { return nil }
        return engine.videoReadAhead
    }

    private var resolvingFrameStep: Task<Void, Never>?
    @ObservationIgnored private var steppingTo: Double?
    /// The pending seek's target when it is a frame step's host seek.
    @ObservationIgnored private var steppingSeek: Double?

    private var canStep: Bool {
        state == .paused && pendingSeek == nil && latePausedSeek == nil && resolvingFrameStep == nil
    }

    /// Paused with no seek, late seek or frame step still settling.
    var isReadyToStepFrames: Bool { canStep }

    func adjacentFrame(_ direction: PlayerPictureTimes.Direction) -> Double? {
        guard canStep else { return nil }
        return direction == .forward ? engine.nextFrameTarget() : engine.adjacentFrame(direction)
    }

    var canAwaitNextPicture: Bool { canStep && engine.waitingForNextPicture }

    /// The host still owns the single seek, including the playback checkpoint,
    /// subtitle refresh and settled-picture grace. Resolving the target shows
    /// the candidates with the engine's own paused seeks; the host's seek then
    /// has to replace whatever that left on screen.
    /// The viewer keeps seeing the original picture as a still over the
    /// video until the host's seek has the final one on screen.
    @discardableResult
    func stepForward(before end: Double, seek: @escaping (Double) -> Void) -> Bool {
        guard canStep, let original = engine.videoRenderer.displayedPixelBuffer() else { return false }
        holdStill(original)
        resolvingFrameStep = Task { [weak self, engine] in
            let target = await engine.forwardStep(before: end, from: original)
            guard let self, !Task.isCancelled else { return }
            self.resolvingFrameStep = nil
            guard self.canStep, let target else { self.releaseStill(); return }
            self.steppingTo = target
            defer { self.steppingTo = nil }
            seek(target)
            // A host that declined (or deferred) the seek leaves nothing to
            // replace the still: never keep it over the live picture.
            if self.pendingSeek?.target != target { self.releaseStill() }
        }
        return true
    }

    /// The picture held over the video during a frame step, if any. The room
    /// mirror reads it on its own thread.
    let heldStill = HeldFrameStepPicture()

    var isHoldingStill: Bool { heldStill.picture != nil }

    private func holdStill(_ picture: CVPixelBuffer) {
        // A still drawn from HDR would not match the live HDR picture.
        let transfer = CVBufferCopyAttachment(picture, kCVImageBufferTransferFunctionKey, nil) as? String
        guard transfer != (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String),
              transfer != (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String) else { return }
        var image: CGImage?
        guard VTCreateCGImageFromCVPixelBuffer(picture, options: nil, imageOut: &image) == noErr, let image else { return }
        heldStill.picture = picture
        view.showStill(image)
    }

    private func releaseStill() {
        guard heldStill.picture != nil else { return }
        heldStill.picture = nil
        view.showStill(nil)
    }

    private func cancelFrameStep() {
        guard let resolvingFrameStep else { return }
        resolvingFrameStep.cancel()
        self.resolvingFrameStep = nil
    }

    var rate: Float {
        get { engine.rate }
        set { engine.setRate(newValue) }
    }

    var isMuted: Bool {
        get { engine.audioRenderer.isMuted }
        set { engine.audioRenderer.isMuted = newValue }
    }

    var volume: Float {
        get { engine.audioRenderer.volume }
        set { engine.audioRenderer.volume = max(0, min(1, newValue)) }
    }

    // MARK: Callbacks

    var onStateChanged: ((State) -> Void)?
    /// Current time and duration, about every 50 ms while open.
    var onTimeChanged: ((TimeInterval, TimeInterval) -> Void)?
    /// nil when playback reached the end (or the episode's end).
    var onFinish: ((Error?) -> Void)?
    /// The buffered edge (`bufferedTime`) when it moves by a tenth of a second or more.
    var onBufferChanged: ((TimeInterval) -> Void)?
    /// Play or Play/Pause from the system on an ended film. The page answers whether it starts the film over.
    var onReplayAsked: (@MainActor () -> Bool)?

    // MARK: Picture

    /// The window's picture surface.
    let view = NativeEngineVideoView()

    #if os(visionOS)
    let frameEffects = PlayerFrameEffects()
    let pictureAdjustments = PlayerPictureAdjustments()

    var pictureAdjustmentSource: PlayerPictureSource {
        guard isReadyToPlay, let info = engine.info, let stream = request?.stream else { return .waiting }
        let flat = frameEffectsAllowed && frameEffects.context.flat && containerProjection == nil
            && PictureProjection.hint(in: stream.fileName) == nil
        return .init(flat: flat,
                     declaredSDR: info.declaresSDR && info.dolbyVisionProfile == nil
                        && stream.hdr == .sdr && HDRFormat.parse(from: stream.fileName) == .sdr,
                     picture: displayedPicture())
    }

    var frameEffectsAllowed: Bool {
        guard isReadyToPlay, let stream = request?.stream else { return false }
        return PlayerFrameEffects.allows(stream, stereo: containerStereo, baseView: isPlayingBaseView,
                                         rotation: pictureRotation, containerProjection: containerProjection)
    }

    var frameSignal: FrameSignal? {
        guard let stream = request?.stream, stream.hdr == .sdr, HDRFormat.parse(from: stream.fileName) == .sdr
        else { return nil }
        return displayedPicture().flatMap(FrameSignal.init)
    }
    #endif

    /// Clockwise degrees the picture is turned for display.
    var pictureRotation: Int { engine.info?.rotation ?? 0 }

    /// Pictures a second as the file states them, and the format of its first picture (`DisplayRateWish`).
    var statedPictureRate: Double? { engine.info?.frameRate }
    var pictureFormat: CMFormatDescription? { engine.pictureFormat }

    /// Display size after pixel aspect and rotation.
    var displaySize: CGSize? {
        guard let info = engine.info, info.width > 0, info.height > 0 else { return nil }
        let size = CGSize(width: Double(info.width) * (containerStereo?.fullResolutionPerEye == true ? 2 : 1) * (info.pixelAspect ?? 1), height: Double(info.height))
        return info.rotation % 180 == 0 ? size : CGSize(width: size.height, height: size.width)
    }

    /// The pixel aspect `displaySize` applied, along its display width (1 when
    /// the file has none).
    var displayPixelAspect: Double {
        guard let info = engine.info, let aspect = info.pixelAspect, aspect.isFinite, aspect > 0 else { return 1 }
        return info.rotation % 180 == 0 ? aspect : 1 / aspect
    }

    /// The decoded picture on screen now, for room screens and resume artwork.
    func displayedPicture() -> CVPixelBuffer? {
        heldStill.picture ?? MainThreadWork.shownPicture(engine.displayLayer.sampleBufferRenderer)
    }

    /// The window renderer `displayedPicture()` reads, for a room mirror that
    /// polls it off the main thread (its timebase is the playback clock).
    var displayedPictureRenderer: AVSampleBufferVideoRenderer { engine.displayLayer.sampleBufferRenderer }

    /// One-line engine snapshot for the playback trace.
    var diagnostics: String { engine.diagnostics }

    var hasDisplayedPicture: Bool { MainThreadWork.shownPicture(engine.videoRenderer) != nil }

    /// This file has had a picture on this screen. Asked of the renderer until the first yes and not after it: the
    /// player looks four times a second through the whole film. Another file or another screen begins again; a jump
    /// keeps the last picture up and does not.
    var hasShownAnyPicture: Bool {
        shownPicture.answer(isReady: isReadyToPlay) { hasDisplayedPicture }
    }

    @ObservationIgnored private var shownPicture = ShownPictureMemory()

    // MARK: Parity with the Stage A adapter (what PlayerView reads today)

    /// Coded size, turned for display (KSPlayer's `naturalSize`).
    var naturalSize: CGSize {
        guard let info = engine.info else { return .zero }
        let width = Int(info.width) * (containerStereo?.fullResolutionPerEye == true ? 2 : 1)
        let size = CGSize(width: width, height: Int(info.height))
        return info.rotation % 180 == 0 ? size : CGSize(width: size.height, height: size.width)
    }

    /// Frame-packed 3D the container declares (Matroska StereoMode, MP4 st3d).
    var containerStereo: NativeStereoLayout? { isPlayingBaseView ? nil : engine.info?.stereo }
    var isPlayingBaseView: Bool { engine.isPlayingBaseView }
    var baseViewReason: NativeMVCFallback? { engine.baseViewReason }
    var containerProjection: PictureProjection? { engine.info?.projection }
    var isSeekable: Bool { duration > 0 }
    var supportsAudioTiming: Bool { engine.info?.selectedAudio != nil }
    var isPassingThroughAudio: Bool { engine.isPassingThroughAudio }

    var pcmBoost: PlayerPCMBoost { engine.pcmBoost }
    var boostRoute: PlayerPCMBoost.Route {
        guard isReadyToPlay, engine.state == .playing || engine.state == .paused else { return .waiting }
        guard supportsAudioTiming else { return .noAudio }
        return isPassingThroughAudio ? .passthrough : .decoded
    }

    /// Presentation time of the picture on screen, if any (decoder watchdogs).
    var renderedVideoFrameTime: TimeInterval? { hasDisplayedPicture ? engine.currentTime : nil }

    /// Changes whenever a different picture reaches the screen.
    var renderedVideoFrameGeneration: UInt64 {
        if generationProbe.poll(MainThreadWork.shownPicture(engine.videoRenderer)) { frameGeneration &+= 1 }
        return frameGeneration
    }

    /// A progressing clock is not evidence that the renderer changed pictures.
    /// Keep independent cursors: the clock sampler must not consume a frame
    /// that the recovery monitor has not observed yet.
    func pollNewDisplayedFrame() -> Bool { lookForNewPicture(mayRest: false) != nil }

    /// The same question for a look that comes round through the whole film. While that is going well it `mayRest`:
    /// the renderer is then asked less often and not on the main thread. Gives the film's time of the question.
    func lookForNewPicture(mayRest: Bool) -> TimeInterval? {
        pictureWatch.look(at: engine.currentTime, mayRest: mayRest, ask: { engine.videoRenderer.displayedPixelBuffer() }) { take in
            engine.askVideoRenderer { renderer in take { renderer.displayedPixelBuffer() } }
        }
    }

    @ObservationIgnored private var generationProbe = DisplayedPictureProbe()
    @ObservationIgnored private let pictureWatch = DisplayedPictureWatch()
    @ObservationIgnored private var frameGeneration: UInt64 = 0

    var isHoldingPlaybackClock: Bool {
        Self.defersVideoRecovery(state: engine.state, seekPending: pendingSeek != nil)
    }

    static func defersVideoRecovery(state: NativeEnginePlayer.State, seekPending: Bool) -> Bool {
        state == .buffering || seekPending
    }

    /// A skip is decided by what is on screen and by the engine, never by a
    /// stopwatch alone. While the engine is still fetching the target nothing
    /// is decided, however long a slow link takes: its own no-progress limit
    /// turns a dead link into a failure. Once it has settled, the target
    /// picture means the skip landed; no new picture within the grace period
    /// means it can't be confirmed.
    /// - Parameter elapsed: time since the engine last stopped fetching for
    ///   this skip, not since the skip was asked for.
    /// - Parameter grace: how long a settled skip may wait for its picture.
    ///   A frame step's paused seek always presents a new picture, so it
    ///   waits for it up to the engine's no-progress limit instead.
    static func seekResult(state: NativeEnginePlayer.State, pictureChanged: Bool, elapsed: TimeInterval,
                           grace: TimeInterval = seekPictureGrace) -> Bool? {
        if pictureChanged && (state == .playing || state == .paused) { return true }
        switch state {
        case .buffering, .opening: return nil
        case .failed: return false
        case .idle, .playing, .paused, .ended: return elapsed >= grace ? false : nil
        }
    }

    /// The settled wait for a skip's picture. Only a frame step's own paused
    /// seek, still paused, gets the long bound: under load its picture can
    /// take longer than the ordinary grace (measured: 1.5 s ran out once in
    /// a 5,000-test process) and "Couldn't seek" would be wrong.
    static func seekPictureWait(frameStep: Bool, state: NativeEnginePlayer.State, noProgressLimit: TimeInterval) -> TimeInterval {
        frameStep && state == .paused ? max(seekPictureGrace, noProgressLimit) : seekPictureGrace
    }

    nonisolated static let seekPictureGrace: TimeInterval = 1.5

    func thumbnail() -> CGImage? {
        guard let buffer = displayedPicture() else { return nil }
        var image: CGImage?
        return VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image) == noErr ? image : nil
    }

    // MARK: Authored episode

    private struct Section {
        let range: Range<TimeInterval>
        var active: Bool
        var presentedPicture = false
        var finished = false
    }

    private var section: Section?
    var authoredSection: Range<TimeInterval>? { section?.range }
    /// The episode limit where the viewer asked to be: judged on a waiting seek target, as `currentTime` is.
    var activeAuthoredSection: Range<TimeInterval>? {
        section.flatMap { section in
            (heldSeek.map { section.range.contains($0.target) } ?? section.active) ? section.range : nil
        }
    }
    var completedSectionEnd: TimeInterval? { section.flatMap { $0.finished ? $0.range.upperBound : nil } }
    /// Where the engine is, or stopped. `currentTime` answers with the episode's
    /// end once playback ended inside it, also when only its data ran out.
    var enginePosition: TimeInterval { engine.currentTime }
    /// The data ran out far from the episode's end: it is not finished, and its
    /// end is not the place to show or to save.
    func episodeBrokeOff() { section?.finished = false }

    // MARK: Private

    var hardwareDecodingEnabled: Bool {
        get { engine.hardwareDecodingEnabled }
        set { engine.hardwareDecodingEnabled = newValue }
    }

    let engine: NativeEnginePlayer
    private let openSource: (StreamInfo, URLSessionConfiguration) -> Task<NativeMediaInput, Error>
    let sourceConfiguration = URLSessionConfiguration.ephemeral
    private var opening: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var pendingSeek: (target: TimeInterval, startPicture: CVPixelBuffer?, completion: (Bool) -> Void)?
    /// The newest target asked for while `pendingSeek` had not settled.
    ///
    /// Every seek restarts the engine: its feeds are stopped, both renderers
    /// flushed and the file read again, with the main thread waiting on each
    /// step. A held arrow key or a run of Skip presses used to do all of that
    /// per press. Now the first press goes straight through, later ones only
    /// replace this target, and it is sent when the pending seek settles: a
    /// burst costs two restarts. Nothing waits on a timer before the first.
    @ObservationIgnored private var heldSeek: (target: TimeInterval, completion: (Bool) -> Void)?
    /// When `pendingSeek` was sent to the engine.
    @ObservationIgnored private var pendingSeekSentAt: TimeInterval = 0
    /// A held target never waits longer than this behind a seek that cannot
    /// settle (a slow link still buffering the first target). Past it the
    /// newer target interrupts the pending one, as every seek used to.
    nonisolated static let heldSeekLimit: TimeInterval = 0.5
    /// Tests shorten it; the app uses the default.
    @ObservationIgnored var heldSeekLimit: TimeInterval = VPPlaybackSession.heldSeekLimit
    /// Every target sent to the engine (tests).
    @ObservationIgnored var onSeekSent: ((TimeInterval) -> Void)?
    /// Tests: a skip's new picture is not noticed, as when the main thread is busy.
    @ObservationIgnored var overlooksSeekPictures = false

    /// The newest audio delay asked for while the refill of the one before
    /// was still in flight (the same rule as `heldSeek`: each change restarts
    /// the engine at the current position).
    @ObservationIgnored private var heldAudioDelay: TimeInterval?
    @ObservationIgnored private var audioDelayRefillPending = false
    /// Every delay sent to the engine (tests).
    @ObservationIgnored var onAudioDelaySent: ((TimeInterval) -> Void)?
    // A renderer can deliver after the settled-picture grace expires. Keep
    // only the old surface, not a completion that could run a second time.
    @ObservationIgnored private var latePausedSeek: (target: TimeInterval, previous: CVPixelBuffer?)?
    /// When the engine last stopped fetching for the pending skip.
    @ObservationIgnored private var seekSettledAt: TimeInterval?
    private var reportedFinish = false
    private var refusal: StartRefusal?
    /// The saved position this open refused, if any (the file stays closed).
    var startRefusal: StartRefusal? { refusal }
    /// Play asked for before the file finished opening.
    private var wantsPlay = false
    /// An interruption paused the film, and nobody has pressed Play or Pause since.
    private var goesOnAfterInterruption = false
    /// The system has taken the sound away, and nobody has pressed Play since.
    private(set) var isInterrupted = false

    init(muted: Bool = false, noProgressTimeout: TimeInterval? = nil,
         openSource: @escaping (StreamInfo, URLSessionConfiguration) -> Task<NativeMediaInput, Error> = NativeEngineSource.openTask) {
        self.openSource = openSource
        engine = NativeEnginePlayer(muted: muted)
        if let noProgressTimeout { engine.noProgressTimeout = noProgressTimeout }
        view.attach(engine.displayLayer)
        engine.isSeen = { [weak view] in view?.isSeen ?? false }
        PlayerSoundStageRegistry.shared.register(engine)
        subtitles.onSelectionChanged = { [weak engine, weak subtitles] shown in
            // Another kind of track (an added file) is not read from the film.
            let chosen = [subtitles?.selected, subtitles?.secondTrack].compactMap { ($0 as? NativeSubtitleTrack)?.trackID }
            engine?.shownSubtitleTracks = shown ? Set(chosen) : nil
            engine?.showsSubtitles = shown
        }
    }

    // MARK: Transport

    func prepare(_ request: Request) {
        close()
        self.request = request
        engine.showsSubtitles = !request.startsWithSubtitlesOff
        wantsPlay = request.autoplay
        goesOnAfterInterruption = false
        isInterrupted = false
        setState(.preparing)
        initialPosition = request.start
        let stream = request.stream
        let previous = opening
        let configuration = sourceConfiguration
        opening = Task { [weak self, openSource] in
            // A cancelled open may still be unwinding its network read.
            // One-link providers cannot accept its replacement until it exits.
            await previous?.value
            guard !Task.isCancelled else { return }
            let input: NativeMediaInput
            do {
                let worker = openSource(stream, configuration)
                input = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
            } catch {
                // A cancelled attempt (close, a newer prepare) must not record
                // its failure: the next attempt would read it as its own.
                guard !Task.isCancelled else { return }
                self?.fail(error)
                return
            }
            guard let self, !Task.isCancelled else { return }
            let autoplay = self.wantsPlay
            await self.engine.open(input, at: request.start, autoplay: autoplay,
                                   preferredAudio: request.preferredAudio, selectAudio: request.selectAudio) { [weak self] opened in
                self?.applyRules(request, to: opened) ?? request.start
            }
            guard !Task.isCancelled else { return }
            if let refusal = self.refusal {
                self.engine.close()
                self.finishOnce(refusal, state: .failed("\(refusal)"))
                return
            }
            // Play or Pause can arrive while the file is opening.
            if self.wantsPlay != autoplay { self.wantsPlay ? self.engine.play() : self.engine.pause() }
            self.loadInfo()
            if request.selectsDefaultSubtitle, self.subtitles.selected == nil,
               let track = self.subtitles.tracks.first(where: { ($0 as? NativeSubtitleTrack)?.isEnabled == true }) {
                self.subtitles.select(track)
            }
            self.startTicking()
        }
    }

    func play() {
        cancelFrameStep()
        releaseStill()
        latePausedSeek = nil
        wantsPlay = true
        goesOnAfterInterruption = false
        isInterrupted = false
        engine.play()
    }

    func pause() {
        wantsPlay = false
        goesOnAfterInterruption = false
        engine.pause()
    }

    /// The system takes the sound away, for a call. It can say so twice.
    func interruptionBegan() {
        let goesOn = goesOnAfterInterruption || wantsPlay
        pause()
        goesOnAfterInterruption = goesOn
        isInterrupted = true
    }

    /// And gives it back. A film that the viewer had paused, before or meanwhile, stays paused.
    func interruptionEnded(shouldResume: Bool) {
        isInterrupted = false
        if goesOnAfterInterruption, shouldResume { play() }
        goesOnAfterInterruption = false
    }

    var isPlaying: Bool { engine.state == .playing }

    /// Lets the system's Now Playing and remote Play/Pause drive this session
    /// (the player window's session; tests leave it off). Ends with `shutdown()`
    /// or `endSystemControls()`.
    func beginSystemControls() {
        guard systemControls == nil else { return }
        systemControls = VPPlaybackSystemControls(session: self)
    }

    func endSystemControls() {
        systemControls?.invalidate()
        systemControls = nil
    }

    @ObservationIgnored private(set) var systemControls: VPPlaybackSystemControls?

    /// Reopens the same file at the current position with a new reader and
    /// decoders (the stalled-decoder rebuild), keeping the chosen subtitle,
    /// its timing, the audio track and the play/pause intent.
    func rebuild(at target: TimeInterval? = nil) {
        guard var request else { return }
        // `currentTime` is the newest seek target while one is held.
        let position = target ?? currentTime
        let subtitleID = subtitles.selected?.subtitleID
        let subtitleDelay = subtitles.delay
        request.start = position.isFinite ? max(0, position) : request.start
        request.autoplay = wantsPlay
        request.preferredAudio = selectedAudio ?? request.preferredAudio
        // The position belongs to this file; don't refuse or redirect it again.
        request.rules.validate = nil
        request.rules.start = nil
        request.rules.refusesStartAtEnd = false
        request.startsWithSubtitlesOff = subtitleID == nil
        request.selectsDefaultSubtitle = false
        PlaybackTrace.emit("native session rebuild at=\(position)")
        prepare(request)
        pendingSubtitleRestore = subtitleID.map { ($0, subtitleDelay) }
    }

    @ObservationIgnored private var pendingSubtitleRestore: (id: String, delay: TimeInterval)?

    /// Completes when the target picture is on screen, not just when the clock resumes.
    ///
    /// While an earlier seek has not settled, only the newest target is kept
    /// and it is sent when that seek settles (see `heldSeek`); the targets it
    /// replaced complete with `false`, as an interrupted seek always has.
    func seek(to time: TimeInterval, completion: @escaping (Bool) -> Void = { _ in }) {
        guard time.isFinite, engine.info != nil else { completion(false); return }
        if holdsSeek(to: time) {
            let superseded = heldSeek
            heldSeek = (time, completion)
            superseded?.completion(false)
            return
        }
        send(seekTo: time, completion: completion)
    }

    /// A newer target waits only behind an ordinary seek that is still
    /// settling. A frame step's own seek is exact and its still already
    /// covers the picture, so it is never held, and nothing is held behind it
    /// (its picture may take as long as the engine's no-progress limit).
    private func holdsSeek(to time: TimeInterval) -> Bool {
        Self.holdsSeek(pending: pendingSeek != nil,
                       pendingIsFrameStep: pendingSeek.map { steppingSeek == $0.target } ?? false,
                       newIsFrameStep: steppingTo == time,
                       pendingAge: ProcessInfo.processInfo.systemUptime - pendingSeekSentAt, limit: heldSeekLimit)
    }

    nonisolated static func holdsSeek(pending: Bool, pendingIsFrameStep: Bool, newIsFrameStep: Bool,
                                      pendingAge: TimeInterval, limit: TimeInterval) -> Bool {
        pending && !pendingIsFrameStep && !newIsFrameStep && pendingAge < limit
    }

    private func send(seekTo time: TimeInterval, completion: @escaping (Bool) -> Void) {
        // An older target that was still waiting is replaced by this one.
        let superseded = heldSeek
        heldSeek = nil
        #if os(visionOS)
        frameEffects.processing.seek()
        #endif
        let interrupted = pendingSeek
        latePausedSeek = nil
        cancelFrameStep()
        let step = steppingTo == time
        if !step { releaseStill() }
        steppingSeek = step ? time : nil
        let previous = engine.videoRenderer.displayedPixelBuffer()
        if let previous { pictureWatch.reset(to: previous) } else { pictureWatch.dropQuestions() }
        pendingSeek = (time, previous, completion)
        pendingSeekSentAt = ProcessInfo.processInfo.systemUptime
        seekSettledAt = nil
        if var current = section {
            // Seeking out of the episode plays the whole file; seeking back restores the limit.
            current.active = current.range.contains(time)
            current.presentedPicture = false
            current.finished = false
            section = current
            engine.setPresentationEnd(current.active ? current.range.upperBound : nil)
        }
        let resume = engine.state == .playing
        engine.seek(to: time, frameStep: step)
        onSeekSent?(time)
        if resume { engine.play() }
        reportedFinish = false
        setState(.seeking)
        interrupted?.completion(false)
        superseded?.completion(false)
    }

    /// Sends the newest waiting target, if any. Called when the pending seek
    /// settles, and from the clock once it has waited `heldSeekLimit`.
    private func sendHeldSeek() {
        guard let held = heldSeek else { return }
        heldSeek = nil
        guard engine.info != nil else { held.completion(false); return }
        send(seekTo: held.target, completion: held.completion)
    }

    /// A waiting target that will not be sent (the file closed or playback
    /// failed): reported like an interrupted seek.
    private func dropHeldSeek() {
        let held = heldSeek
        heldSeek = nil
        held?.completion(false)
    }

    /// A preview clock can already equal the target while the old picture
    /// remains. Only the same paused seek's replacement surface is proof.
    func consumeLatePausedSeekPicture(at target: TimeInterval) -> Bool {
        guard let late = latePausedSeek, late.target == target, pendingSeek == nil,
              engine.state == .paused, abs(engine.currentTime - target) <= 0.05,
              DisplayedPictureProbe.changed(from: late.previous, to: engine.videoRenderer.displayedPixelBuffer())
        else { return false }
        latePausedSeek = nil
        return true
    }

    func selectAudio(_ index: Int32) {
        guard audioTracks.contains(where: { $0.id == index }) else { return }
        engine.selectAudioTrack(index)
        selectedAudio = index
        for track in audioTracks { track.isEnabled = track.id == index }
    }

    /// The delay asked for last, whether or not the engine has taken it yet.
    var audioDelay: TimeInterval { heldAudioDelay ?? engine.audioDelay }

    /// Each change refills the engine from the current position. The first
    /// goes straight through; while its refill is in flight only the newest
    /// value is kept, and it is applied when the engine has refilled.
    @discardableResult
    func setAudioDelay(_ seconds: TimeInterval) -> Bool {
        guard audioDelayRefillInFlight else { return apply(audioDelay: seconds) }
        // The engine's own bounds (`NativeEnginePlayer.setAudioDelay`), since it is not asked yet.
        guard seconds.isFinite, abs(seconds) <= 2 else { return false }
        heldAudioDelay = seconds
        return true
    }

    private var audioDelayRefillInFlight: Bool {
        audioDelayRefillPending && (engine.state == .buffering || engine.state == .opening)
    }

    private func apply(audioDelay seconds: TimeInterval) -> Bool {
        heldAudioDelay = nil
        let before = engine.audioDelay
        guard engine.setAudioDelay(seconds) else { return false }
        onAudioDelaySent?(seconds)
        // Only a value that changed with a file open restarts the engine.
        audioDelayRefillPending = engine.audioDelay != before && engine.state == .buffering
        return true
    }

    func useRenderer(_ renderer: AVSampleBufferVideoRenderer?) {
        let next = renderer ?? engine.displayLayer.sampleBufferRenderer
        guard next !== engine.videoRenderer else { return }
        // A window and a room can both retain pictures. A renderer swap is
        // not proof of a seek; compare against the new renderer's old frame.
        latePausedSeek = nil
        releaseStill()
        if pendingSeek != nil {
            pendingSeek?.startPicture = next.displayedPixelBuffer()
            seekSettledAt = nil
        }
        engine.attachVideoRenderer(next)
        pictureWatch.dropQuestions()
        shownPicture = .init()
    }

    /// Closes the file and stops answering the system's controls (the
    /// window is done with this session).
    func shutdown(keepingPicture: Bool = false) {
        onStateChanged = nil
        onFinish = nil
        onTimeChanged = nil
        onBufferChanged = nil
        onReplayAsked = nil
        endSystemControls()
        close(keepingPicture: keepingPicture)
    }

    func close(keepingPicture: Bool = false) {
        cancelFrameStep()
        releaseStill()
        #if os(visionOS)
        pictureAdjustments.reset(in: frameEffects)
        frameEffects.close()
        #endif
        // A replacement must still be able to join a cancelled open.
        opening?.cancel()
        ticker?.cancel(); ticker = nil
        latePausedSeek = nil
        let interrupted = pendingSeek
        pendingSeek = nil
        interrupted?.completion(false)
        dropHeldSeek()
        let waitingDelay = heldAudioDelay
        heldAudioDelay = nil
        audioDelayRefillPending = false
        engine.close(keepingPicture: keepingPicture)
        // The newest delay is the viewer's choice; with nothing open it is only stored.
        if let waitingDelay { _ = engine.setAudioDelay(waitingDelay) }
        subtitles.reset()
        section = nil
        refusal = nil
        reportedFinish = false
        isReadyToPlay = false
        hasStartedPlaying = false
        pendingSubtitleRestore = nil
        duration = 0
        chapters = []
        audioTracks = []
        selectedAudio = nil
        lastReportedBuffer = -1
        pictureWatch.reset()
        shownPicture = .init()
        generationProbe.reset()
        request = nil
        if state != .idle { setState(.idle) }
    }

    // MARK: Rules and info

    private func applyRules(_ request: Request, to opened: NativeEnginePipeline.Opened) -> TimeInterval {
        let duration = opened.duration ?? 0
        let seekable = duration > 0
        let chapters = opened.chapters.map { Chapter(start: $0.startTime, end: $0.endTime, title: $0.title) }
        let rules = request.rules
        if rules.refusesStartAtEnd, seekable, opened.durationFromStreams, request.start > 0, request.start >= duration {
            refusal = .atOrBeyondEnd(requested: request.start, duration: duration)
        } else if seekable, let refused = rules.validate?(request.start, chapters, duration) {
            refusal = refused
        }
        var start = request.start
        if start == 0, seekable, let authored = rules.start?(chapters, duration), authored.isFinite, authored > 0,
           authored < duration {
            start = authored
        }
        initialPosition = start
        section = nil
        if seekable, opened.videoTrack >= 0, let range = rules.section?(chapters, duration),
           range.lowerBound.isFinite, range.lowerBound >= 0, range.upperBound.isFinite,
           range.lowerBound < range.upperBound, range.upperBound < duration {
            section = Section(range: range, active: range.contains(start))
        }
        engine.setPresentationEnd(section.flatMap { $0.active ? $0.range.upperBound : nil })
        return start
    }

    private func loadInfo() {
        guard let info = engine.info else { return }
        duration = info.duration ?? 0
        chapters = info.chapters.map { Chapter(start: $0.startTime, end: $0.endTime, title: $0.title) }
        audioTracks = info.audioTracks.map { AudioTrack($0, selected: $0.index == info.selectedAudio) }
        selectedAudio = info.selectedAudio
        subtitles.setTracks(info.subtitles.map(NativeSubtitleTrack.init))
        if let restore = pendingSubtitleRestore {
            pendingSubtitleRestore = nil
            subtitles.delay = restore.delay
            subtitles.select(subtitles.tracks.first { $0.subtitleID == restore.id })
        }
        view.rotation = info.rotation
    }

    // MARK: Clock

    private func startTicking() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                MainThreadWork.timed(.session) { self?.tick() }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    @ObservationIgnored private var lastDiagnosticAt: TimeInterval = 0
    #endif

    private func tick() {
        #if DEBUG && targetEnvironment(simulator)
        let uptime = ProcessInfo.processInfo.systemUptime
        if FunctionalSimulatorQA.isEnabled, uptime - lastDiagnosticAt >= 2 {
            lastDiagnosticAt = uptime
            PlaybackTrace.emit("native engine diagnostics \(engine.diagnostics)")
        }
        #endif
        if let info = engine.info, view.rotation != info.rotation { view.rotation = info.rotation }
        // Every exit releases the still; this is the backstop. A still must
        // never stand over a moving picture.
        if engine.state == .playing { releaseStill() }
        switch engine.state {
        case .failed(let message):
            guard !reportedFinish else { return }
            fail(NSError(domain: "VPStudio.NativeEngine", code: 1, userInfo: [NSLocalizedDescriptionKey: message]))
            return
        case .ended:
            // The seek before a waiting one ran into the end. The viewer has already asked to be elsewhere.
            if heldSeek != nil { sendHeldSeek(); return }
            // Once: `episodeBrokeOff` may take it back.
            if !reportedFinish, section?.active == true, engine.presentationEnd != nil { section?.finished = true }
            finishOnce(nil, state: .ended)
        case .playing, .paused:
            if !isReadyToPlay {
                // Opening starts the seek worker asynchronously. Keep the
                // request's preroll choice until that seek has actually
                // finished; track selection can arrive at readiness.
                engine.showsSubtitles = subtitles.selected != nil
                isReadyToPlay = true
                if let info = engine.info {
                    PlaybackTrace.emit("native engine ready \(info.width)x\(info.height) decodes=\(info.decodesVideo) hw=\(info.hardwareDecode) audio=\(info.audioTracks.count) subtitles=\(info.subtitles.count) "
                        + NativeOpeningDelivery.film(transfer: info.transfer, frameRate: info.frameRate, dolbyVision: info.dolbyVisionProfile))
                }
            }
            if engine.state == .playing { hasStartedPlaying = true }
            if let current = section, current.active, !current.presentedPicture,
               current.range.contains(engine.currentTime), hasDisplayedPicture {
                section?.presentedPicture = true
            }
            completeSeekIfShown()
            // The engine has refilled: a delay that waited for it is applied now.
            audioDelayRefillPending = false
            if let waiting = heldAudioDelay { _ = apply(audioDelay: waiting) }
            if pendingSeek == nil { setState(engine.state == .playing ? .playing : .paused) }
        case .buffering:
            completeSeekIfShown()
            // A frame step's own paused seeks are not a stall to show.
            if pendingSeek == nil, resolvingFrameStep == nil { setState(.buffering) }
        case .idle, .opening:
            break
        }
        subtitles.update(at: currentTime)
        systemControls?.update()
        onTimeChanged?(currentTime, duration)
        let buffered = bufferedTime
        if abs(buffered - lastReportedBuffer) >= 0.1 {
            lastReportedBuffer = buffered
            onBufferChanged?(buffered)
        }
    }

    private var lastReportedBuffer: TimeInterval = -1

    private func completeSeekIfShown() {
        guard let seek = pendingSeek else { sendHeldSeek(); return }
        if heldSeek != nil, ProcessInfo.processInfo.systemUptime - pendingSeekSentAt >= heldSeekLimit {
            // The pending seek has had its time (a slow link): the newer target interrupts it.
            sendHeldSeek()
            return
        }
        let shown = engine.videoRenderer.displayedPixelBuffer()
        let changed = !overlooksSeekPictures && DisplayedPictureProbe.changed(from: seek.startPicture, to: shown)
        // A detached window renderer may never have a displayed buffer.
        // Only that case can acknowledge a resumed clock without a new
        // surface. Mounted windows and room renderers need a real picture.
        let resumedOffscreen = seek.startPicture == nil && shown == nil && engine.state == .playing
            && view.window == nil && engine.videoRenderer === engine.displayLayer.sampleBufferRenderer
        let now = ProcessInfo.processInfo.systemUptime
        if engine.state == .buffering || engine.state == .opening {
            seekSettledAt = nil
        } else if seekSettledAt == nil {
            seekSettledAt = now
        }
        let waited = seekSettledAt.map { now - $0 } ?? 0
        let grace = Self.seekPictureWait(frameStep: steppingSeek == seek.target, state: engine.state,
                                         noProgressLimit: engine.noProgressTimeout)
        let result = resumedOffscreen ? true
            : Self.seekResult(state: engine.state, pictureChanged: changed, elapsed: waited, grace: grace)
        guard let result else { return }
        pendingSeek = nil
        steppingSeek = nil
        // The final picture is on screen (or the seek gave up): same turn.
        releaseStill()
        if !result, engine.state == .paused {
            latePausedSeek = (seek.target, seek.startPicture)
        }
        seek.completion(result)
        // Same turn, so the session never reports "playing" between the two.
        sendHeldSeek()
    }

    private func fail(_ error: Error) {
        // The record lets startup tell a dead link (renew it) from a file
        // this engine can't play (try the other engine).
        if let stream = request?.stream { NativeEngineFallback.record(stream: stream, error: error) }
        finishOnce(error, state: .failed(IndexerLogSanitizer.redactedErrorMessage(error)))
    }

    private func finishOnce(_ error: Error?, state newState: State) {
        releaseStill()
        setState(newState)
        guard !reportedFinish else { return }
        reportedFinish = true
        latePausedSeek = nil
        let interrupted = pendingSeek
        pendingSeek = nil
        interrupted?.completion(false)
        // Playback failed: nothing that was waiting is sent. At the end none waits (see `tick`).
        dropHeldSeek()
        // A waiting delay is the viewer's choice, as in `close()`: it stays
        // waiting. Storing it in an ended or failed engine would restart
        // that engine, so it is applied if playback runs again (a replay),
        // or stored when the file is closed.
        audioDelayRefillPending = false
        onFinish?(error)
    }

    private func setState(_ newState: State) {
        guard newState != state else { return }
        state = newState
        onStateChanged?(newState)
    }
}

/// The picture the viewer was on when a frame step began, shown as a still
/// while the step presents its candidates. Written on the main thread and
/// read by the room mirror on its own thread.
final class HeldFrameStepPicture: @unchecked Sendable {
    private let lock = NSLock()
    private var held: CVPixelBuffer?
    var picture: CVPixelBuffer? {
        get { lock.withLock { held } }
        set { lock.withLock { held = newValue } }
    }
}
