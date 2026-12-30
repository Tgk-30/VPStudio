#if os(visionOS)
import AVKit
import Foundation
import Testing
@testable import VPStudio

@Suite("Timed native captions above shared player controls")
@MainActor
struct NativeEmbeddedCaptionTests {
    @Test func captionHandoffKeepsNativeOutputWarmingButHidesAppCaptionsAfterExpansion() {
        #expect(NativeEmbeddedCaptionPolicy.showsEmbeddedCaptions(isExpanded: false))
        #expect(!NativeEmbeddedCaptionPolicy.showsEmbeddedCaptions(isExpanded: true))
        #expect(!NativeEmbeddedCaptionPolicy.appRendersCaptions(isExpanded: false, isTransitioning: true))
    }

    @Test func captionClockUsesTheNativeItemNotAQueuedUIObservation() throws {
        let native = CMTime(seconds: 35.513965079, preferredTimescale: 1_000_000_000)
        #expect(NativeEmbeddedCaptionPolicy.captionTime(itemTime: native, fallback: 0) == native)
        #expect(NativeEmbeddedCaptionPolicy.captionTime(itemTime: native, fallback: 49.75) == native)
        for invalid in [CMTime.invalid, .indefinite, .positiveInfinity,
                        CMTime(value: 1, timescale: 1, flags: .valid, epoch: 2), CMTime(value: -1, timescale: 1)] {
            let recovered = try #require(NativeEmbeddedCaptionPolicy.captionTime(itemTime: invalid, fallback: 12.5))
            #expect(recovered.seconds == 12.5)
        }
        for invalid in [Double.nan, .infinity, -.infinity, -1] {
            #expect(NativeEmbeddedCaptionPolicy.captionTime(itemTime: .invalid, fallback: invalid) == nil)
        }
    }

    @Test func transitionCaptionRequiresActualTimingAndCurrentSelectionWithoutTakingNativeOwnership() throws {
        let item = AVPlayerItem(asset: AVMutableComposition())
        var selected: AnyHashable? = "en"
        let relay = NativeEmbeddedCaptionRelay(item: item, selection: { selected }) { _ in }
        let start = CMTime(seconds: 35, preferredTimescale: 600)
        let inside = CMTime(seconds: 35.5, preferredTimescale: 600)
        relay.legibleOutput(relay.output, didOutputAttributedStrings: [NSAttributedString(string: "English cue 8")],
                            nativeSampleBuffers: [], forItemTime: start)
        #expect(relay.confirmedText(at: inside) == nil)
        let sample = try nativeSample(duration: CMTime(seconds: 5, preferredTimescale: 600), pts: start)
        relay.legibleOutput(try #require(relay.timingOutput), didOutputAttributedStrings: [],
                            nativeSampleBuffers: [sample], forItemTime: start)
        relay.renderInApp(false)
        #expect(!relay.output.suppressesPlayerRendering)
        #expect(relay.text(at: inside) == nil)
        #expect(relay.confirmedText(at: inside) == "English cue 8")
        #expect(!relay.output.suppressesPlayerRendering)
        #expect(relay.confirmedText(at: CMTime(seconds: 40, preferredTimescale: 600)) == nil)
        #expect(relay.confirmedText(at: .invalid) == nil)
        selected = "fr"
        #expect(relay.confirmedText(at: inside) == nil)
        selected = nil
        #expect(relay.confirmedText(at: inside) == nil)
        relay.detach()
        #expect(relay.confirmedText(at: inside) == nil)
    }

