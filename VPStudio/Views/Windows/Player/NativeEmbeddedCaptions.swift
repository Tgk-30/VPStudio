#if os(visionOS)
import AVKit
import SwiftUI

enum NativeEmbeddedCaptionPolicy {
    @discardableResult
    static func clearRetainedNativeCue(preservingMediaSelection: Bool = false,
                                       isPlaying: Bool = false, playbackRate: Float = 0,
                                       isAutomatic: Bool, clear: () -> Void,
                                       restoreExplicit: () -> Void, restoreAutomatic: () -> Void) -> Bool {
        // A selected HLS subtitle rendition is part of the active media graph.
        // Clearing/restoring it can discard HEVC references during a paused
        // seek. Preserve paused/waiting graphs; an actively playing renderer
        // can refresh the same choice to remove AVKit's retained expanded cue.
        let canRefreshWhilePlaying = isPlaying && playbackRate.isFinite && playbackRate > 0
        guard !preservingMediaSelection || canRefreshWhilePlaying else { return false }
        clear()
        if isAutomatic { restoreAutomatic() } else { restoreExplicit() }
        return true
    }

    static func shouldRetryRetainedCueClear(didClear: Bool, playbackRate: Float) -> Bool {
        !didClear && playbackRate.isFinite && playbackRate > 0
    }

    static func shouldDeferRetainedCueClear(preservingMediaSelection: Bool, playbackRate: Float) -> Bool {
        preservingMediaSelection && (!playbackRate.isFinite || playbackRate <= 0)
    }

    static func canRefreshExpandedCaption(isExpanded: Bool, isTransitioning: Bool,
                                          isPlaying: Bool, playbackRate: Float) -> Bool {
        isExpanded && !isTransitioning && isPlaying && playbackRate.isFinite && playbackRate > 0
    }

    static func canRenewReturnedAuthoredCaption(isEmbedded: Bool, isTransitioning: Bool,
                                                isPlaying: Bool, playbackRate: Float) -> Bool {
        isEmbedded && !isTransitioning && isPlaying && playbackRate.isFinite && playbackRate > 0
    }

    static func isSamePausedBindingTime(_ actual: CMTime, as held: CMTime) -> Bool {
        // The same held frame can survive a tiny Core Media clock rounding
        // when AVKit reattaches the player. Never accept a different epoch or
        // a clock advance large enough to be a new user seek.
        actual.isNumeric && held.isNumeric && actual.epoch == held.epoch
            && actual.seconds >= 0 && held.seconds >= 0 && abs(actual.seconds - held.seconds) <= 0.001
    }

    static func appRendersCaptions(isExpanded: Bool, isTransitioning: Bool) -> Bool {
        !isTransitioning && !isExpanded
    }

    static func showsEmbeddedCaptions(isExpanded: Bool) -> Bool { !isExpanded }

    static func captionTime(itemTime: CMTime, fallback: Double) -> CMTime? {
        if itemTime.isNumeric, itemTime.epoch == 0, itemTime.seconds.isFinite,
           CMTimeCompare(itemTime, .zero) >= 0 { return itemTime }
        guard fallback.isFinite, fallback >= 0 else { return nil }
        return CMTime(seconds: fallback, preferredTimescale: 60_000)
    }

    static func nativeWebVTTMaskRule() -> AVTextStyleRule? {
        AVTextStyleRule(textMarkupAttributes: [
            kCMTextMarkupAttribute_ForegroundColorARGB as String: [0.0, 0.0, 0.0, 0.0],
            kCMTextMarkupAttribute_BackgroundColorARGB as String: [0.0, 0.0, 0.0, 0.0],
            kCMTextMarkupAttribute_CharacterBackgroundColorARGB as String: [0.0, 0.0, 0.0, 0.0],
            // The system caption style can still draw its window around clear
            // text. It's as large as the text, so leave it nothing to surround.
            kCMTextMarkupAttribute_RelativeFontSize as String: 1.0,
            kCMTextMarkupAttribute_CharacterEdgeStyle as String: kCMTextMarkupCharacterEdgeStyle_None,
        ])
    }

