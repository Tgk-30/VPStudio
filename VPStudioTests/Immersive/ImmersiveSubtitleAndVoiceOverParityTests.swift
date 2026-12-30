#if os(visionOS)
import Foundation
import RealityKit
import Testing
@testable import VPStudio

private func immersiveSource(_ relativePath: String) throws -> String {
    let repositoryRoot = TestSourceTree.url(#filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    return try String(
        contentsOf: repositoryRoot.appendingPathComponent(relativePath),
        encoding: .utf8
    )
}

private let cinemaPath = "VPStudio/Views/Immersive/Cinema/CinemaImmersiveContent.swift"
private let hdriPath = "VPStudio/Views/Immersive/HDRISkyboxEnvironment.swift"
private let customPath = "VPStudio/Views/Immersive/CustomEnvironmentView.swift"

/// The cinema environment — the built-in one, and the one whose
/// `ScreenSizePreset` sizing `ImmersiveSubtitleRenderer` was written against —
/// had no subtitle attachment at all, while the HDRI and custom environments
/// both had one. Subtitled content played untranslated the moment you entered it.
@Suite("Cinema Immersive Subtitles")
struct CinemaImmersiveSubtitleTests {

    @Test("Cinema declares a subtitle attachment like the other environments")
    func cinemaDeclaresSubtitleAttachment() throws {
        let source = try immersiveSource(cinemaPath)
        #expect(source.contains("Attachment(id: \"immersiveSubtitle\")"))
        #expect(source.contains("ImmersiveScreenCaptions(baseFontSize:"))
    }

    @Test("All three immersive environments render subtitles")
    func everyImmersiveEnvironmentRendersSubtitles() throws {
        for path in [cinemaPath, hdriPath, customPath] {
            let source = try immersiveSource(path)
            #expect(
                source.contains("Attachment(id: \"immersiveSubtitle\")"),
                "Missing subtitle attachment in \(path)"
            )
            #expect(source.contains("ImmersiveScreenCaptions(baseFontSize:"))
        }
    }

    @Test("The subtitle panel is positioned and re-positioned against the screen")
    func subtitlePanelTracksTheScreen() throws {
        let source = try immersiveSource(cinemaPath)
        // Placed on creation and kept in step as the screen moves with seat
        // offset, distance, or a screen-size change.
        #expect(source.contains("positionSubtitlePanel(subtitlePanel, for: screenEntity)"))
        #expect(source.contains("positionSubtitlePanel(subtitlePanel, for: screen)"))
        #expect(source.contains("scene.subtitleEntity = subtitlePanel"))
        // The update closure must actually bind attachments to reach them.
        #expect(source.contains("} update: { content, attachments in"))
    }

    @Test("The cached subtitle entity is dropped when the space is left")
    func subtitleEntityIsResetWithTheOtherInteractionEntities() throws {
        let source = try immersiveSource(cinemaPath)
        // Retaining it across a visit would leave `update:` repositioning a
        // detached entity from the previous session.
        #expect(source.contains("subtitleEntity = nil"))
    }

    @Test("Subtitle size follows the user's stored preference")
    func subtitleSizeFollowsStoredPreference() throws {
        let source = try immersiveSource(cinemaPath)
        let settings = try immersiveSource("VPStudio/Core/Database/SettingsManager.swift")
        let read = try #require(settings.range(of: "func playerSubtitleFontSize() async throws -> Double?"))
        let end = try #require(settings.range(of: "\n    }", range: read.upperBound..<settings.endIndex))
        #expect(settings[read.upperBound..<end.lowerBound].contains("getString(key: SettingsKeys.subtitleFontSize)"))
        #expect(source.contains("appState.settingsManager.playerSubtitleFontSize()"))
        #expect(source.contains("subtitleFontSize = SubtitleSettingsPolicy.resolvedSavedFontSize(storedSize)"))
        #expect(source.contains("fallbackFontSize: subtitleFontSize"))
        #expect(source.contains("ScreenSizePreset.cinema.subtitleFontSize"))
    }
}

/// Every immersive environment hides its controls by default and reveals them
/// only via a RealityKit tap-catcher entity. Those entities carried no
/// `AccessibilityComponent`, so with VoiceOver on there was nothing to focus and
/// no way to summon the only interface the space has — and any reveal timed out
/// after 10s.
@Suite("Immersive Controls VoiceOver Reachability")
struct ImmersiveVoiceOverReachabilityTests {

    @Test("Controls start visible under VoiceOver only")
    func initialVisibility() {
        #expect(ImmersiveControlsPolicy.initialControlsVisibility(isVoiceOverRunning: true))
        #expect(ImmersiveControlsPolicy.initialControlsVisibility(isVoiceOverRunning: false) == false)
    }

