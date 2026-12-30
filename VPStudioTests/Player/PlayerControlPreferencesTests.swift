import Foundation
import Testing
#if os(visionOS)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@Suite("Player Control Preferences")
struct PlayerControlPreferencesTests {
    #if os(visionOS)
    @Test func quickDockMoveRestoresTheExactRaisedPositionAfterReopening() throws {
        var prior = PlayerControlPreferences.standard
        prior.position = .raised
        prior.layout = .compact
        prior.hideAfterSeconds = 12
        prior.skipForwardSeconds = 30
        prior.prefersTitleInDock = true
        prior.prefersVolumeInDock = false
        let move = prior.quickDockMove
        #expect(move.from == .raised && move.to == .belowPicture)
        let next = try #require(prior.movingDock(move))
        let saved = PlayerControlPreferences.decode(next.encoded)
        #expect(saved.position == .belowPicture)
        #expect(saved.quickDockMove.to == .raised)
        #expect(saved.layout == .compact && saved.hideAfterSeconds == 12 && saved.skipForwardSeconds == 30)
        #expect(saved.prefersTitleInDock && !saved.prefersVolumeInDock)
        let restored = try #require(saved.movingDock(saved.quickDockMove))
        #expect(restored.position == .raised && restored.prefersTitleInDock)
        #expect(PlayerControlPreferences.decode(Data()).quickDockMove.to == .bottom)
    }