    @Test func productionHandoffSeparatesCaptionVisibilityFromSharedControls() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let presentation = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/NativeApplePlayerPresentation.swift"), encoding: .utf8)
        let player = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        #expect(presentation.contains("captionRelay.item === item"))
        #expect(presentation.contains("captionTime(itemTime: item.currentTime(), fallback: time)"))
        #expect(presentation.contains("if isTransitioning, showsEmbeddedCaptions {\n            return .plain(captionRelay.confirmedText(at: clock))"))
        #expect(presentation.contains("&& showsEmbeddedCaptions"))
        #expect(presentation.contains("guard showsEmbeddedCaptions, indexedCaptionItem === item,"))
        #expect(presentation.contains("guard indexedTimingMilliseconds != 0 else { return nil }"))
        let demandStart = try #require(presentation.range(of: "private func demandedCaption(for item:"))
        let demandEnd = try #require(presentation.range(of: "func updateWindowedCaptionHold(",
            range: demandStart.upperBound..<presentation.endIndex))
        let demand = presentation[demandStart.upperBound..<demandEnd.lowerBound]
        #expect(demand.contains("windowedCaptionHoldItem === item && player.rate == 0 && player.timeControlStatus == .paused"))
        let advanceStart = try #require(presentation.range(of: "func advanceIndexedCaptionDemand(for item:"))
        let advanceEnd = try #require(presentation.range(of: "let window = demand.window",
            range: advanceStart.upperBound..<presentation.endIndex))
        let advance = presentation[advanceStart.upperBound..<advanceEnd.lowerBound]
        #expect(advance.contains("player.currentItem === item"))
        #expect(advance.contains("demandedCaption(for: item, player: player)"))
        #expect(!player.contains("Expanded view uses the original subtitle timing."))
        #expect(player.contains("snapshot: loadedSubtitleSnapshot, indexedTiming: indexedTiming"))
        #expect(player.contains("selectedLoadedSubtitle != nil || bitmap != nil || indexedTiming != nil"))
        #expect(presentation.contains("request?.rendition.preferredLoadedOption != nil || request?.indexedTiming != nil"))
        #expect(presentation.contains("request.matchesIndexedSelection()"))
        #expect(presentation.contains("let expanded = controller.experienceController.experience == .expanded"))
        #expect(presentation.contains("captionSurfaceIsExpanded = expanded"))
        #expect(presentation.contains("if case .finished = context.status {\n            updateCaptionSurface(for: playerController)"))
        #expect(player.contains("if usesNativePlayerSurface, let avPlayer, nativeApplePlayer.showsEmbeddedCaptions, !engine.hasPlaybackEnded {"))
    }

    @Test func captionStateDiagnosticsAreOptInBoundedAndDoNotExportCueContents() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/NativeEmbeddedCaptions.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "#if DEBUG && targetEnvironment(simulator)\n    private let qaCaptionTraceIsEnabled"))
        let end = try #require(source.range(of: "    #endif", range: start.upperBound..<source.endIndex))
        let diagnostic = String(source[start.lowerBound..<end.upperBound])
        #expect(diagnostic.contains("FunctionalSimulatorQA.isEnabled"))
        #expect(diagnostic.contains("VPSTUDIO_QA_NATIVE_CAPTION_TRACE"))
        #expect(diagnostic.contains("qaCaptionTraceCount < 128"))
        #expect(diagnostic.contains("qaCaptionTraceCount += 1"))
        #expect(diagnostic.contains("guard state != qaLastCaptionReadState else { return }"))
        #expect(diagnostic.contains("cueCache.qaPendingTextCount"))
        #expect(diagnostic.contains("cueCache.qaPendingTimingCount"))
        #expect(diagnostic.contains("lastPublishedText != nil"))
        #expect(diagnostic.contains("code=\\(eventCode)"))
        #expect(diagnostic.contains("\"refresh-before\": 15"))
        #expect(!diagnostic.contains("strings.map"))
        #expect(!diagnostic.contains("url.absoluteString"))
    }

    @Test(arguments: [false, true])
    func pausedRemuxCaptionOwnershipNeverReselectsAutomaticOrExplicitMedia(automatic: Bool) {
        var operations: [String] = []
        let cleared = NativeEmbeddedCaptionPolicy.clearRetainedNativeCue(preservingMediaSelection: true, isAutomatic: automatic,
            clear: { operations.append("clear") }, restoreExplicit: { operations.append("explicit") },
            restoreAutomatic: { operations.append("automatic") })
        #expect(!cleared && operations.isEmpty)
    }

    @Test(arguments: [false, true])
    func playingRemuxCaptionOwnershipClearsRetainedCueAndRestoresIntent(automatic: Bool) {
        var operations: [String] = []
        let cleared = NativeEmbeddedCaptionPolicy.clearRetainedNativeCue(preservingMediaSelection: true,
            isPlaying: true, playbackRate: 1.5, isAutomatic: automatic,
            clear: { operations.append("clear") }, restoreExplicit: { operations.append("explicit") },
            restoreAutomatic: { operations.append("automatic") })
        #expect(cleared)
        #expect(operations == ["clear", automatic ? "automatic" : "explicit"])
    }

    @Test(arguments: [false, true])
    func waitingPausedAndInvalidRatesPreserveRemuxSelection(automatic: Bool) {
        let states: [(Bool, Float)] = [(false, 1), (true, 0), (true, -1), (true, .nan), (true, .infinity)]
        for (isPlaying, rate) in states {
            var operations: [String] = []
            let cleared = NativeEmbeddedCaptionPolicy.clearRetainedNativeCue(preservingMediaSelection: true,
                isPlaying: isPlaying, playbackRate: rate, isAutomatic: automatic,
                clear: { operations.append("clear") }, restoreExplicit: { operations.append("explicit") },
                restoreAutomatic: { operations.append("automatic") })
            #expect(!cleared && operations.isEmpty)
        }
    }

    @Test func aWaitingResumeRetriesInsteadOfClaimingTheNativeCueWasCleared() {
        let playingRates: [Float] = [0.25, 1, 1.5]
        for rate in playingRates {
            #expect(NativeEmbeddedCaptionPolicy.shouldRetryRetainedCueClear(didClear: false, playbackRate: rate))
            #expect(!NativeEmbeddedCaptionPolicy.shouldRetryRetainedCueClear(didClear: true, playbackRate: rate))
        }
        let pausedOrInvalid: [Float] = [0, -1, .nan, .infinity]
        for rate in pausedOrInvalid {
            #expect(!NativeEmbeddedCaptionPolicy.shouldRetryRetainedCueClear(didClear: false, playbackRate: rate))
        }
    }

    @Test func pausedProtectedSelectionDefersRatherThanAcknowledgesTheClear() {
        let pausedRates: [Float] = [0, -1, .nan, .infinity, -.infinity]
        for rate in pausedRates {
            #expect(NativeEmbeddedCaptionPolicy.shouldDeferRetainedCueClear(preservingMediaSelection: true, playbackRate: rate))
            #expect(!NativeEmbeddedCaptionPolicy.shouldDeferRetainedCueClear(preservingMediaSelection: false, playbackRate: rate))
        }
        let playingRates: [Float] = [0.25, 1, 1.5, 3]
        for rate in playingRates {
            #expect(!NativeEmbeddedCaptionPolicy.shouldDeferRetainedCueClear(preservingMediaSelection: true, playbackRate: rate))
        }
    }

    @Test func expandedCaptionRefreshRequiresActualStablePositiveRatePlayback() {
        for expanded in [false, true] {
            for transitioning in [false, true] {
                for playing in [false, true] {
                    #expect(NativeEmbeddedCaptionPolicy.canRefreshExpandedCaption(isExpanded: expanded,
                        isTransitioning: transitioning, isPlaying: playing, playbackRate: 1)
                        == (expanded && !transitioning && playing))
                }
            }
        }
        let invalidRates: [Float] = [0, -1, .nan, .infinity, -.infinity]
        for rate in invalidRates {
            #expect(!NativeEmbeddedCaptionPolicy.canRefreshExpandedCaption(isExpanded: true,
                isTransitioning: false, isPlaying: true, playbackRate: rate))
        }
    }

    @Test func remuxNativeWebVTTMaskIsTransparentWithoutReplacingUserCaptionRules() throws {
        let mask = try #require(NativeEmbeddedCaptionPolicy.nativeWebVTTMaskRule())
        for key in [kCMTextMarkupAttribute_ForegroundColorARGB, kCMTextMarkupAttribute_BackgroundColorARGB] {
            let color = try #require(mask.textMarkupAttributes[key as String] as? [NSNumber])
            #expect(color.map(\.doubleValue) == [0, 0, 0, 0])
        }
        #expect(mask.textMarkupAttributes[kCMTextMarkupAttribute_CharacterEdgeStyle as String] as? String
                == kCMTextMarkupCharacterEdgeStyle_None as String)
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/NativeApplePlayerPresentation.swift"), encoding: .utf8)
        #expect(source.contains("preservingMediaSelection: self.preservesNativeCaptionSelection(for: item)"))
        #expect(source.contains("let mask = preservesNativeCaptionSelection(for: item)"))
        #expect(source.contains("item is NativeMediaVODPlayerItem\n            || (captionRelay?.item === item && captionRelay?.hasConfirmedNativeWebVTT == true)"))
        #expect(source.contains("appliedNativeCaptionMask != mask"))
        #expect(source.contains("var rules = NativeEmbeddedCaptionPolicy.restoredStyleRules(originalCaptionRules)"))
        #expect(source.contains("captionAppearanceItem?.textStyleRules = NativeEmbeddedCaptionPolicy.restoredStyleRules(originalCaptionRules)"))
    }

    @Test func nativeControllerBindsTheItemAfterItsWindowedStyleIsReady() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/NativeApplePlayerPresentation.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "private func bindPlayerIfNeeded("))
        let end = try #require(source.range(of: "func detachPlayerForStreamTransition(", range: start.upperBound..<source.endIndex))
        let binding = source[start.upperBound..<end.lowerBound]
        let style = try #require(binding.range(of: "configureCaptionSize(for: player.currentItem)"))
        let attaches = try #require(binding.range(of: "controller.player = player"))
        #expect(style.upperBound <= attaches.lowerBound)
    }

    @Test func returnedAuthoredCaptionRenewalRequiresStableEmbeddedPlaybackAndTheExactItem() throws {
        for embedded in [false, true] {
            for transitioning in [false, true] {
                for playing in [false, true] {
                    #expect(NativeEmbeddedCaptionPolicy.canRenewReturnedAuthoredCaption(isEmbedded: embedded,
                        isTransitioning: transitioning, isPlaying: playing, playbackRate: 1)
                        == (embedded && !transitioning && playing))
                }
            }
        }
        for rate: Float in [0, -1, .infinity, .nan] {
            #expect(!NativeEmbeddedCaptionPolicy.canRenewReturnedAuthoredCaption(isEmbedded: true,
                isTransitioning: false, isPlaying: true, playbackRate: rate))
        }
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let path = root.appendingPathComponent("VPStudio/Views/Windows/Player/NativeApplePlayerPresentation.swift")
        let presentation = try String(contentsOf: path, encoding: .utf8)
        let start = try #require(presentation.range(of: "private func renewReturnedAuthoredCaptionIfNeeded("))
        let end = try #require(presentation.range(of: "func captionContentForImmersiveScreen(",
            range: start.upperBound..<presentation.endIndex))
        let renewal = presentation[start.lowerBound..<end.lowerBound]
        #expect(renewal.contains("controller.player === player, player.currentItem === item"))
        #expect(renewal.contains("captionRelay.item === item"))
        #expect(renewal.contains("selectedMediaOption(in: group) != nil"))
        #expect(renewal.contains("captionRelay.refreshCurrentCaption()"))
        #expect(!renewal.contains("replaceCurrentItem") && !renewal.contains("seek("))
    }

    @Test func pausedBindingAllowsClockRoundingButNotAChangedPositionOrEpoch() {
        let held = CMTime(value: 21_250_006, timescale: 1_000_000)
        #expect(NativeEmbeddedCaptionPolicy.isSamePausedBindingTime(
            CMTime(value: 21_250_008, timescale: 1_000_000), as: held))
        #expect(!NativeEmbeddedCaptionPolicy.isSamePausedBindingTime(
            CMTime(value: 21_251_500, timescale: 1_000_000), as: held))
        #expect(!NativeEmbeddedCaptionPolicy.isSamePausedBindingTime(
            CMTime(value: held.value, timescale: held.timescale, flags: .valid, epoch: 1), as: held))
        #expect(!NativeEmbeddedCaptionPolicy.isSamePausedBindingTime(.invalid, as: held))
        #expect(!NativeEmbeddedCaptionPolicy.isSamePausedBindingTime(.positiveInfinity, as: held))
    }

    @Test(arguments: [false, true])
    func refreshingNativePresentationPreservesSelectionIntent(automatic: Bool) {
        var operations: [String] = []
        NativeEmbeddedCaptionPolicy.clearRetainedNativeCue(isAutomatic: automatic,
            clear: { operations.append("clear") }, restoreExplicit: { operations.append("explicit") },
            restoreAutomatic: { operations.append("automatic") })
        #expect(operations == ["clear", automatic ? "automatic" : "explicit"])
    }

    @Test func productionSelectionRefreshUsesCurrentItemAndPreservesAutomaticMode() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/NativeApplePlayerPresentation.swift"), encoding: .utf8)
        #expect(source.contains("self.captionSelectionItem === item"))
        #expect(source.contains("guard let selected = item.currentMediaSelection.selectedMediaOption(in: group) else { return true }"))
        #expect(source.contains("mediaSelectionCriteriaCanBeAppliedAutomatically(to: group)"))
        #expect(source.contains("restoreAutomatic: { item.selectMediaOptionAutomatically(in: group) }"))
        #expect(source.contains("isPlaying: player.timeControlStatus == .playing, playbackRate: player.rate"))
        #expect(source.contains("return !NativeEmbeddedCaptionPolicy.shouldRetryRetainedCueClear(didClear: cleared, playbackRate: player.rate)"))
        #expect(source.contains("shouldDeferNativeCaptionClear: { [weak self, weak item] in"))
        #expect(source.contains("return NativeEmbeddedCaptionPolicy.shouldDeferRetainedCueClear("))
        #expect(source.contains("captionRelay?.refreshCurrentCaption(preservingConfirmedCue: true)"))
        let resetStart = try #require(source.range(of: "func reset()"))
        let resetEnd = try #require(source.range(of: "func waitForTeardown()", range: resetStart.upperBound..<source.endIndex))
        let reset = source[resetStart.lowerBound..<resetEnd.lowerBound]
        #expect(reset.contains("captionSelectionGroup = nil") && reset.contains("captionSelectionItem = nil"))
        #expect(reset.contains("captionSurfaceIsExpanded = false"))
    }

    @Test func textPreservesLinesButBoundsUntrustedPayloads() {
        #expect(NativeEmbeddedCaptionPolicy.text(from: []) == nil)
        #expect(NativeEmbeddedCaptionPolicy.text(from: [NSAttributedString(string: " \n ")]) == nil)
        #expect(NativeEmbeddedCaptionPolicy.text(from: [NSAttributedString(string: "First"), NSAttributedString(string: "Second")]) == "First\nSecond")
        #expect(NativeEmbeddedCaptionPolicy.text(from: [NSAttributedString(string: String(repeating: "x", count: 20_000))])?.count == 8_192)
    }

    @Test func captionsClearTheDeckAndMoveDownWhenItHides() {
        #expect(PlayerChromeLayoutPolicy.captionInset(controlsVisible: true, dockBottomPadding: 18, deckHeight: 224) == 260)
        #expect(PlayerChromeLayoutPolicy.captionInset(controlsVisible: true, dockBottomPadding: 56, deckHeight: 340) == 414)
        #expect(PlayerChromeLayoutPolicy.captionInset(controlsVisible: false, dockBottomPadding: 56, deckHeight: 340) == 36)
    }

    @Test func relayReturnsCaptionRenderingToAVKitWithoutTouchingTheVideo() {
        let item = AVPlayerItem(asset: AVMutableComposition())
        var text: String?
        let relay = NativeEmbeddedCaptionRelay(item: item) { text = $0 }
        #expect(item.outputs.contains { $0 === relay.output })
        #expect(relay.output.suppressesPlayerRendering)
        relay.legibleOutput(relay.output, didOutputAttributedStrings: [NSAttributedString(string: "Real timed caption")],
                            nativeSampleBuffers: [], forItemTime: .zero)
        #expect(text == "Real timed caption")
        relay.renderInApp(false)
        #expect(!relay.output.suppressesPlayerRendering)
        relay.renderInApp(true)
        #expect(relay.output.suppressesPlayerRendering)
        relay.outputSequenceWasFlushed(relay.output)
        #expect(text == nil)
        relay.detach()
        #expect(item.outputs.isEmpty)
        #expect(!relay.output.suppressesPlayerRendering)
        #expect(relay.item == nil)
        relay.detach()
        relay.legibleOutput(relay.output, didOutputAttributedStrings: [NSAttributedString(string: "Stale")],
                            nativeSampleBuffers: [], forItemTime: .zero)
        #expect(text == nil)
    }

    @Test func refreshingTheCurrentCueReplacesOnlyLegibleOutputAndRejectsStaleCallbacks() {
        let item = AVPlayerItem(asset: AVMutableComposition())
        var text: String?
        let relay = NativeEmbeddedCaptionRelay(item: item) { text = $0 }
        let previous = relay.output
        relay.legibleOutput(previous, didOutputAttributedStrings: [NSAttributedString(string: "Previous cue")],
                            nativeSampleBuffers: [], forItemTime: .zero)
        relay.refreshCurrentCaption()
        #expect(text == nil)
        #expect(relay.item === item && relay.output !== previous)
        #expect(item.outputs.count == 1 && item.outputs.first === relay.output)
        #expect(!relay.output.suppressesPlayerRendering && !previous.suppressesPlayerRendering)
        relay.renderInApp(true)
        relay.legibleOutput(relay.output, didOutputAttributedStrings: [], nativeSampleBuffers: [], forItemTime: .zero)
        relay.outputSequenceWasFlushed(relay.output)
        #expect(!relay.output.suppressesPlayerRendering && text == nil)
        relay.legibleOutput(relay.output, didOutputAttributedStrings: [NSAttributedString(string: "Current cue")],
                            nativeSampleBuffers: [], forItemTime: .zero)
        relay.legibleOutput(previous, didOutputAttributedStrings: [NSAttributedString(string: "Stale cue")],
                            nativeSampleBuffers: [], forItemTime: .zero)
        relay.outputSequenceWasFlushed(previous)
        #expect(text == "Current cue" && relay.output.suppressesPlayerRendering)
        relay.renderInApp(false)
        relay.refreshCurrentCaption()
        #expect(!relay.output.suppressesPlayerRendering)
        relay.legibleOutput(relay.output, didOutputAttributedStrings: [NSAttributedString(string: "Native-owned cue")],
                            nativeSampleBuffers: [], forItemTime: .zero)
        #expect(!relay.output.suppressesPlayerRendering && text == "Native-owned cue")
        relay.detach()
        relay.refreshCurrentCaption()
        #expect(item.outputs.isEmpty && text == nil)
    }

    @Test func returningFromNativeClearsItsRetainedCaptionOnlyOnce() {
        let item = AVPlayerItem(asset: AVMutableComposition())
        var clears = 0
        let relay = NativeEmbeddedCaptionRelay(item: item, clearNativeCaption: {
            clears += 1
            return true
        }) { _ in }
        relay.renderInApp(true)
        #expect(clears == 0)
        relay.renderInApp(false)
        relay.renderInApp(true)
        relay.renderInApp(true)
        relay.legibleOutput(relay.output, didOutputAttributedStrings: [NSAttributedString(string: "Next cue")],
                            nativeSampleBuffers: [], forItemTime: .zero)
        #expect(clears == 1 && relay.output.suppressesPlayerRendering)
        #expect(relay.item === item && item.outputs.count == 1)
        relay.renderInApp(false)
        relay.renderInApp(true)
        #expect(clears == 2)
        relay.detach()
        relay.renderInApp(false)
        relay.renderInApp(true)
        #expect(clears == 2 && !relay.output.suppressesPlayerRendering)
    }

    @Test func missingSelectionMetadataRetriesWithoutClearingEveryCue() {
        let item = AVPlayerItem(asset: AVMutableComposition())
        var clears = 0
        var metadataReady = false
        let relay = NativeEmbeddedCaptionRelay(item: item, clearNativeCaption: {
            clears += 1
            return metadataReady
        }) { _ in }
        relay.renderInApp(false)
        relay.renderInApp(true)
        #expect(clears == 1)
        metadataReady = true
        relay.renderInApp(true)
        relay.renderInApp(true)
        #expect(clears == 2)
        relay.detach()
    }

    @Test func pausedReturnKeepsItsCueAndClearsTheRetainedNativePresentationOnceAfterPlay() {
        let item = AVPlayerItem(asset: AVMutableComposition())
        var paused = true
        var clears = 0
        let relay = NativeEmbeddedCaptionRelay(item: item, clearNativeCaption: {
            clears += 1
            return true
        }, shouldDeferNativeCaptionClear: { paused }) { _ in }
        relay.legibleOutput(relay.output, didOutputAttributedStrings: [NSAttributedString(string: "Paused cue")],
                            nativeSampleBuffers: [], forItemTime: .zero)
        relay.renderInApp(false)
        relay.renderInApp(true)
        relay.renderInApp(true)
        #expect(clears == 0 && relay.output.suppressesPlayerRendering)
        #expect(relay.text(at: .zero) == "Paused cue")
        paused = false
        relay.renderInApp(true)
        relay.renderInApp(true)
        relay.legibleOutput(relay.output, didOutputAttributedStrings: [NSAttributedString(string: "Next cue")],
                            nativeSampleBuffers: [], forItemTime: CMTime(seconds: 5, preferredTimescale: 600))
        #expect(clears == 1 && relay.text(at: CMTime(seconds: 5, preferredTimescale: 600)) == "Next cue")
        relay.detach()
    }

    @Test func deferredClearDoesNotRunDuringExpansionOrAfterDetach() {
        let item = AVPlayerItem(asset: AVMutableComposition())
        var paused = true
        var clears = 0
        let relay = NativeEmbeddedCaptionRelay(item: item, clearNativeCaption: {
            clears += 1
            return true
        }, shouldDeferNativeCaptionClear: { paused }) { _ in }
        relay.renderInApp(false)
        relay.renderInApp(true)
        relay.renderInApp(false)
        paused = false
        relay.renderInApp(false)
        #expect(clears == 0 && !relay.output.suppressesPlayerRendering)
        relay.detach()
        relay.renderInApp(true)
        #expect(clears == 0 && item.outputs.isEmpty)
    }

    @Test func expandedPresentationRefreshPreservesOutputsAndRejectsTheEmbeddedOwner() {
        let item = AVPlayerItem(asset: AVMutableComposition())
        var clears = 0
        let relay = NativeEmbeddedCaptionRelay(item: item, clearNativeCaption: {
            clears += 1
            return true
        }) { _ in }
        let output = relay.output
        #expect(!relay.refreshNativePresentation() && clears == 0)
        relay.renderInApp(false)
        #expect(relay.refreshNativePresentation() && clears == 1)
        #expect(relay.output === output && item.outputs.count == 1 && !output.suppressesPlayerRendering)
        relay.detach()
        #expect(!relay.refreshNativePresentation() && clears == 1)
    }

    @Test func expandedPresentationRefreshDefersProtectedPauseAndRetriesMissingMetadata() {
        let item = AVPlayerItem(asset: AVMutableComposition())
        var paused = true
        var metadataReady = false
        var clears = 0
        let relay = NativeEmbeddedCaptionRelay(item: item, clearNativeCaption: {
            clears += 1
            return metadataReady
        }, shouldDeferNativeCaptionClear: { paused }) { _ in }
        relay.renderInApp(false)
        #expect(!relay.refreshNativePresentation() && clears == 0)
        paused = false
        #expect(!relay.refreshNativePresentation() && clears == 1)
        metadataReady = true
        #expect(relay.refreshNativePresentation() && clears == 2)
        #expect(!relay.output.suppressesPlayerRendering)
        relay.detach()
    }

    @Test func nativeFallbackWaitsForTextBeforeClearingItsPresentation() {
        let item = AVPlayerItem(asset: AVMutableComposition())
        var clears = 0
        let relay = NativeEmbeddedCaptionRelay(item: item, clearNativeCaption: {
            clears += 1
            return true
        }) { _ in }
        relay.refreshCurrentCaption()
        relay.renderInApp(true)
        #expect(clears == 0 && !relay.output.suppressesPlayerRendering)
        relay.legibleOutput(relay.output, didOutputAttributedStrings: [], nativeSampleBuffers: ["native representation"],
                            forItemTime: .zero)
        #expect(clears == 0 && !relay.output.suppressesPlayerRendering)
        relay.legibleOutput(relay.output, didOutputAttributedStrings: [NSAttributedString(string: "Text cue")],
                            nativeSampleBuffers: [], forItemTime: .zero)
        #expect(clears == 1 && relay.output.suppressesPlayerRendering)
        relay.detach()
    }

    @Test func unavailableSelectionMetadataKeepsAVKitAsTheOnlyCaptionRenderer() {
        let item = AVPlayerItem(asset: AVMutableComposition())
        var metadataReady = false
        var text: String?
        let relay = NativeEmbeddedCaptionRelay(item: item, clearNativeCaption: { metadataReady }) { text = $0 }
        relay.renderInApp(false)
        relay.renderInApp(true)
        relay.legibleOutput(relay.output, didOutputAttributedStrings: [NSAttributedString(string: "Native cue")],
                            nativeSampleBuffers: [], forItemTime: .zero)
        #expect(!relay.output.suppressesPlayerRendering && text == nil)
        metadataReady = true
        relay.renderInApp(true)
        relay.legibleOutput(relay.output, didOutputAttributedStrings: [NSAttributedString(string: "Refreshed cue")],
                            nativeSampleBuffers: [], forItemTime: .zero)
        #expect(relay.output.suppressesPlayerRendering && text == "Refreshed cue")
        relay.detach()
    }

    @Test func identicalCuesAndRepresentableUpdatesDoNotRepublishCaptionState() {
        let item = AVPlayerItem(asset: AVMutableComposition())
        var updates = 0
        let relay = NativeEmbeddedCaptionRelay(item: item) { _ in updates += 1 }
        for _ in 0..<3 {
            relay.legibleOutput(relay.output, didOutputAttributedStrings: [NSAttributedString(string: "Same cue")],
                                nativeSampleBuffers: [], forItemTime: .zero)
            relay.renderInApp(true)
        }
        #expect(updates == 1)
        relay.detach()
    }

    private func nativeSample(duration: CMTime, pts: CMTime, count: Int = 1,
                              subtype: FourCharCode = kCMSubtitleFormatType_WebVTT,
                              mediaType: CMMediaType = kCMMediaType_Subtitle) throws -> CMSampleBuffer {
        var format: CMFormatDescription?
        #expect(CMFormatDescriptionCreate(allocator: kCFAllocatorDefault, mediaType: mediaType,
            mediaSubType: subtype, extensions: nil, formatDescriptionOut: &format) == noErr)
        var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        #expect(CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: nil,
            formatDescription: format, sampleCount: count, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample) == noErr)
        return try #require(sample)
    }

    @Test func selectionScopesTimingAndRejectsOldOutputCallbacksAfterLanguageChangeOrOff() throws {
        let item = AVPlayerItem(asset: AVMutableComposition())
        var choice: AnyHashable? = "en"
        let relay = NativeEmbeddedCaptionRelay(item: item, selection: { choice }) { _ in }
        let originalText = relay.output
        let originalTiming = try #require(relay.timingOutput)
        let at = CMTime(seconds: 50, preferredTimescale: 600)
        let sample = try nativeSample(duration: CMTime(seconds: 10, preferredTimescale: 600),
                                      pts: CMTime(seconds: 50.083, preferredTimescale: 60_000))
        relay.legibleOutput(originalTiming, didOutputAttributedStrings: [], nativeSampleBuffers: [sample], forItemTime: at)
        relay.legibleOutput(originalText, didOutputAttributedStrings: [NSAttributedString(string: "English cue 6")],
                            nativeSampleBuffers: [], forItemTime: at)
        #expect(relay.text(at: CMTime(seconds: 59.555, preferredTimescale: 60_000)) == "English cue 6")
        #expect(relay.text(at: CMTime(seconds: 60, preferredTimescale: 600)) == nil)
        #expect(relay.text(at: .invalid) == nil)
        choice = "fr"
        #expect(relay.text(at: at) == nil)
        relay.legibleOutput(originalText, didOutputAttributedStrings: [NSAttributedString(string: "Stale English")],
                            nativeSampleBuffers: [], forItemTime: at)
        #expect(relay.output !== originalText && relay.timingOutput !== originalTiming)
        #expect(item.outputs.count == 2 && relay.text(at: at) == nil)
        relay.legibleOutput(originalTiming, didOutputAttributedStrings: [], nativeSampleBuffers: [sample], forItemTime: at)
        let frenchTiming = try #require(relay.timingOutput)
        relay.legibleOutput(frenchTiming, didOutputAttributedStrings: [], nativeSampleBuffers: [sample], forItemTime: at)
        relay.legibleOutput(relay.output, didOutputAttributedStrings: [NSAttributedString(string: "French cue 6")],
                            nativeSampleBuffers: [], forItemTime: at)
        #expect(relay.text(at: at) == "French cue 6")
        choice = nil
        #expect(relay.text(at: at) == nil)
        relay.renderInApp(true)
        #expect(relay.timingOutput == nil && item.outputs.count == 1)
        relay.detach()
        #expect(item.outputs.isEmpty && relay.text(at: at) == nil)
    }

    @Test func unpairedOrInvalidNativeSamplesCannotInventARecoveryInterval() throws {
        let item = AVPlayerItem(asset: AVMutableComposition())
        let relay = NativeEmbeddedCaptionRelay(item: item, selection: { "en" }) { _ in }
        let at = CMTime(seconds: 50, preferredTimescale: 600)
        let timing = try #require(relay.timingOutput)
        let sample = try nativeSample(duration: .invalid, pts: at)
        relay.legibleOutput(timing, didOutputAttributedStrings: [], nativeSampleBuffers: [sample], forItemTime: at)
        relay.legibleOutput(relay.output, didOutputAttributedStrings: [NSAttributedString(string: "Unbounded")],
                            nativeSampleBuffers: [], forItemTime: at)
        relay.outputSequenceWasFlushed(relay.output)
        #expect(relay.text(at: at) == nil)
        relay.detach()
    }

    @Test func unknownOrOffSelectionLeavesNativeRenderingUntouched() {
        let item = AVPlayerItem(asset: AVMutableComposition())
        let relay = NativeEmbeddedCaptionRelay(item: item, selection: { nil }) { _ in }
        relay.renderInApp(true)
        #expect(!relay.output.suppressesPlayerRendering && relay.timingOutput == nil)
        relay.legibleOutput(relay.output, didOutputAttributedStrings: [NSAttributedString(string: "Unknown language")],
                            nativeSampleBuffers: [], forItemTime: .zero)
        #expect(relay.text(at: .zero) == nil)
        relay.detach()
    }

    @Test func renderingResetRefreshKeepsNativeOwnershipAndRejectsOldOutputs() throws {
        let item = AVPlayerItem(asset: AVMutableComposition())
        var choice: AnyHashable? = "en"
        let relay = NativeEmbeddedCaptionRelay(item: item, selection: { choice }) { _ in }
        relay.renderInApp(false)
        let old = relay.output
        relay.refreshCurrentCaption()
        #expect(relay.output !== old && !relay.output.suppressesPlayerRendering)
        relay.legibleOutput(old, didOutputAttributedStrings: [NSAttributedString(string: "Stale cue")],
                            nativeSampleBuffers: [], forItemTime: .zero)
        #expect(relay.text(at: .zero) == nil)
        relay.legibleOutput(relay.output, didOutputAttributedStrings: [NSAttributedString(string: "Current cue")],
                            nativeSampleBuffers: [], forItemTime: .zero)
        #expect(!relay.output.suppressesPlayerRendering && relay.text(at: .zero) == nil)
        #expect(choice == AnyHashable("en"))
        choice = nil
        relay.renderInApp(false)
        #expect(relay.timingOutput == nil && !relay.output.suppressesPlayerRendering)
        relay.detach()
        #expect(item.outputs.isEmpty)
    }

    @Test func onlyRealWebVTTSamplesAuthorizeMaskingAndSelectionChangesInvalidateIt() throws {
        let item = AVPlayerItem(asset: AVMutableComposition())
        var choice: AnyHashable? = "en"
        let relay = NativeEmbeddedCaptionRelay(item: item, selection: { choice }) { _ in }
        #expect(!relay.hasConfirmedNativeWebVTT)
        let timing = try #require(relay.timingOutput)
        let sample = try nativeSample(duration: CMTime(seconds: 10, preferredTimescale: 600), pts: .zero)
        relay.legibleOutput(timing, didOutputAttributedStrings: [], nativeSampleBuffers: [sample], forItemTime: .zero)
        #expect(relay.hasConfirmedNativeWebVTT)
        relay.refreshCurrentCaption()
        #expect(relay.hasConfirmedNativeWebVTT)
        choice = "fr"
        relay.renderInApp(true)
        #expect(!relay.hasConfirmedNativeWebVTT)
        relay.legibleOutput(timing, didOutputAttributedStrings: [], nativeSampleBuffers: [sample], forItemTime: .zero)
        #expect(!relay.hasConfirmedNativeWebVTT)
        choice = nil
        relay.renderInApp(true)
        #expect(!relay.hasConfirmedNativeWebVTT && relay.timingOutput == nil)
        relay.detach()
    }

    @Test func renderingResetDuringAnExperienceTransitionIsDeferredAndIdentityGuarded() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/NativeApplePlayerPresentation.swift"), encoding: .utf8)
        #expect(source.contains("private weak var pendingCaptionRenderingResetItem: AVPlayerItem?"))
        #expect(source.contains("pendingCaptionRenderingResetItem = item\n        refreshPendingCaptionOutputs()"))
        #expect(source.contains("guard !isTransitioning, !isPresented, let item = pendingCaptionRenderingResetItem else { return }"))
        #expect(source.contains("pendingCaptionRenderingResetItem = nil\n        guard playerController?.player?.currentItem === item, captionRelay?.item === item else { return }"))
        let reset = try #require(source.range(of: "func reset()"))
        #expect(source[reset.lowerBound...].contains("pendingCaptionRenderingResetItem = nil"))
        let ownership = try #require(source.range(of: "private func updateCaptionOwnership()"))
        #expect(source[ownership.lowerBound...].contains("refreshPendingCaptionOutputs()"))
    }

    @Test func expandedCaptionRefreshIsOnePendingRequestForTheCurrentItemAndExperience() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/NativeApplePlayerPresentation.swift"), encoding: .utf8)
        #expect(source.contains("private weak var pendingExpandedCaptionRefreshItem: AVPlayerItem?"))
        let transition = try #require(source.range(of: "private func updateCaptionSurface("))
        let collapsed = try #require(source.range(of: "if !expanded { pendingExpandedCaptionRefreshItem = nil }",
            range: transition.upperBound..<source.endIndex))
        let expansion = source[transition.lowerBound..<collapsed.lowerBound]
        #expect(expansion.contains("if expanded, !captionSurfaceIsExpanded {\n            pendingExpandedCaptionRefreshItem = controller.player?.currentItem"))
        #expect(expansion.contains("cancelIndexedCaptionDemand()"))
        #expect(source.contains("if !expanded { pendingExpandedCaptionRefreshItem = nil }"))
        #expect(source.contains("player.currentItem === item,\n              let captionRelay, captionRelay.item === item"))
        #expect(source.contains("NativeEmbeddedCaptionPolicy.canRefreshExpandedCaption(isExpanded: isPresented,"))
        #expect(source.contains("pendingExpandedCaptionRefreshItem = nil\n        let refreshed = captionRelay.refreshNativePresentation()"))
        let reset = try #require(source.range(of: "func reset()"))
        #expect(source[reset.lowerBound...].contains("pendingExpandedCaptionRefreshItem = nil"))
    }

    @Test func timingRequiresOneActualSampleInsteadOfAnAggregateBufferDuration() throws {
        let duration = CMTime(seconds: 10, preferredTimescale: 600)
        let one = try nativeSample(duration: duration, pts: .zero)
        let aggregate = try nativeSample(duration: duration, pts: .zero, count: 2)
        #expect(NativeEmbeddedCaptionPolicy.nativeWebVTTCueDuration(from: [one]) == duration)
        #expect(NativeEmbeddedCaptionPolicy.nativeWebVTTCueDuration(from: [aggregate]) == nil)
        #expect(NativeEmbeddedCaptionPolicy.nativeWebVTTCueDuration(from: [one, one]) == nil)
        #expect(NativeEmbeddedCaptionPolicy.nativeWebVTTCueDuration(from: []) == nil)
        #expect(NativeEmbeddedCaptionPolicy.nativeWebVTTCueDuration(from: ["not a sample"]) == nil)
    }

    @Test func mp4TextTimingDoesNotAuthorizeWebVTTMasking() throws {
        let item = AVPlayerItem(asset: AVMutableComposition())
        let relay = NativeEmbeddedCaptionRelay(item: item, selection: { "en" }) { _ in }
        let timing = try #require(relay.timingOutput)
        let duration = CMTime(seconds: 5, preferredTimescale: 600)
        let sample = try nativeSample(duration: duration, pts: .zero,
                                      subtype: kCMSubtitleFormatType_3GText, mediaType: kCMMediaType_Text)
        #expect(NativeEmbeddedCaptionPolicy.nativeTimedTextCueDuration(from: [sample]) == duration)
        #expect(NativeEmbeddedCaptionPolicy.nativeWebVTTCueDuration(from: [sample]) == nil)
        relay.legibleOutput(timing, didOutputAttributedStrings: [], nativeSampleBuffers: [sample], forItemTime: .zero)
        relay.legibleOutput(relay.output, didOutputAttributedStrings: [NSAttributedString(string: "Real MP4 cue")],
                            nativeSampleBuffers: [], forItemTime: .zero)
        #expect(relay.confirmedText(at: .zero) == "Real MP4 cue")
        #expect(relay.confirmedText(at: duration) == nil)
        #expect(!relay.hasConfirmedNativeWebVTT)
        let aggregate = try nativeSample(duration: duration, pts: .zero, count: 2,
                                         subtype: kCMSubtitleFormatType_3GText)
        #expect(NativeEmbeddedCaptionPolicy.nativeTimedTextCueDuration(from: [aggregate]) == nil)
        #expect(NativeEmbeddedCaptionPolicy.nativeTimedTextCueDuration(from: [sample, sample]) == nil)
        relay.detach()
    }

    @Test func firstAuthoredWindowedTextClearsItsTemporaryNativeFallbackOnlyOnce() {
        let item = AVPlayerItem(asset: AVMutableComposition())
        var selected: AnyHashable?
        var clears = 0
        var deferred = true
        let relay = NativeEmbeddedCaptionRelay(item: item, clearsInitialWindowedFallback: true,
            selection: { selected }, clearNativeCaption: { clears += 1; return true },
            shouldDeferNativeCaptionClear: { deferred }) { _ in }
        selected = "en"
        relay.renderInApp(true)
        #expect(!relay.output.suppressesPlayerRendering && clears == 0)
        let cue = [NSAttributedString(string: "A bounded caption")]
        relay.legibleOutput(relay.output, didOutputAttributedStrings: cue, nativeSampleBuffers: [], forItemTime: .zero)
        #expect(relay.output.suppressesPlayerRendering && clears == 0)
        deferred = false
        relay.renderInApp(true)
        relay.renderInApp(true)
        #expect(clears == 1)
        selected = "fr"
        relay.renderInApp(true)
        relay.legibleOutput(relay.output, didOutputAttributedStrings: cue, nativeSampleBuffers: [], forItemTime: .zero)
        #expect(clears == 1)
        relay.detach()
    }

    @Test func refreshedTextUsesItsActualTrimmedOutputDurationInsteadOfExtendingTheCue() throws {
        let start = CMTime(seconds: 35, preferredTimescale: 600)
        let trim = CMTime(seconds: 0.25, preferredTimescale: 600)
        let full = CMTime(seconds: 5, preferredTimescale: 600)
        let sample = try nativeSample(duration: full, pts: start, subtype: kCMSubtitleFormatType_3GText)
        CMSetAttachment(sample, key: kCMSampleBufferAttachmentKey_TrimDurationAtStart,
                        value: CMTimeCopyAsDictionary(trim, allocator: kCFAllocatorDefault), attachmentMode: kCMAttachmentMode_ShouldPropagate)
        let callback = CMSampleBufferGetOutputPresentationTimeStamp(sample)
        let remaining = CMTimeSubtract(full, trim)
        #expect(callback == CMTimeAdd(start, trim))
        #expect(CMSampleBufferGetDuration(sample) == full)
        #expect(NativeEmbeddedCaptionPolicy.nativeTimedTextCueDuration(from: [sample]) == remaining)
        let item = AVPlayerItem(asset: AVMutableComposition())
        let active = NativeEmbeddedCaptionRelay(item: item, selection: { "en" }) { _ in }
        let timing = try #require(active.timingOutput)
        active.legibleOutput(active.output, didOutputAttributedStrings: [NSAttributedString(string: "Cue 8")],
                             nativeSampleBuffers: [], forItemTime: start)
        active.legibleOutput(timing, didOutputAttributedStrings: [],
                             nativeSampleBuffers: [try nativeSample(duration: full, pts: start, subtype: kCMSubtitleFormatType_3GText)], forItemTime: start)
        active.legibleOutput(active.output, didOutputAttributedStrings: [NSAttributedString(string: "Cue 8")],
                             nativeSampleBuffers: [], forItemTime: callback)
        active.legibleOutput(timing, didOutputAttributedStrings: [], nativeSampleBuffers: [sample], forItemTime: callback)
        #expect(active.confirmedText(at: CMTime(seconds: 39.99, preferredTimescale: 600)) == "Cue 8")
        #expect(active.confirmedText(at: CMTime(seconds: 40, preferredTimescale: 600)) == nil)
        #expect(active.text(at: CMTime(seconds: 40, preferredTimescale: 600)) == nil)
        active.detach()
    }

    @Test func selectionHistoryKeepsOnlyProvedIntervalsForTheirActualOptions() throws {
        var english = NativeCaptionCueCache()
        english.receive(text: "English", at: CMTime(seconds: 35, preferredTimescale: 600))
        english.receive(duration: CMTime(seconds: 5, preferredTimescale: 600), at: CMTime(seconds: 35, preferredTimescale: 600))
        english.receive(text: "Unpaired", at: CMTime(seconds: 45, preferredTimescale: 600))
        var french = NativeCaptionCueCache()
        french.receive(text: "French", at: .zero)
        french.receive(duration: CMTime(seconds: 5, preferredTimescale: 600), at: .zero)
        var history = NativeCaptionSelectionHistory()
        history.remember(selection: "en", cues: english, isWebVTT: false)
        history.remember(selection: "fr", cues: french, isWebVTT: true)
        let englishState = history.take(selection: "en")
        let restored = try #require(englishState)
        #expect(!restored.isWebVTT && history.count == 1)
        var cues = restored.cues
        #expect(cues.text(at: CMTime(seconds: 36, preferredTimescale: 600)) == "English")
        #expect(cues.text(at: CMTime(seconds: 40, preferredTimescale: 600)) == nil)
        cues.receive(duration: CMTime(seconds: 5, preferredTimescale: 600), at: CMTime(seconds: 45, preferredTimescale: 600))
        #expect(cues.text(at: CMTime(seconds: 46, preferredTimescale: 600)) == nil)
        let consumedEnglish = history.take(selection: "en")
        let restoredFrench = history.take(selection: "fr")
        #expect(consumedEnglish == nil)
        #expect(restoredFrench?.isWebVTT == true)
    }

    @Test func selectionHistoryIsBoundedAndCannotResurrectConflictingOrClearedEntries() {
        var proved = NativeCaptionCueCache()
        proved.receive(text: "Cue", at: .zero)
        proved.receive(duration: CMTime(seconds: 5, preferredTimescale: 600), at: .zero)
        var history = NativeCaptionSelectionHistory()
        for index in 0..<6 { history.remember(selection: AnyHashable(index), cues: proved, isWebVTT: false) }
        let retainedCount = history.count
        let evictedFirst = history.take(selection: 0)
        let evictedSecond = history.take(selection: 1)
        #expect(retainedCount == 4 && evictedFirst == nil && evictedSecond == nil)
        var conflicting = proved
        conflicting.receive(text: "Different", at: CMTime(seconds: 1, preferredTimescale: 600))
        history.remember(selection: 2, cues: conflicting, isWebVTT: false)
        let conflictingState = history.take(selection: 2)
        #expect(conflictingState == nil)
        history.removeAll()
        let clearedState = history.take(selection: 5)
        #expect(history.count == 0 && clearedState == nil)
    }

    @Test func actualSelectionChangesDoNotToggleTheRestoredTrackAgainButNativeReturnStillClearsItsCue() throws {
        let item = AVPlayerItem(asset: AVMutableComposition())
        var selected: AnyHashable?
        var clears = 0
        let relay = NativeEmbeddedCaptionRelay(item: item, selection: { selected }, clearNativeCaption: {
            clears += 1
            return true
        }) { _ in }
        for language in ["en", "fr"] {
            selected = AnyHashable(language)
            relay.renderInApp(true)
            relay.refreshCurrentCaption(preservingConfirmedCue: true)
            let timing = try #require(relay.timingOutput)
            let sample = try nativeSample(duration: CMTime(seconds: 5, preferredTimescale: 600), pts: .zero,
                                          subtype: kCMSubtitleFormatType_3GText)
            relay.legibleOutput(relay.output, didOutputAttributedStrings: [NSAttributedString(string: language)],
                                nativeSampleBuffers: [], forItemTime: .zero)
            relay.legibleOutput(timing, didOutputAttributedStrings: [], nativeSampleBuffers: [sample], forItemTime: .zero)
            #expect(clears == 0)
        }
        relay.renderInApp(false)
        relay.renderInApp(true)
        #expect(clears == 1)
        relay.detach()
    }

    @Test func repeatedSelectionRefreshRetainsAConfirmedCurrentCueButForcedResetStillRenewsOutputs() throws {
        let item = AVPlayerItem(asset: AVMutableComposition())
        var text: String?
        let relay = NativeEmbeddedCaptionRelay(item: item, selection: { "en" }) { text = $0 }
        let original = relay.output
        let timing = try #require(relay.timingOutput)
        let sample = try nativeSample(duration: CMTime(seconds: 5, preferredTimescale: 600), pts: .zero,
                                      subtype: kCMSubtitleFormatType_3GText)
        relay.legibleOutput(original, didOutputAttributedStrings: [NSAttributedString(string: "Current resume cue")],
                            nativeSampleBuffers: [], forItemTime: .zero)
        relay.legibleOutput(timing, didOutputAttributedStrings: [], nativeSampleBuffers: [sample], forItemTime: .zero)
        relay.refreshCurrentCaption(preservingConfirmedCue: true)
        relay.refreshCurrentCaption(preservingConfirmedCue: true)
        #expect(relay.output === original && text == "Current resume cue")
        #expect(relay.output.suppressesPlayerRendering)
        relay.refreshCurrentCaption()
        #expect(relay.output !== original && text == nil)
        #expect(!relay.output.suppressesPlayerRendering)
        relay.detach()
    }

    @Test func selectionRefreshCoalescesPendingOutputButLanguageChangeAndOffRemainAuthoritative() throws {
        let item = AVPlayerItem(asset: AVMutableComposition())
        var choice: AnyHashable? = "en"
        var text: String?
        let relay = NativeEmbeddedCaptionRelay(item: item, selection: { choice }) { text = $0 }
        relay.refreshCurrentCaption()
        let pending = relay.output
        relay.refreshCurrentCaption(preservingConfirmedCue: true)
        #expect(relay.output === pending)
        choice = "fr"
        relay.refreshCurrentCaption(preservingConfirmedCue: true)
        let current = relay.output
        #expect(current !== pending && text == nil)
        relay.legibleOutput(pending, didOutputAttributedStrings: [NSAttributedString(string: "Old English")],
                            nativeSampleBuffers: [], forItemTime: .zero)
        #expect(text == nil)
        relay.legibleOutput(current, didOutputAttributedStrings: [NSAttributedString(string: "Current French")],
                            nativeSampleBuffers: [], forItemTime: .zero)
        #expect(text == "Current French")
        choice = nil
        relay.refreshCurrentCaption(preservingConfirmedCue: true)
        #expect(text == nil && !relay.output.suppressesPlayerRendering && relay.timingOutput == nil)
        relay.legibleOutput(current, didOutputAttributedStrings: [NSAttributedString(string: "Stale French")],
                            nativeSampleBuffers: [], forItemTime: .zero)
        #expect(text == nil)
        relay.detach()
    }

    @Test func deferredSelectionKeepsBothOutputsAndRejectsOldCuesUntilPlayback() throws {
        let item = AVPlayerItem(asset: AVMutableComposition())
        var choice: AnyHashable? = "en"
        var defersRefresh = true
        var text: String?
        let relay = NativeEmbeddedCaptionRelay(item: item, selection: { choice },
            shouldDeferCaptionOutputRefresh: { defersRefresh }) { text = $0 }
        let original = relay.output
        let originalTiming = try #require(relay.timingOutput)
        defer { relay.detach() }
        relay.legibleOutput(original, didOutputAttributedStrings: [NSAttributedString(string: "English")],
                            nativeSampleBuffers: [], forItemTime: .zero)
        #expect(text == "English")

        for selection in [nil, AnyHashable("fr")] {
            choice = selection
            relay.refreshCurrentCaption(preservingConfirmedCue: true)
            relay.renderInApp(true)
            relay.refreshDeferredCaptionOutputsDuringPlayback()
            #expect(relay.output === original && relay.timingOutput === originalTiming)
            relay.legibleOutput(original, didOutputAttributedStrings: [NSAttributedString(string: "Old English")],
                                nativeSampleBuffers: [], forItemTime: .zero)
            #expect(text == nil && relay.confirmedText(at: .zero) == nil)
        }

        defersRefresh = false
        relay.refreshDeferredCaptionOutputsDuringPlayback()
        let renewed = relay.output
        #expect(renewed !== original && relay.timingOutput !== originalTiming)
        relay.legibleOutput(renewed, didOutputAttributedStrings: [NSAttributedString(string: "French")],
                            nativeSampleBuffers: [], forItemTime: .zero)
        relay.refreshDeferredCaptionOutputsDuringPlayback()
        #expect(relay.output === renewed && text == "French")
    }

    @Test func selectionRefreshDoesNotRetainAnUnboundedOrOutOfTimeCue() throws {
        let item = AVPlayerItem(asset: AVMutableComposition())
        var text: String?
        let relay = NativeEmbeddedCaptionRelay(item: item, selection: { "en" }) { text = $0 }
        let original = relay.output
        relay.legibleOutput(original, didOutputAttributedStrings: [NSAttributedString(string: "Unpaired text")],
                            nativeSampleBuffers: [], forItemTime: .zero)
        relay.refreshCurrentCaption(preservingConfirmedCue: true)
        #expect(relay.output !== original && text == nil)
        let futureOutput = relay.output
        let timing = try #require(relay.timingOutput)
        let future = CMTime(seconds: 35, preferredTimescale: 600)
        let sample = try nativeSample(duration: CMTime(seconds: 5, preferredTimescale: 600), pts: future,
                                      subtype: kCMSubtitleFormatType_3GText)
        relay.legibleOutput(futureOutput, didOutputAttributedStrings: [NSAttributedString(string: "Future cue")],
                            nativeSampleBuffers: [], forItemTime: future)
        relay.legibleOutput(timing, didOutputAttributedStrings: [], nativeSampleBuffers: [sample], forItemTime: future)
        #expect(relay.confirmedText(at: .zero) == nil)
        relay.refreshCurrentCaption(preservingConfirmedCue: true)
        #expect(relay.output !== futureOutput && text == nil)
        relay.detach()
    }

    @Test func identicalWordsAtANewCueTimeInvalidatePresentationWithoutRepublishingText() {
        let item = AVPlayerItem(asset: AVMutableComposition())
        var textChanges = 0
        var presentationChanges = 0
        let relay = NativeEmbeddedCaptionRelay(item: item, onPresentationChange: { presentationChanges += 1 }) { _ in textChanges += 1 }
        for _ in 0..<3 {
            relay.legibleOutput(relay.output, didOutputAttributedStrings: [NSAttributedString(string: "Same words")],
                                nativeSampleBuffers: [], forItemTime: .zero)
            relay.renderInApp(true)
        }
        #expect(textChanges == 1 && presentationChanges == 1)
        relay.legibleOutput(relay.output, didOutputAttributedStrings: [NSAttributedString(string: "Same words")],
                            nativeSampleBuffers: [], forItemTime: CMTime(seconds: 10, preferredTimescale: 600))
        #expect(textChanges == 1 && presentationChanges == 2)
        relay.detach()
    }

    @Test func lateActualDurationInvalidatesAPausedPresentationEvenWhenTheWordsDoNotChange() throws {
        let item = AVPlayerItem(asset: AVMutableComposition())
        var changes = 0
        let relay = NativeEmbeddedCaptionRelay(item: item, selection: { "en" }, onPresentationChange: { changes += 1 }) { _ in }
        let start = CMTime(seconds: 50, preferredTimescale: 600)
        let end = CMTime(seconds: 60, preferredTimescale: 600)
        relay.legibleOutput(relay.output, didOutputAttributedStrings: [NSAttributedString(string: "Same words")],
                            nativeSampleBuffers: [], forItemTime: start)
        #expect(relay.text(at: end) == "Same words")
        changes = 0
        let sample = try nativeSample(duration: CMTime(seconds: 10, preferredTimescale: 600), pts: start)
        let output = try #require(relay.timingOutput)
        relay.legibleOutput(output, didOutputAttributedStrings: [], nativeSampleBuffers: [sample], forItemTime: start)
        #expect(relay.text(at: end) == nil && changes == 1)
        relay.legibleOutput(output, didOutputAttributedStrings: [], nativeSampleBuffers: [sample], forItemTime: start)
        #expect(changes == 1)
        relay.detach()
    }

    @Test func productionCaptionGetterObservesMeaningfulCueRevisions() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/NativeApplePlayerPresentation.swift"), encoding: .utf8)
        #expect(source.contains("_ = embeddedCaptionRevision"))
        #expect(source.contains("self?.embeddedCaptionRevision &+= 1"))
    }

    @Test func internalAsynchronousOffAcknowledgementDoesNotRebuildOutputsOrClearAgain() {
        let item = AVPlayerItem(asset: AVMutableComposition())
        var choice: AnyHashable? = "fr"
        var clears = 0
        let relay = NativeEmbeddedCaptionRelay(item: item, selection: { choice }, clearNativeCaption: {
            clears += 1
            choice = nil
            return true
        }) { _ in }
        relay.refreshCurrentCaption()
        let output = relay.output
        let timing = relay.timingOutput
        relay.legibleOutput(output, didOutputAttributedStrings: [NSAttributedString(string: "French cue")],
                            nativeSampleBuffers: [], forItemTime: .zero)
        #expect(clears == 1 && relay.text(at: .zero) == nil)
        relay.renderInApp(true)
        relay.outputSequenceWasFlushed(output)
        #expect(relay.output === output && relay.timingOutput === timing)
        choice = "fr"
        relay.renderInApp(true)
        relay.legibleOutput(output, didOutputAttributedStrings: [NSAttributedString(string: "French cue")],
                            nativeSampleBuffers: [], forItemTime: .zero)
        #expect(clears == 1 && relay.output === output && relay.text(at: .zero) == "French cue")
        // Real Off after the internal transaction still invalidates the cue.
        choice = nil
        relay.renderInApp(true)
        #expect(relay.output !== output && relay.text(at: .zero) == nil && relay.timingOutput == nil)
        relay.detach()
    }

    @Test func realLanguageChangeDuringNativeClearRejectsTheOldOutputImmediately() {
        let item = AVPlayerItem(asset: AVMutableComposition())
        var choice: AnyHashable? = "fr"
        let relay = NativeEmbeddedCaptionRelay(item: item, selection: { choice }, clearNativeCaption: { true }) { _ in }
        relay.renderInApp(false)
        relay.renderInApp(true)
        let french = relay.output
        choice = "en"
        relay.legibleOutput(french, didOutputAttributedStrings: [NSAttributedString(string: "Stale French")],
                            nativeSampleBuffers: [], forItemTime: .zero)
        #expect(relay.output !== french && relay.text(at: .zero) == nil)
        relay.legibleOutput(relay.output, didOutputAttributedStrings: [NSAttributedString(string: "English")],
                            nativeSampleBuffers: [], forItemTime: .zero)
        #expect(relay.text(at: .zero) == "English")
        relay.detach()
    }

    @Test func persistentOffIsNotHiddenByAnUnacknowledgedInternalClear() async throws {
        let item = AVPlayerItem(asset: AVMutableComposition())
        var choice: AnyHashable? = "fr"
        let relay = NativeEmbeddedCaptionRelay(item: item, selection: { choice }, clearNativeCaption: {
            choice = nil
            return true
        }) { _ in }
        relay.renderInApp(false)
        relay.renderInApp(true)
        let previous = relay.output
        #expect(relay.text(at: .zero) == nil)
        for _ in 0..<100 where relay.output === previous {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(relay.output !== previous && relay.timingOutput == nil)
        #expect(!relay.output.suppressesPlayerRendering && relay.text(at: .zero) == nil)
        relay.detach()
    }

    @Test func failedNativeClearDoesNotMaskARealOffSelection() {
        let item = AVPlayerItem(asset: AVMutableComposition())
        var choice: AnyHashable? = "fr"
        let relay = NativeEmbeddedCaptionRelay(item: item, selection: { choice }, clearNativeCaption: { false }) { _ in }
        relay.renderInApp(false)
        relay.renderInApp(true)
        let previous = relay.output
        choice = nil
        relay.renderInApp(true)
        #expect(relay.output !== previous && relay.text(at: .zero) == nil)
        relay.detach()
    }

    @Test func detachCancelsThePendingNativeClearReconciliation() async throws {
        let item = AVPlayerItem(asset: AVMutableComposition())
        var choice: AnyHashable? = "fr"
        let relay = NativeEmbeddedCaptionRelay(item: item, selection: { choice }, clearNativeCaption: {
            choice = nil
            return true
        }) { _ in }
        relay.renderInApp(false)
        relay.renderInApp(true)
        relay.detach()
        let detached = relay.output
        try await Task.sleep(for: .milliseconds(600))
        #expect(relay.output === detached && item.outputs.isEmpty && relay.item == nil)
    }
}
#endif
