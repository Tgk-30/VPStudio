import AVFoundation
import Foundation
import Testing
@testable import VPStudio

@Suite("Paused native caption preference")
struct AVPlayerPausedCaptionPreferenceTests {
    @Test func onlyExplicitLanguageSelectionsSupplyARefreshPreference() {
        for language in ["fr", "fr-CA", "zh-Hant-TW"] {
            #expect(AVPlayerSeekRequest.manualCaptionLanguage(isAutomatic: false, language: language) == language)
            #expect(AVPlayerSeekRequest.manualCaptionLanguage(isAutomatic: true, language: language) == nil)
        }
        #expect(AVPlayerSeekRequest.manualCaptionLanguage(isAutomatic: false, language: nil) == nil)
    }

    @Test func malformedOrUnboundedMetadataDoesNotBecomeAPreference() {
        for language in ["", " fr", "fr\n", "en--US", "en_ US", String(repeating: "a", count: 129)] {
            #expect(AVPlayerSeekRequest.manualCaptionLanguage(isAutomatic: false, language: language) == nil)
        }
    }

    @Test @MainActor func aligningCaptionsDoesNotChangeAudioOrPausedTransport() {
        let item = AVPlayerItem(asset: AVMutableComposition())
        let player = AVPlayer(playerItem: item)
        player.volume = 0.37
        player.defaultRate = 1.5
        player.setMediaSelectionCriteria(AVPlayerMediaSelectionCriteria(
            preferredLanguages: ["ja"], preferredMediaCharacteristics: nil
        ), forMediaCharacteristic: .audible)
        player.setMediaSelectionCriteria(AVPlayerMediaSelectionCriteria(
            preferredLanguages: ["en"], preferredMediaCharacteristics: [.transcribesSpokenDialogForAccessibility]
        ), forMediaCharacteristic: .legible)
        #expect(AVPlayerSeekRequest.alignPausedCaptionPreference(in: player, language: "fr-CA"))
        #expect(player.mediaSelectionCriteria(forMediaCharacteristic: .legible)?.preferredLanguages == ["fr-CA"])
        #expect(player.mediaSelectionCriteria(forMediaCharacteristic: .legible)?.preferredMediaCharacteristics == [.transcribesSpokenDialogForAccessibility])
        #expect(player.mediaSelectionCriteria(forMediaCharacteristic: .audible)?.preferredLanguages == ["ja"])
        #expect(player.currentItem === item && player.rate == 0 && player.defaultRate == 1.5 && player.volume == 0.37)
    }

    @Test @MainActor func offAndAutomaticHintsLeaveExistingCriteriaUntouched() {
        let player = AVPlayer()
        let original = AVPlayerMediaSelectionCriteria(preferredLanguages: ["en"], preferredMediaCharacteristics: nil)
        player.setMediaSelectionCriteria(original, forMediaCharacteristic: .legible)
        let hints: [String?] = [nil, "", "fr\n"]
        for language in hints {
            #expect(!AVPlayerSeekRequest.alignPausedCaptionPreference(in: player, language: language))
            #expect(player.mediaSelectionCriteria(forMediaCharacteristic: .legible)?.preferredLanguages == ["en"])
            #expect(player.rate == 0)
        }
    }

    @Test @MainActor func invalidTargetsCannotChangePreferencesOrDetachTheMovie() async {
        let item = AVPlayerItem(asset: AVMutableComposition())
        let player = AVPlayer(playerItem: item)
        player.setMediaSelectionCriteria(AVPlayerMediaSelectionCriteria(
            preferredLanguages: ["en"], preferredMediaCharacteristics: nil
        ), forMediaCharacteristic: .legible)
        let request = AVPlayerSeekRequest(player: player, to: .nan, refreshesPausedRendering: true,
            pausedCaptionLanguage: "fr")
        #expect(await request.wait() == .invalidTarget)
        #expect(player.currentItem === item && player.rate == 0)
        #expect(player.mediaSelectionCriteria(forMediaCharacteristic: .legible)?.preferredLanguages == ["en"])
    }

