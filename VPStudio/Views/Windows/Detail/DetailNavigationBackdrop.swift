#if os(visionOS)
import SwiftUI

/// At rest the page's own background runs under the bar (no navy band above
/// a title without a backdrop, B7); once the heading has scrolled away the bar
/// gets its opaque surface back over the content beneath it.
enum DetailNavigationBackdropPolicy {
    static func surface(headingIsVisible: Bool, plainPage: Bool = false) -> Color {
        plainPage || headingIsVisible ? .clear : VPColor.detailNavigationPlane
    }

    /// The bar's own buttons: white on artwork or the dark bar; the palette's
    /// text color on a plain page (setup or failure card), which has neither.
    static func barForeground(plainPage: Bool) -> Color {
        plainPage ? VPColor.textPrimary : .white
    }

    /// visionOS draws system bar buttons and the bar title white whatever
    /// their foreground style says. On a plain page in Daybreak (light) the
    /// title page draws its own Back and Share glyphs in the palette's text
    /// color, and leaves the bar title out: the page heading right below names
    /// the title (candidate 53: all three white on the pale page).
    static func drawsOwnBarItems(plainPage: Bool, daybreak: Bool) -> Bool { plainPage && daybreak }
}

/// A bar button of the title page, drawn here and not by the system: the system's title bar draws
/// a circle whatever border shape it is asked for, so Back and Share ignored the corner
/// preference (candidate 91's frames of the three looks). The palette's text color on a plain
/// page; white on its own dark material over artwork or the dark bar.
struct DetailPlainBarGlyph: View {
    let systemImage: String
    var onArtwork = false
    var corners = VPAppearanceStore.shared.preferences.corners
    var side: HorizontalAlignment = .center

    var body: some View {
        Image(systemName: systemImage).modifier(VPBarButtonFace(onArtwork: onArtwork, corners: corners, side: side))
    }
}

struct DetailNavigationBackdrop: ViewModifier {
    let surface: Color

    func body(content: Content) -> some View {
        // Give the system bar an opaque, theme-matched surface to sample
        // without replacing the native title or covering its buttons.
        content.safeAreaInset(edge: .top, spacing: 0) {
            Color.clear
                .frame(height: 1)
                .background(surface, ignoresSafeAreaEdges: .top)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }
    }
}
#endif