    static func styleRule(fontSize: Double, appearance: SubtitleTextAppearance) -> AVTextStyleRule? {
        // AVFoundation applies these defaults only to WebVTT, not MP4 text or bitmap captions.
        let rgb = appearance.rgb
        return AVTextStyleRule(textMarkupAttributes: [
            kCMTextMarkupAttribute_RelativeFontSize as String: PlayerCaptionSizePolicy.scale(for: fontSize) * 100,
            kCMTextMarkupAttribute_ForegroundColorARGB as String: [1, rgb.red, rgb.green, rgb.blue],
            kCMTextMarkupAttribute_BackgroundColorARGB as String: [appearance.backgroundOpacity, 0, 0, 0],
        ])
    }

    static func restoredStyleRules(_ original: [AVTextStyleRule]?) -> [AVTextStyleRule] {
        // A nil reset crashes MediaToolbox in the visionOS 27 simulator.
        original ?? []
    }

    static func text(from strings: [NSAttributedString]) -> String? {
        let text = strings.prefix(64).map { String($0.string.prefix(8_192)) }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : String(text.prefix(8_192))
    }

    static func nativeWebVTTCueDuration(from buffers: [Any]) -> CMTime? {
        nativeCueDuration(from: buffers, subtypes: [kCMSubtitleFormatType_WebVTT])
    }

    static func nativeTimedTextCueDuration(from buffers: [Any]) -> CMTime? {
        nativeCueDuration(from: buffers, subtypes: [kCMSubtitleFormatType_WebVTT, kCMSubtitleFormatType_3GText])
    }

    private static func nativeCueDuration(from buffers: [Any], subtypes: [FourCharCode]) -> CMTime? {
        guard buffers.count == 1, let value = buffers.first,
              CFGetTypeID(value as CFTypeRef) == CMSampleBufferGetTypeID() else { return nil }
        let sample = value as! CMSampleBuffer
        guard CMSampleBufferGetNumSamples(sample) == 1,
              let description = CMSampleBufferGetFormatDescription(sample),
              [kCMMediaType_Text, kCMMediaType_Subtitle].contains(CMFormatDescriptionGetMediaType(description)),
              subtypes.contains(CMFormatDescriptionGetMediaSubType(description)) else { return nil }
        // A resumed or refreshed cue can be clipped at its output timestamp.
        // Its full coded duration would extend the displayed cue past its end.
        let duration = CMSampleBufferGetOutputDuration(sample)
        guard duration.isNumeric, duration.epoch == 0, duration.seconds.isFinite, CMTimeCompare(duration, .zero) > 0 else { return nil }
        return duration
    }

}

struct NativeCaptionSelectionHistory {
    struct State {
        let cues: NativeCaptionCueCache
        let isWebVTT: Bool
    }
    private var entries: [(selection: AnyHashable, state: State)] = []
    var count: Int { entries.count }

    mutating func remember(selection: AnyHashable, cues: NativeCaptionCueCache, isWebVTT: Bool) {
        entries.removeAll { $0.selection == selection }
        guard cues.count > 0, !cues.isAmbiguous else { return }
        var proved = cues
        proved.flushPending()
        entries.append((selection, State(cues: proved, isWebVTT: isWebVTT)))
        if entries.count > 4 { entries.removeFirst() }
    }

    mutating func take(selection: AnyHashable) -> State? {
        guard let index = entries.firstIndex(where: { $0.selection == selection }) else { return nil }
        return entries.remove(at: index).state
    }

    mutating func removeAll() { entries.removeAll() }
}

/// Timed captions use app appearance in the window. AVKit owns expanded captions;
/// its public content overlay is detached in the tested native experience.
@MainActor
final class NativeEmbeddedCaptionRelay: NSObject, @preconcurrency AVPlayerItemLegibleOutputPushDelegate {
    private(set) var output = AVPlayerItemLegibleOutput()
    private(set) weak var item: AVPlayerItem?
    private(set) var hasConfirmedNativeWebVTT = false
    private var rendersInApp = true
    private var awaitsRefreshedCue = false
    private var receivedNonTextRepresentation = false
    private var needsNativeCaptionClear = false
    private var lastPublishedText: String?
    private var lastTextTime: CMTime?
    private(set) var timingOutput: AVPlayerItemLegibleOutput?
    private var clearsInitialWindowedFallback: Bool
    private var cueCache = NativeCaptionCueCache()
    private var selectionCueHistory = NativeCaptionSelectionHistory()
    private let selection: (() -> AnyHashable?)?
    private var outputSelection: AnyHashable?
    private var nativeClearSelection: AnyHashable?
    private var nativeClearSawOff = false
    private var nativeClearTask: Task<Void, Never>?
    private let clearNativeCaption: (() -> Bool)?
    private let shouldDeferNativeCaptionClear: (() -> Bool)?
    private let shouldDeferCaptionOutputRefresh: (() -> Bool)?
    private var captionOutputRefreshDeferred = false
    private let onPresentationChange: () -> Void
    var onText: (String?) -> Void
    #if DEBUG && targetEnvironment(simulator)
    private let qaCaptionTraceIsEnabled = FunctionalSimulatorQA.isEnabled
        && ProcessInfo.processInfo.environment["VPSTUDIO_QA_NATIVE_CAPTION_TRACE"] == "1"
    private var qaCaptionTraceCount = 0
    private var qaLastCaptionReadState: String?

