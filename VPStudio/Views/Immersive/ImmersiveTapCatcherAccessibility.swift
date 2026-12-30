#if os(visionOS)
import Foundation
import RealityKit

/// Makes an immersive environment's tap-catcher entity reachable by VoiceOver.
///
/// Each immersive environment (cinema, HDRI skybox, custom) builds a transparent
/// collision entity sitting behind the screen so a gaze+pinch anywhere around the
/// picture toggles the floating controls panel. Those entities carried only an
/// `InputTargetComponent`, which serves direct and indirect *pointer* input but
/// publishes nothing to the accessibility tree — so VoiceOver had no element to
/// focus and no way to summon the panel.
///
/// Adding an `AccessibilityComponent` gives the entity a focusable representation
/// and an activate action. Activation is delivered as an accessibility event on
/// the entity, not as a pinch, so each environment subscribes to
/// `AccessibilityEvents.Activate` and calls `activate()`, which posts what a tap posts.
///
/// This is a reachability backstop rather than the primary guarantee: the panel
/// also starts visible and stops auto-dismissing while VoiceOver runs (see
/// `ImmersiveControlsPolicy.initialControlsVisibility(isVoiceOverRunning:)` and
/// `shouldAutoDismissControls(isVoiceOverRunning:)`), so the controls are usable
/// even if an entity activation never arrives.
enum ImmersiveTapCatcherAccessibility {

    /// Applies (or refreshes) the accessibility representation of a tap catcher.
    ///
    /// Safe to call repeatedly — RealityKit component sets are idempotent, so the
    /// `update:` pass can refresh `value` as the panel's visibility changes.
    static func apply(
        to entity: Entity,
        isShowingControls: Bool
    ) {
        var accessibility = AccessibilityComponent()
        accessibility.isAccessibilityElement = true
        accessibility.label = LocalizedStringResource(
            stringLiteral: ImmersiveControlsPolicy.tapCatcherAccessibilityLabel
        )
        accessibility.value = LocalizedStringResource(
            stringLiteral: ImmersiveControlsPolicy.tapCatcherAccessibilityValue(
                isShowingControls: isShowingControls
            )
        )
        accessibility.systemActions = [.activate]
        entity.components.set(accessibility)
    }

    /// What activating the element does: the same as a tap on the picture.
    /// Accessibility activation reaches the entity as an `AccessibilityEvents.Activate`
    /// event, not as a pinch (journey J29: the element did nothing), so each
    /// environment subscribes to that event and calls this.
    static func activate() {
        NotificationCenter.default.post(name: .immersiveTapCatcherDidFire, object: nil)
    }
}
#endif
