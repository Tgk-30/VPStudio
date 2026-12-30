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

    /// The window with the app's own pages. Below their smallest size Back and the last rows would be cut off.
    /// `windowResizability` can't say this: the movie plays in the same window and may be smaller.
    static func browser(size: CGSize? = nil) -> UIWindowScene.GeometryPreferences.Vision {
        UIWindowScene.GeometryPreferences.Vision(
            size: size.map { CGSize(width: max($0.width, ContentView.minimumSize.width),
                                    height: max($0.height, ContentView.minimumSize.height)) },
            minimumSize: ContentView.minimumSize,
            maximumSize: systemDefault,
            resizingRestrictions: .freeform
        )
    }

    /// The same window once a movie is in it: no smallest size but the system's, until the player sets its own.
    static func hostedPlayer() -> UIWindowScene.GeometryPreferences.Vision {
        UIWindowScene.GeometryPreferences.Vision(minimumSize: systemDefault, maximumSize: systemDefault,
                                                 resizingRestrictions: .freeform)
    }

    /// Leaving a limit out would keep the one the window has.
    static let systemDefault = CGSize(width: UIProposedSceneSizeNoPreference, height: UIProposedSceneSizeNoPreference)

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