    private func traceCaptionState(_ event: String, at time: CMTime? = nil, sampleDuration: CMTime? = nil) {
        guard qaCaptionTraceIsEnabled, qaCaptionTraceCount < 128 else { return }
        qaCaptionTraceCount += 1
        let eventCode = ["timing": 1, "text-cue": 2, "text-clear": 3,
            "flush-text-before": 4, "flush-text-after": 5,
            "flush-timing-before": 6, "flush-timing-after": 7,
            "read-empty": 8, "read-cached": 9, "read-outside-cue": 10,
            "read-blocked": 11, "read-fallback": 12,
            "read-handoff-empty": 13, "read-handoff-cached": 14,
            "refresh-before": 15, "refresh-after": 16,
            "ownership-app": 17, "ownership-native": 18][event] ?? 0
        func seconds(_ value: CMTime?) -> Double {
            guard let value, value.isNumeric, value.seconds.isFinite else { return -1 }
            return value.seconds
        }
        let masked = item?.textStyleRules?.contains {
            ($0.textMarkupAttributes[kCMTextMarkupAttribute_ForegroundColorARGB as String] as? [NSNumber])?
                .first?.doubleValue == 0
        } ?? false
        PlaybackTrace.emit("QA native caption state n=\(qaCaptionTraceCount) code=\(eventCode) event=\(event) time=\(seconds(time)) "
            + "itemTime=\(seconds(item?.currentTime())) duration=\(seconds(item?.duration)) sampleDuration=\(seconds(sampleDuration)) "
            + "cues=\(cueCache.count) pendingText=\(cueCache.qaPendingTextCount) pendingTiming=\(cueCache.qaPendingTimingCount) "
            + "revision=\(cueCache.revision) ambiguous=\(cueCache.isAmbiguous) webVTT=\(hasConfirmedNativeWebVTT) "
            + "lastTime=\(seconds(lastTextTime)) hasText=\(lastPublishedText != nil) inApp=\(rendersInApp) "
            + "awaiting=\(awaitsRefreshedCue) suppressed=\(output.suppressesPlayerRendering) masked=\(masked)")
    }

    private func traceCaptionRead(_ outcome: String, at time: CMTime) {
        guard qaCaptionTraceIsEnabled, qaCaptionTraceCount < 128 else { return }
        let state = "\(outcome):\(cueCache.count):\(cueCache.revision):\(output.suppressesPlayerRendering):\(lastPublishedText != nil)"
        guard state != qaLastCaptionReadState else { return }
        qaLastCaptionReadState = state
        traceCaptionState(outcome, at: time)
    }
    #endif

    init(item: AVPlayerItem, preservesNativeCueUntilReady: Bool = false, clearsInitialWindowedFallback: Bool = false,
         selection: (() -> AnyHashable?)? = nil,
         clearNativeCaption: (() -> Bool)? = nil,
         shouldDeferNativeCaptionClear: (() -> Bool)? = nil,
         shouldDeferCaptionOutputRefresh: (() -> Bool)? = nil,
         onPresentationChange: @escaping () -> Void = {},
         onText: @escaping (String?) -> Void) {
        self.item = item
        self.selection = selection
        outputSelection = selection?()
        self.clearsInitialWindowedFallback = clearsInitialWindowedFallback && !preservesNativeCueUntilReady
        awaitsRefreshedCue = preservesNativeCueUntilReady
        needsNativeCaptionClear = preservesNativeCueUntilReady
        self.clearNativeCaption = clearNativeCaption
        self.shouldDeferNativeCaptionClear = shouldDeferNativeCaptionClear
        self.shouldDeferCaptionOutputRefresh = shouldDeferCaptionOutputRefresh
        self.onPresentationChange = onPresentationChange
        self.onText = onText
        super.init()
        output.setDelegate(self, queue: .main)
        output.suppressesPlayerRendering = !preservesNativeCueUntilReady && (selection == nil || outputSelection != nil)
        item.add(output)
        attachTimingOutput(to: item)
    }

