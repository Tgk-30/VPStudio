import Foundation

/// Pure-value policy for gesture-based interactions on the player surface.
///
/// Keeps all threshold magic numbers out of the view layer and makes
/// gesture decisions testable.
enum PlayerGesturePolicy {

    // MARK: - Double-Tap to Seek

    /// The maximum time between two taps to count as a double-tap, in seconds.
    static let doubleTapMaxInterval: TimeInterval = 0.35

    /// Seek offset applied when double-tapping the left half.
    static let doubleTapSeekBackSeconds: TimeInterval = -TimeInterval(PlayerCinematicChromePolicy.skipBackInterval)

    /// Seek offset applied when double-tapping the right half.
    static let doubleTapSeekForwardSeconds: TimeInterval = TimeInterval(PlayerCinematicChromePolicy.skipForwardInterval)

    /// The fraction of the player surface width that defines the
    /// left/right tap zones. The center dead zone is excluded.
    static let doubleTapZoneFraction: Double = 0.35

    /// Whether a double-tap on the video surface may seek at all.
    ///
    /// Locked controls and a presented modal both mean something else owns the
    /// surface — a double-tap there is a dismissal or a mis-tap, not a seek. A
    /// non-positive or unknown duration means there is nothing to seek within
    /// (a still-preparing stream reports zero).
    static func allowsSurfaceDoubleTapSeek(
        isControlsLocked: Bool,
        isControlModalPresented: Bool,
        duration: TimeInterval
    ) -> Bool {
        guard !isControlsLocked, !isControlModalPresented else { return false }
        guard duration.isFinite, duration > 0 else { return false }
        return true
    }

    /// Determines the seek offset for a double-tap at a given x position.
    ///
    /// - Parameters:
    ///   - tapX: The x-coordinate of the tap in the player surface.
    ///   - surfaceWidth: The total width of the player surface.
    /// - Returns: The seek offset, or `nil` if the tap is in the center dead zone.
    static func doubleTapSeekOffset(
        tapX: Double,
        surfaceWidth: Double,
        seekInterval: TimeInterval = 10,
        forwardSeekInterval: TimeInterval? = nil
    ) -> TimeInterval? {
        guard surfaceWidth.isFinite, surfaceWidth > 0, tapX >= 0, tapX <= surfaceWidth else { return nil }
        func valid(_ seconds: TimeInterval) -> TimeInterval? {
            seconds.isFinite && seconds > 0 && seconds <= 120 ? seconds : nil
        }
        let fraction = tapX / surfaceWidth
        if fraction <= doubleTapZoneFraction {
            return valid(seekInterval).map { -$0 }
        } else if fraction >= (1 - doubleTapZoneFraction) {
            return valid(forwardSeekInterval ?? seekInterval)
        }
        return nil // Center dead zone
    }

    // MARK: - Seek Feedback Direction

    /// Indicates the visual direction for a seek animation.
    enum SeekDirection: Sendable, Equatable {
        case backward
        case forward

        /// SF Symbol for the transient double-tap seek badge.
        var symbolName: String {
            switch self {
            case .backward: return "gobackward"
            case .forward: return "goforward"
            }
        }

        /// Whether the badge anchors to the leading edge of the surface. The
        /// badge sits over the tap zone that produced it. Kept as a Bool so this
        /// policy stays free of a SwiftUI dependency; the view maps it to an
        /// `Alignment`.
        var anchorsToLeadingEdge: Bool {
            self == .backward
        }
    }

    /// The direction implied by a seek offset.
    static func seekDirection(for offset: TimeInterval) -> SeekDirection {
        offset < 0 ? .backward : .forward
    }

    /// How long the double-tap seek badge stays on screen, in seconds. Long
    /// enough to register, short enough not to sit over the picture.
    static let seekFeedbackDuration: TimeInterval = 0.9

    /// Horizontal centre of a seek zone as a fraction of the surface width.
    ///
    /// The badge is placed at the centre of the zone that produced it, which
    /// both explains the gesture and keeps the badge well inside the window.
    /// A fixed edge inset cannot: the player's overlay stack uses
    /// `ignoresSafeArea`, so its coordinate space runs past the window edge and
    /// a small inset lands outside the visible bounds.
    static func seekZoneCenterFraction(anchorsToLeadingEdge: Bool) -> Double {
        let halfZone = doubleTapZoneFraction / 2
        return anchorsToLeadingEdge ? halfZone : 1 - halfZone
    }

    /// Accessible description for a completed double-tap seek.
    static func seekFeedbackAccessibilityLabel(
        direction: SeekDirection,
        seconds: Int
    ) -> String {
        switch direction {
        case .backward: return "Skipped back \(seconds) seconds"
        case .forward: return "Skipped forward \(seconds) seconds"
        }
    }

    // MARK: - Swipe Gesture Thresholds

    /// Minimum vertical distance (in points) for a swipe gesture to register.
    static let swipeMinimumDistance: Double = 30.0

    /// Maximum horizontal distance allowed during a vertical swipe
    /// (prevents diagonal swipes from triggering volume/brightness).
    static let swipeMaxHorizontalDeviation: Double = 40.0
}
