#if os(visionOS)
import UIKit

@MainActor
enum PlayerWindowGeometryPreferences {
    static func fitted(size: CGSize, ratio: CGFloat) -> UIWindowScene.GeometryPreferences.Vision {
        let bounds = PlayerAspectRatioPolicy.windowBounds(for: ratio)
        return UIWindowScene.GeometryPreferences.Vision(
            size: size,
            minimumSize: bounds.minimum,
            maximumSize: bounds.maximum,
            resizingRestrictions: .uniform
        )
    }

    static func freeform() -> UIWindowScene.GeometryPreferences.Vision {
        UIWindowScene.GeometryPreferences.Vision(
            minimumSize: PlayerCinematicChromePolicy.appleEnvironmentWindowMinimumSize,
            maximumSize: PlayerCinematicChromePolicy.appleEnvironmentWindowMaximumSize,
            // UIKit's .none disables resizing; it does not remove restrictions.
            resizingRestrictions: .freeform
        )
    }
}
#endif