    func renderInApp(_ enabled: Bool) {
        synchronizeSelection()
        let changedOwnership = rendersInApp != enabled
        let previousSuppression = output.suppressesPlayerRendering
        rendersInApp = enabled
        if !enabled {
            clearsInitialWindowedFallback = false
            needsNativeCaptionClear = true
        }
        if changedOwnership || !captionOutputRefreshDeferred { updateRenderingOwnership() }
        if enabled, !output.suppressesPlayerRendering { publishText(nil) }
        #if DEBUG && targetEnvironment(simulator)
        if changedOwnership { traceCaptionState(enabled ? "ownership-app" : "ownership-native") }
        #endif
        if changedOwnership, previousSuppression == output.suppressesPlayerRendering { onPresentationChange() }
    }

    private func updateRenderingOwnership() {
        let previousSuppression = output.suppressesPlayerRendering
        defer {
            if previousSuppression != output.suppressesPlayerRendering { onPresentationChange() }
        }
        guard item != nil else { output.suppressesPlayerRendering = false; return }
        output.suppressesPlayerRendering = rendersInApp && !awaitsRefreshedCue && !receivedNonTextRepresentation
            && (selection == nil || outputSelection != nil)
        guard output.suppressesPlayerRendering, needsNativeCaptionClear else { return }
        // Keep the paused cue visible without reselecting its HLS graph. The
        // retained native presentation still needs clearing after actual Play.
        guard shouldDeferNativeCaptionClear?() != true else { return }
        // Suppression stops future native cues, but AVKit can retain its last
        // expanded cue. Clear that presentation before the app takes ownership.
        needsNativeCaptionClear = false
        guard let clearNativeCaption else { return }
        beginNativeSelectionClear()
        if !clearNativeCaption() {
            endNativeSelectionClear()
            needsNativeCaptionClear = true
            output.suppressesPlayerRendering = false
        }
    }

    @discardableResult
    func refreshNativePresentation() -> Bool {
        guard item != nil, !rendersInApp, shouldDeferNativeCaptionClear?() != true,
              let clearNativeCaption else { return false }
        synchronizeSelection()
        beginNativeSelectionClear()
        guard clearNativeCaption() else {
            endNativeSelectionClear()
            return false
        }
        return true
    }