    @Test("Controls never auto-dismiss under VoiceOver")
    func autoDismissSuppressed() {
        #expect(ImmersiveControlsPolicy.shouldAutoDismissControls(isVoiceOverRunning: false))
        #expect(ImmersiveControlsPolicy.shouldAutoDismissControls(isVoiceOverRunning: true) == false)
    }

    @Test("A scrub extends the dismissal delay rather than blocking it")
    func scrubExtendsRatherThanBlocks() {
        // Blocking was circular: the guard suppressed dismissal, and the only
        // thing that cleared the guard was the panel hiding — which the guard
        // prevented. A system-cancelled drag (hand leaves the tracking volume,
        // no `onEnded`) latched auto-dismiss off for the whole session.
        let idle = ImmersiveControlsPolicy.autoDismissDelay(isScrubbing: false)
        let scrubbing = ImmersiveControlsPolicy.autoDismissDelay(isScrubbing: true)
        #expect(idle == ImmersiveControlsPolicy.autoDismissInterval)
        #expect(scrubbing == ImmersiveControlsPolicy.scrubHoldInterval)
        #expect(scrubbing > idle, "a scrub must extend, not shorten, the delay")
        // Crucially it is finite — the bracket always closes on its own.
        #expect(scrubbing < .seconds(600))
    }

    @Test("Every environment brackets a scrub and suppresses dismissal")
    func everyEnvironmentTracksScrubState() throws {
        for path in [cinemaPath, hdriPath, customPath] {
            let source = try immersiveSource(path)
            #expect(
                source.contains(".immersiveControlScrubBegan"),
                "\(path) does not observe scrub start"
            )
            #expect(
                source.contains(".immersiveControlScrubEnded"),
                "\(path) does not observe scrub end"
            )
            #expect(
                source.contains("autoDismissDelay(")
                    && source.contains("isScrubbing: isScrubbingImmersiveControls"),
                "\(path) does not pass scrub state to the dismissal policy"
            )
        }
    }

    @Test("Guards are re-evaluated, not just consulted when a timer is armed")
    func armedTimersAreReEvaluated() throws {
        // Both guards live in `scheduleAutoDismiss`, which only runs when a timer
        // is *scheduled*. Setting a flag alone left an already-armed timer running
        // — the panel still vanished mid-scrub, and still vanished ~10s after
        // VoiceOver was switched on. Each trigger must re-schedule to cancel it.
        for path in [cinemaPath, hdriPath, customPath] {
            let source = try immersiveSource(path)
            let scrubBegan = try #require(
                source.range(of: ".immersiveControlScrubBegan)) { _ in")
            )
            let afterScrubBegan = String(source[scrubBegan.upperBound...].prefix(500))
            #expect(
                afterScrubBegan.contains("scheduleAutoDismiss()"),
                "\(path) sets the scrub flag without cancelling the armed timer"
            )

            let voiceOver = try #require(
                source.range(of: "onChange(of: accessibilityVoiceOverEnabled)")
            )
            let afterVoiceOver = String(source[voiceOver.upperBound...].prefix(1_400))
            #expect(
                afterVoiceOver.contains("scheduleAutoDismiss()"),
                "\(path) does not re-evaluate an armed timer when VoiceOver changes"
            )
            // Must run on BOTH transitions: without re-scheduling when VoiceOver
            // is switched off, no timer is ever armed again and the panel stays
            // pinned open for the rest of the session.
            #expect(
                !afterVoiceOver.contains("guard isRunning else { return }"),
                "\(path) only handles VoiceOver turning on, leaving the panel pinned"
            )
        }
    }

    @Test("The panel disappearing closes an open scrub bracket")
    func panelDisappearanceClosesScrubBracket() throws {
        // The panel owns the drag gesture, so if it is hidden mid-scrub its
        // gesture never delivers `onEnded` and `…ScrubEnded` is never posted.
        // Left stuck true, the scrub guard would block auto-dismiss for the whole
        // remaining session — the same latch class already fixed in the windowed
        // scrubber, and reintroduced by the scrub guard itself.
        for path in [cinemaPath, hdriPath, customPath] {
            let source = try immersiveSource(path)
            #expect(
                source.contains("onChange(of: isShowingImmersiveControls)"),
                "\(path) does not close the scrub bracket when the panel hides"
            )
        }
    }

    @Test("The controls panel posts both ends of the scrub bracket")
    func panelPostsScrubBracket() throws {
        let source = try immersiveSource("VPStudio/Views/Immersive/ImmersivePlayerControlsView.swift")
        #expect(source.contains("name: .immersiveControlScrubBegan"))
        #expect(source.contains("name: .immersiveControlScrubEnded"))
    }

    @Test("The tap catcher's announced value tracks the panel state")
    func tapCatcherValueTracksState() {
        #expect(ImmersiveControlsPolicy.tapCatcherAccessibilityValue(isShowingControls: true)
            == "Controls shown")
        #expect(ImmersiveControlsPolicy.tapCatcherAccessibilityValue(isShowingControls: false)
            == "Controls hidden")
        #expect(ImmersiveControlsPolicy.tapCatcherAccessibilityLabel.isEmpty == false)
    }

    @Test("Applying accessibility makes the entity a focusable, activatable element")
    @MainActor
    func applyConfiguresComponent() {
        let entity = Entity()
        ImmersiveTapCatcherAccessibility.apply(to: entity, isShowingControls: false)

        let component = entity.components[AccessibilityComponent.self]
        #expect(component != nil)
        #expect(component?.isAccessibilityElement == true)
        #expect(component?.label != nil)
        #expect(component?.value != nil)
        #expect(component?.systemActions.contains(.activate) == true)
    }

    @Test("Re-applying refreshes the component rather than duplicating it")
    @MainActor
    func applyIsIdempotent() {
        let entity = Entity()
        ImmersiveTapCatcherAccessibility.apply(to: entity, isShowingControls: false)
        ImmersiveTapCatcherAccessibility.apply(to: entity, isShowingControls: true)

        // Component sets are keyed by type, so the second call replaces the first.
        #expect(entity.components[AccessibilityComponent.self] != nil)
        #expect(entity.components[AccessibilityComponent.self]?.isAccessibilityElement == true)
    }

    @Test("Every immersive environment makes its tap catcher accessible")
    func everyEnvironmentAppliesTapCatcherAccessibility() throws {
        for path in [cinemaPath, hdriPath, customPath] {
            let source = try immersiveSource(path)
            #expect(
                source.contains("ImmersiveTapCatcherAccessibility.apply("),
                "Tap catcher is not accessibility-exposed in \(path)"
            )
            #expect(
                source.contains("ImmersiveControlsPolicy.shouldAutoDismissControls("),
                "Auto-dismiss is not VoiceOver-guarded in \(path)"
            )
            #expect(
                source.contains("ImmersiveControlsPolicy.initialControlsVisibility("),
                "Initial visibility is not VoiceOver-aware in \(path)"
            )
        }
    }
}