    @Test func quickDockMoveRejectsAChangedAnchorButPreservesOtherNewSettings() throws {
        var live = PlayerControlPreferences.standard
        let presented = live.quickDockMove
        live.hideAfterSeconds = 3
        live.skipBackwardSeconds = 5
        live.showsTechnicalInfo = true
        let adopted = try #require(live.movingDock(presented))
        #expect(adopted.position == .belowPicture && adopted.hideAfterSeconds == 3
            && adopted.skipBackwardSeconds == 5 && adopted.showsTechnicalInfo)
        live.position = .raised
        #expect(live.movingDock(presented) == nil)
        #expect(adopted.movingDock(presented) == nil)
    }

    @MainActor @Test(arguments: [false, true])
    func quickDockActionAndPreviewRenderBothDirections(largest: Bool) throws {
        let width: CGFloat = largest ? 422 : 640
        let size: DynamicTypeSize = largest ? .accessibility5 : .large
        var current = PlayerControlPreferences.standard
        current.position = .raised
        current.prefersTitleInDock = true
        let context = try #require(PlayerDockPreviewContext(size: .init(width: 760, height: 460),
            reservesEpisodeSpace: true, hasNextEpisode: true, mediaTitle: "Harbor House", episodeTitle: "S2 · E4"))
        for label in ["raised", "below"] {
            let offer = current.quickDockMove
            let content = VStack(alignment: .leading, spacing: 12) {
                PlayerQuickDockMoveRow(offer: offer) { Issue.record("Rendering does not move the dock") }
                PlayerWindowDockPreview(preferences: current, context: context)
            }
            .padding(16).frame(width: width)
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, .dark)
            .background(VPColor.abyss)
            let capture = try #require(ImageRenderer(content: content).uiImage)
            #expect(capture.cgImage?.width == Int(width))
            if let root = ProcessInfo.processInfo.environment["VPSTUDIO_QUICK_DOCK_RENDER"] {
                try #require(capture.pngData()).write(to: URL(fileURLWithPath: root)
                    .appendingPathComponent("quick-dock-\(largest ? "largest" : "standard")-\(label).png"))
            }
            current = try #require(current.movingDock(offer))
        }
        #expect(current.position == .raised)
    }

    @Test func freshPictureFirstKeepsBothTheDockAndTitleOffThePicture() throws {
        let fresh = PlayerControlPreferences.decode(Data())
        let saved = try #require(JSONSerialization.jsonObject(with: fresh.encoded) as? [String: Any])
        #expect(fresh.position == .belowPicture)
        #expect(saved["titleInDetachedDock"] as? Bool == true)
        var prior = PlayerControlPreferences.standard
        prior.position = .belowPicture
        let legacy = try #require(JSONSerialization.jsonObject(with: prior.encoded) as? [String: Any])
        #expect(legacy["titleInDetachedDock"] == nil)
    }
    #endif

    @Test func defaultsAreCleanAndControlsRemainComfortable() {
        let value = PlayerControlPreferences.decode(Data())
        #if os(visionOS)
        #expect(value.position == .belowPicture)
        #expect(PlayerControlPreset.matching(value) == .pictureFirst)
        #expect(PlayerControlPreset.allCases.first == .pictureFirst)
        var expected = PlayerControlPreferences.standard
        expected.position = .belowPicture
        expected.prefersTitleInDock = true
        #expect(value == expected)
        #else
        #expect(value == .standard)
        #endif
        #expect(!value.showsTechnicalInfo)
        #expect(!value.showsDimShortcut)
        #expect(value.layout == .comfortable)
        #expect(value.autoHideDelay == .seconds(5))
        #expect(value.prefersVolumeInDock && value.prefersNextInDock)
    }

    @Test func anExplicitBalancedLayoutIsNotTreatedAsAnUnconfiguredPlayer() {
        let saved = PlayerControlPreferences.decode(PlayerControlPreferences.standard.encoded)
        #expect(saved == .standard)
        #expect(saved.position == .bottom)
        #expect(PlayerControlPreset.matching(saved) == .balanced)
    }

    #if os(visionOS)
    @Test func titlePlacementCanBeChangedAndSavedWithoutTouchingOtherControls() {
        var prior = PlayerControlPreferences.standard
        prior.position = .belowPicture
        prior.hideAfterSeconds = 12
        prior.seekInterval = 30
        prior.showsTechnicalInfo = true
        prior.prefersVolumeInDock = false
        let legacy = PlayerControlPreferences.decode(prior.encoded)
        #expect(!legacy.prefersTitleInDock)
        var selected = legacy
        selected.prefersTitleInDock = true
        let reloaded = PlayerControlPreferences.decode(selected.encoded)
        #expect(reloaded == selected && reloaded.prefersTitleInDock)
        selected = reloaded
        selected.prefersTitleInDock = false
        #expect(selected == legacy)
    }
    #endif

    @Test func customizationRoundTripsThroughPersistentDefaults() throws {
        let name = "PlayerControlPreferencesTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var value = PlayerControlPreferences.focused
        value.position = .raised
        value.hideAfterSeconds = 0
        value.seekInterval = 30
        value.showsTechnicalInfo = true
        value.showsDimShortcut = true
        value.prefersVolumeInDock = false
        value.prefersNextInDock = false
        defaults.set(value.encoded, forKey: PlayerControlPreferences.storageKey)
        let reopened = try #require(UserDefaults(suiteName: name))
        let saved = try #require(reopened.data(forKey: PlayerControlPreferences.storageKey))
        #expect(PlayerControlPreferences.decode(saved) == value)
        #expect(PlayerControlPreferences.decode(saved).autoHideDelay == nil)
        #expect(!PlayerControlPreferences.decode(saved).prefersVolumeInDock)
        #expect(!PlayerControlPreferences.decode(saved).prefersNextInDock)
    }

    @Test func undoRecoversTheExactCustomControlsAndNeverOverwritesAnotherEdit() throws {
        var custom = PlayerControlPreferences.focused
        custom.position = .raised
        custom.seekInterval = 30
        custom.prefersVolumeInDock = false
        custom.prefersNextInDock = false
        #expect(PlayerControlPreset.matching(custom) == nil)
        let transaction = try #require(PlayerControlPresetChange(current: custom, preset: .balanced))
        let persisted = PlayerControlPreferences.decode(transaction.applied.encoded)
        #expect(PlayerControlPreset.matching(persisted) == .balanced)
        #expect(transaction.undo(ifCurrent: persisted) == custom)
        #expect(PlayerControlPresetChange(current: persisted, preset: .balanced) == nil)
        var later = persisted
        later.seekInterval = 5
        #expect(transaction.undo(ifCurrent: later) == nil)
    }

    @Test func persistedDockChoicesSurviveAlongsideTheExistingCustomLayout() throws {
        var original = PlayerControlPreferences.focused
        original.position = .raised
        original.hideAfterSeconds = 12
        original.seekInterval = 30
        var payload = try #require(JSONSerialization.jsonObject(with: original.encoded) as? [String: Any])
        payload["showsVolumeInDock"] = false
        payload["showsNextInDock"] = false
        let saved = PlayerControlPreferences.decode(try JSONSerialization.data(withJSONObject: payload))
        let reopened = try #require(JSONSerialization.jsonObject(with: saved.encoded) as? [String: Any])
        #expect(reopened["showsVolumeInDock"] as? Bool == false)
        #expect(reopened["showsNextInDock"] as? Bool == false)
        #expect(saved.layout == .compact && saved.position == .raised)
        #expect(saved.hideAfterSeconds == 12 && saved.seekInterval == 30)
    }

    @Test(arguments: PlayerControlPreferences.seekIntervals)
    func skipIntervalsHaveMatchingSymbolsAndPersist(_ seconds: Int) {
        var value = PlayerControlPreferences.standard
        value.seekInterval = seconds
        let decoded = PlayerControlPreferences.decode(value.encoded)
        #expect(decoded.seekInterval == seconds)
        #expect(decoded.backSymbol == "gobackward.\(seconds)")
        #expect(decoded.forwardSymbol == "goforward.\(seconds)")
    }

    @Test func corruptOrUnsupportedValuesCannotCreateUnboundedTimersOrSeeks() throws {
        #expect(PlayerControlPreferences.decode(Data("bad json".utf8)) == .standard)
        var value = PlayerControlPreferences.standard
        value.hideAfterSeconds = Int.max
        value.seekInterval = -50
        var object = try #require(JSONSerialization.jsonObject(with: value.encoded) as? [String: Any])
        object["hideAfterSeconds"] = Int.max
        object["seekInterval"] = -50
        let decoded = PlayerControlPreferences.decode(try JSONSerialization.data(withJSONObject: object))
        #expect(decoded.hideAfterSeconds == 5)
        #expect(decoded.seekInterval == 10)
        object["layout"] = "unknown-layout"
        #expect(PlayerControlPreferences.decode(try JSONSerialization.data(withJSONObject: object)) == .standard)
    }

    @Test func resettingOnlyPlayerControlsPreservesOtherPreferences() throws {
        let name = "PlayerControlPreferencesTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("preserve", forKey: "unrelated.setting")
        defaults.set(PlayerControlPreferences.focused.encoded, forKey: PlayerControlPreferences.storageKey)
        defaults.set(PlayerControlPreferences.standard.encoded, forKey: PlayerControlPreferences.storageKey)
        #expect(defaults.string(forKey: "unrelated.setting") == "preserve")
        #expect(PlayerControlPreferences.decode(try #require(defaults.data(forKey: PlayerControlPreferences.storageKey))) == .standard)
    }

    @Test(arguments: PlayerControlPreferences.seekIntervals)
    func doubleTapUsesTheSameConfiguredSkipAsTheButtons(_ seconds: Int) {
        #expect(PlayerGesturePolicy.doubleTapSeekOffset(tapX: 10, surfaceWidth: 100, seekInterval: Double(seconds)) == -Double(seconds))
        #expect(PlayerGesturePolicy.doubleTapSeekOffset(tapX: 90, surfaceWidth: 100, seekInterval: Double(seconds)) == Double(seconds))
        #expect(PlayerGesturePolicy.doubleTapSeekOffset(tapX: 50, surfaceWidth: 100, seekInterval: Double(seconds)) == nil)
    }

    @Test func customSeekRejectsInvalidIntervals() {
        for interval: Double in [.nan, .infinity, -1, 0, 121] {
            #expect(PlayerGesturePolicy.doubleTapSeekOffset(tapX: 10, surfaceWidth: 100, seekInterval: interval) == nil)
        }
    }

    @Test func immersiveTimersRespectCustomizationWithoutInterruptingAScrub() {
        #expect(ImmersiveControlsPolicy.autoDismissDelay(isScrubbing: false, normalDelay: .seconds(12)) == .seconds(12))
        #expect(ImmersiveControlsPolicy.autoDismissDelay(isScrubbing: true, normalDelay: .seconds(3)) == .seconds(30))
        #expect(!ImmersiveControlsPolicy.shouldAutoDismissControls(isVoiceOverRunning: true))
    }

    @Test(arguments: PlayerControlPreferences.hideIntervals)
    func everyHideChoiceSurvivesRelaunch(_ seconds: Int) {
        var value = PlayerControlPreferences.standard
        value.hideAfterSeconds = seconds
        let saved = PlayerControlPreferences.decode(value.encoded)
        #expect(saved.autoHideDelay == (seconds == 0 ? nil : .seconds(seconds)))
    }

    @Test func settingsAndPlaybackSurfacesShareOneObservedPreference() throws {
        for path in [
            "Views/Windows/Player/PlayerView.swift",
            "Views/Windows/Player/PlayerCustomizationView.swift",
            "Views/Immersive/ImmersivePlayerControlsView.swift",
            "Views/Immersive/Cinema/CinemaImmersiveContent.swift",
            "Views/Immersive/HDRISkyboxEnvironment.swift",
            "Views/Immersive/CustomEnvironmentView.swift"
        ] {
            let source = try source(path)
            #expect(source.contains("@AppStorage(PlayerControlPreferences.storageKey)"), "Missing shared preference in \(path)")
        }
        let settings = try source("Views/Windows/Settings/Destinations/PlayerSettingsView.swift")
        #expect(settings.contains("PlayerCustomizationView()"))
    }

    @Test func customizationHoldsChromeAndIsDismissedBeforeClosingPlayback() throws {
        let source = try source("Views/Windows/Player/PlayerView.swift")
        #expect(source.contains(".sheet(isPresented: $isShowingPlayerCustomization)"))
        let sheets = try #require(source.range(of: "private var isControlSheetPresented: Bool"))
        let sheetEnd = try #require(source.range(of: "private var holdsAutomaticNextForPlayerInteraction:",
                                                range: sheets.upperBound..<source.endIndex))
        #expect(source[sheets.upperBound..<sheetEnd.lowerBound].contains("|| isShowingPlayerCustomization ||"))
        let coverageStart = try #require(source.range(of: "private var isWindowedChromeCovered: Bool"))
        let coverageEnd = try #require(source.range(of: "private var needsVisibleControlsForVoiceOver:",
            range: coverageStart.upperBound..<source.endIndex))
        #expect(source[coverageStart.lowerBound..<coverageEnd.lowerBound].contains("isControlSheetPresented"))
        let timerStart = try #require(source.range(of: "private func scheduleControlsHide()"))
        let launch = try #require(source.range(of: "controlsHideTask = Task", range: timerStart.upperBound..<source.endIndex))
        let admission = source[timerStart.lowerBound..<launch.lowerBound]
        #expect(admission.contains("!isWindowedChromeCovered"))
        #expect(admission.contains("let delay = controlPreferences.autoHideDelay"))
        #expect(source.contains("if isShowingPlayerCustomization, !requiresImmediatePlayerClose"))
        #expect(source.contains("playerCustomizationPresentationTask?.cancel()"))
        #expect(source.contains("case \"customization\":\n                    isShowingPlayerCustomization = false"))
    }

    @Test func immersiveNeverSettingAndVoiceOverCannotLeaveAnOldHideTimerRunning() throws {
        for path in [
            "Views/Immersive/Cinema/CinemaImmersiveContent.swift",
            "Views/Immersive/HDRISkyboxEnvironment.swift",
            "Views/Immersive/CustomEnvironmentView.swift"
        ] {
            let source = try source(path)
            let start = try #require(source.range(of: "private func scheduleAutoDismiss()"))
            let timer = String(source[start.lowerBound...])
            let cancel = try #require(timer.range(of: "autoDismissTask?.cancel()"))
            let never = try #require(timer.range(of: "guard let delay = controlPreferences.autoHideDelay"))
            #expect(cancel.lowerBound < never.lowerBound)
            #expect(timer.contains("ImmersiveControlsPolicy.shouldAutoDismissControls("))
            #expect(timer.contains("isChoosingTrack: engine.hasOpenImmersiveControlPanel"))
            #expect(timer.contains("normalDelay: delay"))
            let sleep = try #require(timer.range(of: "try? await Task.sleep("))
            let ownership = try #require(timer.range(of: "guard !Task.isCancelled, !engine.hasOpenImmersiveControlPanel else { return }"))
            let hide = try #require(timer.range(of: "isShowingImmersiveControls = false"))
            #expect(sleep.lowerBound < ownership.lowerBound && ownership.lowerBound < hide.lowerBound)
        }
    }

    private func source(_ path: String) throws -> String {
        let root = TestSourceTree.url(#filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("VPStudio/\(path)"), encoding: .utf8)
    }
}