    private func beginNativeSelectionClear() {
        endNativeSelectionClear()
        guard selection != nil, let outputSelection else { return }
        nativeClearSelection = outputSelection
        // AVPlayer applies nil -> restored selection asynchronously. Do not
        // rebuild the outputs for our own temporary Off acknowledgement: that
        // requests another native cue and starts a clear/refresh feedback loop.
        // Live selection still gates text(), so a real Off never shows stale text.
        nativeClearTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) }
            catch { return }
            guard let self, !Task.isCancelled else { return }
            endNativeSelectionClear()
            // A persistent Off or a different choice must not be ignored if
            // AVPlayer never acknowledges both halves of the internal clear.
            synchronizeSelection()
        }
    }

    private func endNativeSelectionClear() {
        nativeClearTask?.cancel()
        nativeClearTask = nil
        nativeClearSelection = nil
        nativeClearSawOff = false
    }

    private func publishText(_ text: String?) {
        guard lastPublishedText != text else { return }
        lastPublishedText = text
        onText(text)
    }

    func confirmedText(at time: CMTime) -> String? {
        guard item != nil, time.isNumeric, time.epoch == 0, time.seconds.isFinite,
              CMTimeCompare(time, .zero) >= 0,
              selection == nil || (outputSelection != nil && selection?() == outputSelection) else { return nil }
        // During expansion AVKit warms its renderer while the old window still
        // exists. Only an actual bounded cue may bridge that visual handoff.
        let text = cueCache.text(at: time)
        #if DEBUG && targetEnvironment(simulator)
        traceCaptionRead(text == nil ? "read-handoff-empty" : "read-handoff-cached", at: time)
        #endif
        return text
    }

    func text(at time: CMTime) -> String? {
        guard item != nil, rendersInApp, output.suppressesPlayerRendering,
              time.isNumeric, time.epoch == 0, time.seconds.isFinite, CMTimeCompare(time, .zero) >= 0,
              selection == nil || (outputSelection != nil && selection?() == outputSelection) else {
            #if DEBUG && targetEnvironment(simulator)
            traceCaptionRead("read-blocked", at: time)
            #endif
            return nil
        }
        if let cached = cueCache.text(at: time) {
            #if DEBUG && targetEnvironment(simulator)
            traceCaptionRead("read-cached", at: time)
            #endif
            return cached
        }
        if let lastTextTime, cueCache.text(at: lastTextTime) != nil {
            #if DEBUG && targetEnvironment(simulator)
            traceCaptionRead("read-outside-cue", at: time)
            #endif
            return nil
        }
        #if DEBUG && targetEnvironment(simulator)
        traceCaptionRead(lastPublishedText == nil ? "read-empty" : "read-fallback", at: time)
        #endif
        return lastPublishedText
    }

    @discardableResult
    private func synchronizeSelection() -> Bool {
        guard let selection else { return false }
        let currentSelection = selection()
        if let nativeClearSelection {
            if currentSelection == nil {
                nativeClearSawOff = true
                return false
            }
            if currentSelection != nativeClearSelection || nativeClearSawOff {
                endNativeSelectionClear()
            }
        }
        guard currentSelection != outputSelection else { return false }
        if QARuntimeOptions.isEnabled {
            PlaybackTrace.emit("QA native caption selection changed old=\(outputSelection?.hashValue.description ?? "nil") new=\(currentSelection?.hashValue.description ?? "nil") inApp=\(rendersInApp) awaiting=\(awaitsRefreshedCue)")
        }
        let duration = item?.duration
        let isBoundedVOD = duration?.isNumeric == true && duration?.epoch == 0
            && duration?.seconds.isFinite == true && (duration?.seconds ?? 0) > 0
        if isBoundedVOD, let previous = outputSelection {
            selectionCueHistory.remember(selection: previous, cues: cueCache, isWebVTT: hasConfirmedNativeWebVTT)
        } else if !isBoundedVOD { selectionCueHistory.removeAll() }
        outputSelection = currentSelection
        let restored = isBoundedVOD ? currentSelection.flatMap { selectionCueHistory.take(selection: $0) } : nil
        hasConfirmedNativeWebVTT = restored?.isWebVTT ?? false
        cueCache = restored?.cues ?? NativeCaptionCueCache()
        lastTextTime = nil
        if deferCaptionOutputRefreshIfNeeded() { return true }
        replaceCaptionOutputs(clearingNativePresentation: false)
        // Audio selection can briefly replace the restored subtitle choice.
        // Only a proved interval from this exact item/option may bridge its return.
        if rendersInApp, let item,
           let clock = NativeEmbeddedCaptionPolicy.captionTime(itemTime: item.currentTime(), fallback: .nan),
           confirmedText(at: clock) != nil {
            awaitsRefreshedCue = false
            updateRenderingOwnership()
        }
        return true
    }

    private func attachTimingOutput(to item: AVPlayerItem) {
        guard selection != nil, outputSelection != nil else { return }
        let timing = AVPlayerItemLegibleOutput(mediaSubtypesForNativeRepresentation: [
            NSNumber(value: kCMSubtitleFormatType_WebVTT), NSNumber(value: kCMSubtitleFormatType_3GText),
        ])
        timing.setDelegate(self, queue: .main)
        timing.suppressesPlayerRendering = false
        timingOutput = timing
        item.add(timing)
    }

    private func removeTimingOutput() {
        guard let timingOutput else { return }
        timingOutput.setDelegate(nil, queue: nil)
        item?.remove(timingOutput)
        self.timingOutput = nil
    }

    func refreshCurrentCaption(preservingConfirmedCue: Bool = false) {
        guard let item else { return }
        if preservingConfirmedCue {
            if synchronizeSelection() { return }
            // A repeated selection acknowledgement must not discard the cue
            // just delivered for a resume, or replace an output still warming.
            // Renderer resets use the forced path below instead.
            if awaitsRefreshedCue { return }
            if let clock = NativeEmbeddedCaptionPolicy.captionTime(itemTime: item.currentTime(), fallback: .nan),
               confirmedText(at: clock) != nil { return }
            if deferCaptionOutputRefreshIfNeeded() { return }
        }
        replaceCaptionOutputs(clearingNativePresentation: !preservingConfirmedCue)
    }

    private func deferCaptionOutputRefreshIfNeeded() -> Bool {
        guard shouldDeferCaptionOutputRefresh?() == true else { return false }
        // On an authored HLS item, removing legible outputs can advance the
        // paused picture to the next fragment without moving its playhead.
        // The app can draw the selected cue from the source while held.
        let firstDeferral = !captionOutputRefreshDeferred
        captionOutputRefreshDeferred = true
        cueCache.flushPending()
        lastTextTime = nil
        publishText(nil)
        if firstDeferral { onPresentationChange() }
        return true
    }

    func refreshDeferredCaptionOutputsDuringPlayback() {
        guard captionOutputRefreshDeferred, shouldDeferCaptionOutputRefresh?() != true,
              !synchronizeSelection() else { return }
        replaceCaptionOutputs(clearingNativePresentation: false)
    }

    private func replaceCaptionOutputs(clearingNativePresentation: Bool) {
        guard let item else { return }
        captionOutputRefreshDeferred = false
        #if DEBUG && targetEnvironment(simulator)
        traceCaptionState("refresh-before")
        defer { traceCaptionState("refresh-after") }
        #endif
        cueCache.flushPending()
        lastTextTime = nil
        awaitsRefreshedCue = true
        // An authored item can show a native caption while the first
        // windowed output warms. Retire its retained plate once the app
        // receives that cue, using the existing playing-only clear.
        if rendersInApp, outputSelection != nil, clearsInitialWindowedFallback {
            clearsInitialWindowedFallback = false
            needsNativeCaptionClear = true
        }
        needsNativeCaptionClear = needsNativeCaptionClear || clearingNativePresentation
        receivedNonTextRepresentation = false
        output.setDelegate(nil, queue: nil)
        output.suppressesPlayerRendering = false
        item.remove(output)
        removeTimingOutput()
        output = AVPlayerItemLegibleOutput()
        output.setDelegate(self, queue: .main)
        // The simulator does not vend the active cue to a newly suppressed
        // output. Let AVKit own rendering until a real text cue is delivered;
        // representable updates must not suppress it before that handoff.
        output.suppressesPlayerRendering = false
        publishText(nil)
        item.add(output)
        attachTimingOutput(to: item)
        onPresentationChange()
        if QARuntimeOptions.isEnabled { PlaybackTrace.emit("QA native legible output refreshed suppresses=\(output.suppressesPlayerRendering)") }
    }

    func detach() {
        endNativeSelectionClear()
        captionOutputRefreshDeferred = false
        clearsInitialWindowedFallback = false
        awaitsRefreshedCue = false
        needsNativeCaptionClear = false
        rendersInApp = false
        output.suppressesPlayerRendering = false
        output.setDelegate(nil, queue: nil)
        item?.remove(output)
        removeTimingOutput()
        cueCache = NativeCaptionCueCache()
        selectionCueHistory.removeAll()
        outputSelection = nil
        lastTextTime = nil
        item = nil
        hasConfirmedNativeWebVTT = false
        lastPublishedText = nil
        onText(nil)
        onPresentationChange()
    }

    func legibleOutput(_ output: AVPlayerItemLegibleOutput, didOutputAttributedStrings strings: [NSAttributedString],
                       nativeSampleBuffers: [Any], forItemTime itemTime: CMTime) {
        guard item != nil, output === self.output || output === timingOutput,
              !synchronizeSelection(), !captionOutputRefreshDeferred,
              selection == nil || outputSelection != nil else { return }
        if output === timingOutput {
            // A single timed-text sample supplies its real duration. Do not guess
            // timing for bitmap captions or ambiguous overlapping samples.
            guard let duration = NativeEmbeddedCaptionPolicy.nativeTimedTextCueDuration(from: nativeSampleBuffers) else { return }
            let isWebVTT = NativeEmbeddedCaptionPolicy.nativeWebVTTCueDuration(from: nativeSampleBuffers) != nil
            let confirmsRepresentation = isWebVTT && !hasConfirmedNativeWebVTT
            hasConfirmedNativeWebVTT = hasConfirmedNativeWebVTT || isWebVTT
            let previousRevision = cueCache.revision
            cueCache.receive(duration: duration, at: itemTime)
            #if DEBUG && targetEnvironment(simulator)
            traceCaptionState("timing", at: itemTime, sampleDuration: duration)
            #endif
            if confirmsRepresentation || cueCache.revision != previousRevision { onPresentationChange() }
            return
        }
        if QARuntimeOptions.isEnabled {
            PlaybackTrace.emit("QA native legible output characters=\(strings.reduce(0) { $0 + $1.length }) time=\(itemTime.seconds)")
        }
        let text = NativeEmbeddedCaptionPolicy.text(from: strings)
        let previousTime = lastTextTime
        let previousRevision = cueCache.revision
        let previouslyConfirmedWebVTT = hasConfirmedNativeWebVTT
        lastTextTime = text == nil ? nil : itemTime
        if let text { cueCache.receive(text: text, at: itemTime) }
        else { cueCache.receiveClear(at: itemTime) }
        if text == nil, !nativeSampleBuffers.isEmpty {
            // Non-text native representations must not disappear just because
            // the app can style attributed strings. Leave their artwork to AVKit.
            receivedNonTextRepresentation = true
            hasConfirmedNativeWebVTT = false
        }
        if text != nil { receivedNonTextRepresentation = false }
        if awaitsRefreshedCue, text != nil {
            awaitsRefreshedCue = false
        }
        updateRenderingOwnership()
        publishText(rendersInApp && !output.suppressesPlayerRendering ? nil : text)
        #if DEBUG && targetEnvironment(simulator)
        traceCaptionState(text == nil ? "text-clear" : "text-cue", at: itemTime)
        #endif
        if cueCache.revision != previousRevision || !Self.sameCueTime(previousTime, lastTextTime)
            || previouslyConfirmedWebVTT != hasConfirmedNativeWebVTT {
            onPresentationChange()
        }
    }

    private static func sameCueTime(_ lhs: CMTime?, _ rhs: CMTime?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): true
        case let (lhs?, rhs?): CMTimeCompare(lhs, rhs) == 0
        default: false
        }
    }

    func outputSequenceWasFlushed(_ output: AVPlayerItemOutput) {
        guard item != nil, output === self.output || output === timingOutput,
              !synchronizeSelection(), !captionOutputRefreshDeferred else { return }
        #if DEBUG && targetEnvironment(simulator)
        traceCaptionState(output === self.output ? "flush-text-before" : "flush-timing-before")
        defer { traceCaptionState(output === self.output ? "flush-text-after" : "flush-timing-after") }
        #endif
        if let duration = item?.duration, duration.isNumeric, duration.seconds.isFinite, duration.seconds > 0 {
            cueCache.flushPending()
        } else {
            // A live/discontinuous item has no stable bounded VOD timeline.
            cueCache = NativeCaptionCueCache()
            selectionCueHistory.removeAll()
            onPresentationChange()
        }
        guard output === self.output else { return }
        lastTextTime = nil
        if QARuntimeOptions.isEnabled { PlaybackTrace.emit("QA native legible output flushed") }
        publishText(nil)
    }
}