    @Test @MainActor func ordinarySeeksDoNotApplyThePausedRenderingHint() async {
        let player = AVPlayer()
        player.setMediaSelectionCriteria(AVPlayerMediaSelectionCriteria(
            preferredLanguages: ["en"], preferredMediaCharacteristics: nil
        ), forMediaCharacteristic: .legible)
        let request = AVPlayerSeekRequest(player: player, to: 1, pausedCaptionLanguage: "fr")
        _ = await request.wait(timeout: .milliseconds(20))
        #expect(player.rate == 0)
        #expect(player.mediaSelectionCriteria(forMediaCharacteristic: .legible)?.preferredLanguages == ["en"])
    }

    @Test func nativePausedSeekUsesTheCurrentExplicitSelection() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "private func beginNativePausedSeek("))
        let end = try #require(source.range(of: "private func cancelNativePausedSeek()", range: start.upperBound..<source.endIndex))
        let seek = source[start.lowerBound..<end.lowerBound]
        #expect(seek.contains("player.currentItem?.currentMediaSelection"))
        #expect(seek.contains("selection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: group)"))
        #expect(seek.contains("selection.selectedMediaOption(in: group)?.extendedLanguageTag"))
        #expect(seek.contains("pausedCaptionLanguage: retainedChoice == nil ? captionLanguage : nil"))
    }

    @Test func nativeOffSeeksDoNotReloadAnUnselectedCaptionGraph() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "private func beginNativePausedSeek("))
        let end = try #require(source.range(of: "private func cancelNativePausedSeek()", range: start.upperBound..<source.endIndex))
        let seek = source[start.lowerBound..<end.lowerBound]
        #expect(seek.contains("player.currentItem?.currentMediaSelection.selectedMediaOption(in: group) != nil"))
        #expect(seek.contains("refreshesPausedRendering: refreshesCaptionRendering"))
        #expect(seek.contains("if refreshesCaptionRendering, let item = player.currentItem"))
        let special = try #require(seek.range(of: "if let captionRefreshClock, let detachedCaptionChoice"))
        let ordinary = try #require(seek.range(of: "} else {", range: special.upperBound..<seek.endIndex))
        #expect(seek[special.lowerBound..<ordinary.lowerBound].contains("at: captionRefreshClock"))
        #expect(seek[special.lowerBound..<ordinary.lowerBound].contains("detachedCaptionChoice: detachedCaptionChoice"))
        #expect(!seek[ordinary.lowerBound...].contains("refreshesPausedRendering: true"))
    }

    @Test @MainActor func newerCaptionChoiceAppliesOnceWithoutChangingTransport() {
        let item = AVPlayerItem(asset: AVMutableComposition())
        let player = AVPlayer(playerItem: item)
        player.volume = 0.37
        player.defaultRate = 1.5
        var applied = 0
        let choice = AVPlayerSeekRequest.CaptionSelectionUpdate(item: item) { received in
            #expect(received === item)
            applied += 1
        }
        #expect(choice.apply(to: player))
        #expect(!choice.apply(to: player))
        #expect(applied == 1)
        #expect(player.currentItem === item && player.rate == 0 && player.defaultRate == 1.5 && player.volume == 0.37)
    }

    @Test @MainActor func aReplacedMovieRejectsAndConsumesAnOldChoice() {
        let original = AVPlayerItem(asset: AVMutableComposition())
        let replacement = AVPlayerItem(asset: AVMutableComposition())
        let player = AVPlayer(playerItem: original)
        var applied = false
        let choice = AVPlayerSeekRequest.CaptionSelectionUpdate(item: original) { _ in applied = true }
        player.replaceCurrentItem(with: replacement)
        #expect(!choice.apply(to: player))
        player.replaceCurrentItem(with: original)
        #expect(!choice.apply(to: player))
        #expect(!applied)
    }

    @Test @MainActor func detachedChoiceIsBoundToTheOriginalItemAndIsOneShot() {
        let original = AVPlayerItem(asset: AVMutableComposition())
        let replacement = AVPlayerItem(asset: AVMutableComposition())
        var applied = 0
        let wrong = AVPlayerSeekRequest.CaptionSelectionUpdate(item: original) { _ in applied += 1 }
        #expect(!wrong.apply(toItem: replacement))
        #expect(!wrong.apply(toItem: original))
        let exact = AVPlayerSeekRequest.CaptionSelectionUpdate(item: original) { selected in
            #expect(selected === original)
            applied += 1
        }
        #expect(exact.apply(toItem: original))
        #expect(!exact.apply(toItem: original))
        #expect(applied == 1)
    }

    @Test @MainActor func invalidExactClockCannotApplyDetachedChoiceOrChangeTheItem() async {
        let item = AVPlayerItem(asset: AVMutableComposition())
        let player = AVPlayer(playerItem: item)
        let needsChoice = AVPlayerSeekRequest.CaptionSelectionUpdate(item: item) { _ in
            Issue.record("Invalid seek must not apply a detached selection")
        }
        let request = AVPlayerSeekRequest(player: player, at: .invalid, refreshesPausedRendering: true,
            detachedCaptionChoice: needsChoice)
        #expect(await request.wait() == .invalidTarget)
        #expect(player.currentItem === item && player.rate == 0)
    }

    @Test @MainActor func pendingCaptionChoiceDoesNotKeepTheMovieAlive() {
        var item: AVPlayerItem? = AVPlayerItem(asset: AVMutableComposition())
        weak var original = item
        let choice = AVPlayerSeekRequest.CaptionSelectionUpdate(item: item!) { _ in
            Issue.record("An expired movie must not receive an old caption choice")
        }
        item = nil
        #expect(original == nil)
        #expect(!choice.apply(to: AVPlayer()))
    }

    @Test @MainActor func replacingAPendingChoiceAppliesOnlyTheLatestChoiceIncludingOff() {
        let item = AVPlayerItem(asset: AVMutableComposition())
        let player = AVPlayer(playerItem: item)
        var selected = "fr"
        var pending: AVPlayerSeekRequest.CaptionSelectionUpdate? = .init(item: item) { _ in selected = "en" }
        pending = .init(item: item) { _ in selected = "off" }
        #expect(pending?.apply(to: player) == true)
        #expect(selected == "off")
    }

    @Test func pendingSeekRetainsManualSubtitleChoicesAndClearsThemOnCancellation() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        for name in ["selectAVSubtitle", "selectKSSubtitle", "activateLoadedSubtitleTrack", "selectSubtitlesOff"] {
            let start = try #require(source.range(of: "private func \(name)("))
            let end = try #require(source.range(of: "\n    private func ", range: start.upperBound..<source.endIndex))
            #expect(source[start.lowerBound..<end.lowerBound].contains("retainSubtitleChoiceDuringNativePausedSeek("))
        }
        let start = try #require(source.range(of: "private func cancelNativePausedSeek()"))
        let end = try #require(source.range(of: "\n    private func ", range: start.upperBound..<source.endIndex))
        #expect(source[start.lowerBound..<end.lowerBound].contains("nativePausedSeekCaptionSelection = nil"))
    }

    @Test func expandedPausedSeekKeepsTheExactSelectedOptionInsteadOfItsLanguage() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let player = root.appendingPathComponent("VPStudio/Views/Windows/Player")
        let view = try String(contentsOf: player.appendingPathComponent("PlayerView.swift"), encoding: .utf8)
        let presentation = try String(contentsOf: player.appendingPathComponent("NativeApplePlayerPresentation.swift"), encoding: .utf8)
        let start = try #require(presentation.range(of: "func detachedExpandedCaptionChoiceForSeek("))
        let end = try #require(presentation.range(of: "func loadedTextGroup(", range: start.upperBound..<presentation.endIndex))
        let choice = presentation[start.lowerBound..<end.lowerBound]
        #expect(choice.contains("let session = expandedCaptionSession, playerController?.player === player"))
        #expect(choice.contains("session.item.status == .readyToPlay"))
        #expect(choice.contains("!selection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: group)"))
        #expect(choice.contains("let option = selection.selectedMediaOption(in: group)"))
        #expect(choice.contains("LoadedTextChoice(item: session.item, group: group, option: option).reselect()"))
        #expect(view.contains("? nativeApplePlayer.detachedExpandedCaptionChoiceForSeek(in: player) : nil"))
        #expect(view.contains("pausedCaptionLanguage: retainedChoice == nil ? captionLanguage : nil, detachedCaptionChoice: retainedChoice"))
    }

    @Test func firstExpandedCueRefreshRequiresAnOwnedPausedSelectionAfterTheSceneMoves() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent(
            "VPStudio/Views/Windows/Player/NativeApplePlayerPresentation.swift"), encoding: .utf8)
        let transition = try #require(source.range(of: "let result = await requestExpandedExperience(controller, canStart: canContinue)"))
        let refresh = try #require(source.range(of: "await refreshPausedEntryCaption(", range: transition.upperBound..<source.endIndex))
        let presented = try #require(source.range(of: "isPresented = experience.experience == .expanded", range: refresh.upperBound..<source.endIndex))
        #expect(source[transition.lowerBound..<refresh.lowerBound].contains("restored.rate == 0, let loadedText"))
        #expect(source[refresh.lowerBound..<presented.lowerBound].contains("ownsExpansion: canContinue"))
        #expect(source[refresh.lowerBound..<presented.lowerBound].contains("Task.isCancelled || !canContinue()"))
        let body = try #require(source.range(of: "private func refreshPausedEntryCaption("))
        let end = try #require(source.range(of: "func requestExpandedExperience(", range: body.upperBound..<source.endIndex))
        let entry = source[body.lowerBound..<end.lowerBound]
        #expect(entry.contains("loadedText?.menuID == session.menuID && player.currentItem === session.item"))
        #expect(entry.contains("!Task.isCancelled && ownsExpansion()"))
        #expect(entry.contains("session.request.ownsPlayer() && session.request.ownsSelection() && player.rate == 0"))
        #expect(entry.contains("let initialOption = session.initialOption"))
        #expect(entry.contains("selectedMediaOption(in: group) == initialOption"))
        #expect(entry.contains("at: clock, refreshesPausedRendering: true"))
        #expect(entry.contains("detachedCaptionChoice: choice, ownsPausedRendererRefresh: ownsPausedEntry"))
        #expect(entry.contains("wait(timeout: .seconds(2), isCurrent:"))
        #expect(!entry.contains("player.play("))
    }

    @Test(arguments: [false, true])
    @MainActor
    func retiredSubtitleSelectionDoesNotAuthorizeARendererRetry(turnOff: Bool) {
        let followup = AVPlayerSeekRequest.Followup()
        var track: Int? = 1
        func ownsCaption() -> Bool {
            PlayerLoadedCaptionExpansionPolicy.stillOwns(1, current: track) { true }
        }
        #expect(ownsCaption())
        // Model the change after detach but before the first seek's
        // acknowledgement can retry the same item. No AVPlayer is made.
        track = turnOff ? nil : 2
        let dispatched = followup.claimRetry(ifCurrent: ownsCaption)
        #expect(!dispatched)
    }

    @Test @MainActor func aRendererRetryCanBeClaimedOnceAndNeverAfterCancellation() {
        let current = AVPlayerSeekRequest.Followup()
        let first = current.claimRetry { true }
        let duplicate = current.claimRetry { true }
        #expect(first && !duplicate)

        let cancelled = AVPlayerSeekRequest.Followup()
        let raced = cancelled.claimRetry {
            cancelled.cancel()
            return true
        }
        #expect(!raced && !cancelled.isActive)
    }

    @Test func aPausedRendererRetryRechecksOwnershipBeforeIssuingTheSecondSeek() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent(
            "VPStudio/Services/Player/Engines/AVPlayerSeekRequest.swift"), encoding: .utf8)
        let comment = try #require(source.range(of: "Reattaching HLS can finish its initial seek"))
        let retry = try #require(source.range(of: "player.seek(to: time,", range: comment.upperBound..<source.endIndex))
        let completion = try #require(source.range(of: "completion(retried && landed && ownsPausedRendererRefresh())",
            range: retry.upperBound..<source.endIndex))
        let fence = source[comment.upperBound..<retry.lowerBound]
        #expect(fence.contains("guard followup.claimRetry(ifCurrent: ownsPausedRendererRefresh)"))
        #expect(source[retry.upperBound..<completion.lowerBound].contains("player.currentItem === resetItem"))
    }
}