/// The cinema picture changes size with the movie, independently of the seat.
/// Where the text goes on it: `AsterCaptionLayoutTests`.
@Suite("Cinema Subtitle Geometry")
struct CinemaSubtitleGeometryTests {

    // The width tests below call the SHARED helper rather than re-deriving the
    // formula. An earlier version of this suite duplicated the arithmetic
    // locally and asserted 4800pt for a 6m screen — which passed while the
    // implementation used the wrong points-per-metre scale, capping subtitles
    // four times wider than intended. A test that recomputes what it is checking
    // cannot catch the thing being checked.

    @Test("Subtitle width uses the shared points-per-metre scale")
    func widthUsesSharedScale() {
        let sixMetres = ScreenSizePreset.subtitleMaxWidth(forScreenWidthMetres: 6.0)
        #expect(sixMetres == 6.0
            * ScreenSizePreset.subtitleWidthFraction
            * ScreenSizePreset.subtitlePointsPerMetre)
        // Sanity-check the scale itself against a preset that declares both.
        #expect(ScreenSizePreset.subtitleMaxWidth(
            forScreenWidthMetres: CGFloat(ScreenSizePreset.cinema.width)
        ) == ScreenSizePreset.cinema.subtitleMaxWidth)
    }

    @Test("Subtitle width tracks the configured screen width")
    func widthScalesWithScreen() {
        #expect(ScreenSizePreset.subtitleMaxWidth(forScreenWidthMetres: 6.0)
            > ScreenSizePreset.subtitleMaxWidth(forScreenWidthMetres: 3.0))
    }

    @Test("A very small screen still gets a legible minimum width")
    func widthHasAFloor() {
        #expect(ScreenSizePreset.subtitleMaxWidth(forScreenWidthMetres: 0.1) == 600)
    }

    @Test("The cap stays inside the screen it belongs to")
    func widthNeverExceedsTheScreen() {
        // 80% of the screen, so a full-width line always has margin either side.
        for metres in [3.0, 6.0, 10.0, 16.0] {
            let width = ScreenSizePreset.subtitleMaxWidth(forScreenWidthMetres: CGFloat(metres))
            let screenPoints = CGFloat(metres) * ScreenSizePreset.subtitlePointsPerMetre
            #expect(width < screenPoints, "Subtitles would overrun a \(metres)m screen")
        }
    }
}

#endif