struct NativeEmbeddedSubtitleOverlay: View {
    let presentation: NativeApplePlayerPresentation
    let player: AVPlayer
    let engine: VPPlayerEngine
    let fontSize: Double
    var appearance = SubtitleTextAppearance.default
    let topInset: CGFloat
    let bottomInset: CGFloat
    let videoAspectRatio: CGFloat?
    var fillsVideoSurface = false
    var pictureFraming = PlayerPictureFraming.fit
    var dialoguePosition: Int?

    static func visibleCaption(presentation: NativeApplePlayerPresentation, player: AVPlayer,
                               engine: VPPlayerEngine) -> NativeWindowCaptionContent? {
        NativeWindowCaptionContent.selected(loadedTextSelected: engine.hasSelectedLoadedTextSubtitle,
            externalText: engine.currentSubtitleText, externalFormatting: engine.currentSubtitleFormatting,
            loadedForcedSigns: presentation.loadedForcedCaptionContent(
                language: engine.selectedLoadedSubtitleLanguage, at: engine.currentTime, player: player),
            native: presentation.captionContent(at: engine.currentTime))
    }

    var body: some View {
        if let caption = Self.visibleCaption(presentation: presentation, player: player, engine: engine) {
            NativeWindowCaptionLayer(content: caption, fontSize: fontSize, appearance: appearance,
                topInset: topInset, bottomInset: bottomInset, videoAspectRatio: videoAspectRatio,
                fillsVideoSurface: fillsVideoSurface, pictureFraming: pictureFraming, dialoguePosition: dialoguePosition)
                .equatable()
        }
    }
}
#endif
