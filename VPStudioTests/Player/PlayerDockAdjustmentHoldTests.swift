import Foundation
import Testing
@testable import VPStudio

@Suite("Windowed dock editing and visibility")
struct PlayerDockAdjustmentHoldTests {
    @Test func aHeldControlBlocksIdleHideAndASecondTapUntilRelease() {
        let source = UUID()
        let token = PlayerDockAdjustmentHold.Token(sourceRevision: source, controlID: UUID())
        var hold = PlayerDockAdjustmentHold()
        #expect(canHide(adjusting: hold.isActive(sourceRevision: source)))
        let began = hold.update(isEditing: true, token: token, sourceRevision: source)
        #expect(began)
        let active = hold.isActive(sourceRevision: source)
        #expect(!canHide(adjusting: active))
        #expect(PlayerViewStatePolicy.controlsToggleAction(isControlModalPresented: false, isShowingControls: true,
            playbackState: .playing, isPlaying: true, isScrubbing: false, isShowingSubtitlePicker: false,
            isShowingAudioPicker: false, isControlsLocked: false, isShowingEnvironmentPicker: false,
            isShowingCinemaSettings: false, isAdjustingDockControl: active) == .keepVisibleAndCancelScheduledHide)
        let ended = hold.update(isEditing: false, token: token, sourceRevision: source)
        #expect(ended)
        #expect(canHide(adjusting: hold.isActive(sourceRevision: source)))
    }

    @Test func aLateReleaseFromThePreviousDockCannotUnpinItsReplacement() {
        let source = UUID()
        let old = PlayerDockAdjustmentHold.Token(sourceRevision: source, controlID: UUID())
        let replacement = PlayerDockAdjustmentHold.Token(sourceRevision: source, controlID: UUID())
        var hold = PlayerDockAdjustmentHold()
        hold.update(isEditing: true, token: old, sourceRevision: source)
        hold.update(isEditing: true, token: replacement, sourceRevision: source)
        let oldRelease = hold.update(isEditing: false, token: old, sourceRevision: source)
        #expect(!oldRelease)
        #expect(!canHide(adjusting: hold.isActive(sourceRevision: source)))
        let release = hold.update(isEditing: false, token: replacement, sourceRevision: source)
        let duplicate = hold.update(isEditing: false, token: replacement, sourceRevision: source)
        #expect(release && !duplicate)
        #expect(canHide(adjusting: hold.isActive(sourceRevision: source)))
    }

    @Test func aNewVideoCannotInheritThePreviousVideoAdjustment() {
        let source = UUID(), successor = UUID()
        let old = PlayerDockAdjustmentHold.Token(sourceRevision: source, controlID: UUID())
        let next = PlayerDockAdjustmentHold.Token(sourceRevision: successor, controlID: UUID())
        var hold = PlayerDockAdjustmentHold()
        hold.update(isEditing: true, token: old, sourceRevision: source)
        #expect(canHide(adjusting: hold.isActive(sourceRevision: successor)))
        hold.update(isEditing: true, token: next, sourceRevision: successor)
        let lateBegin = hold.update(isEditing: true, token: old, sourceRevision: successor)
        let lateEnd = hold.update(isEditing: false, token: old, sourceRevision: successor)
        #expect(!lateBegin && !lateEnd)
        #expect(!canHide(adjusting: hold.isActive(sourceRevision: successor)))
    }

    @Test func releasingAnAdjustmentDoesNotOverrideOtherReasonsToKeepControls() {
        #expect(!canHide(adjusting: false, playing: false))
        #expect(!canHide(adjusting: false, scrubbing: true))
        #expect(!canHide(adjusting: false, popover: true))
        #expect(!canHide(adjusting: false, voiceOver: true))
    }

    @Test func editingEdgesAndRemovedControlsBothReachTheOwnedIdleTimer() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let directory = root.appendingPathComponent("VPStudio/Views/Windows/Player")
        let player = try String(contentsOf: directory.appendingPathComponent("PlayerView.swift"), encoding: .utf8)
        let deck = try String(contentsOf: directory.appendingPathComponent("PlayerTransportDeck.swift"), encoding: .utf8)
        let update = try #require(player.range(of: "private func updateDockAdjustment("))
        let binding = try #require(player.range(of: "private var playbackVolumeBinding:", range: update.upperBound..<player.endIndex))
        let implementation = player[update.lowerBound..<binding.lowerBound]
        #expect(implementation.contains("guard dockAdjustmentHold.update("))
        #expect(implementation.contains("scheduleControlsHide()"))
        #expect(player.contains("onEditingChanged: updateDockAdjustment"))
        // The volume control is the deck's own drag now: it reports both edges itself.
        #expect(deck.contains("if !isDragging { isDragging = true; onEditingChanged(token, true) }"))
        #expect(deck.contains("onEditingChanged(token, false)"))
        #expect(deck.contains(".onDisappear { onEditingChanged(token, false) }"))

        let schedule = try #require(player.range(of: "private func scheduleControlsHide()"))
        let cancel = try #require(player.range(of: "controlsHideTask?.cancel()", range: schedule.upperBound..<player.endIndex))
        let delay = try #require(player.range(of: "try? await Task.sleep(for: delay)", range: cancel.upperBound..<player.endIndex))
        let hide = try #require(player.range(of: "isShowingControls = false", range: delay.upperBound..<player.endIndex))
        #expect(player[cancel.lowerBound..<delay.lowerBound].contains("!isAdjustingDockControl"))
        #expect(player[delay.upperBound..<hide.lowerBound].contains("isAdjustingDockControl: isAdjustingDockControl"))
        #expect(player[delay.upperBound..<hide.lowerBound].contains("!isWindowedChromeCovered"))
        #expect(player[delay.upperBound..<hide.lowerBound].contains("!nativeApplePlayer.isTransitioning"))
    }

    private func canHide(adjusting: Bool, playing: Bool = true, scrubbing: Bool = false,
                         popover: Bool = false, voiceOver: Bool = false) -> Bool {
        PlayerViewStatePolicy.shouldAutoHideControls(playbackState: .playing, isPlaying: playing,
            isScrubbing: scrubbing, isShowingSubtitlePicker: false, isShowingAudioPicker: false,
            isControlsLocked: false, isShowingEnvironmentPicker: false, isShowingCinemaSettings: false,
            isShowingPlaybackOptionsPopover: popover, isVoiceOverRunning: voiceOver, isAdjustingDockControl: adjusting)
    }
}
