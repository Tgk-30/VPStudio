import SwiftUI

/// The two other ways to ask for Back, for a page that hides the system's Back and draws its own:
/// VoiceOver's escape gesture on the page, and Command-[ on the button. Both call what the button
/// calls. The page's own `dismiss` is read by a leaf, so the page is not redrawn when it changes
/// (see `VPDismissButton`).
struct VPBackGesture: ViewModifier {
    /// Fixed for a page: it picks a branch, so a change would build the page again.
    var isActive = true
    let action: (DismissAction) -> Void
    @State private var asked = 0

    func body(content: Content) -> some View {
        if isActive {
            content
                .accessibilityElement(children: .contain)
                .accessibilityAction(.escape) { asked += 1 }
                .background { Leaf(asked: asked, action: action) }
        } else {
            content
        }
    }

    private struct Leaf: View {
        let asked: Int
        let action: (DismissAction) -> Void
        @Environment(\.dismiss) private var dismiss

        var body: some View {
            Color.clear.accessibilityHidden(true).allowsHitTesting(false)
                .onChange(of: asked) { action(dismiss) }
        }
    }
}

/// For a page that closes itself from code, not from a button: it sets a request, and this small view
/// behind it, the only one that reads `dismiss`, leaves the page and then does what comes after.
struct VPLeaveRequest: Equatable {
    private let id = UUID()
    /// Asked just before the page closes, never after: closing can clear what the answer depends on.
    /// If it says no, the page stays and nothing follows.
    let allowed: () -> Bool
    let after: () -> Void

    init(allowed: @escaping () -> Bool = { true }, after: @escaping () -> Void) {
        self.allowed = allowed
        self.after = after
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

struct VPLeavesPage: View {
    let request: VPLeaveRequest?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Color.clear.accessibilityHidden(true).allowsHitTesting(false)
            .onChange(of: request) { _, request in
                guard let request, request.allowed() else { return }
                dismiss()
                request.after()
            }
    }
}

/// On the page's Back button itself: Command-[, and VoiceOver's escape while it stands on the button.
/// The bar's buttons are outside the page, so the page's own escape (`VPBackGesture`) does not reach
/// them; the system's Back answers there by itself. No shortcut while a film covers the window: the
/// page behind it must not go back unseen.
struct VPBackShortcut: ViewModifier {
    let action: (DismissAction) -> Void
    @Environment(\.browserCoveredByHostedPlayback) private var isCovered
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content.keyboardShortcut(isCovered ? nil : KeyboardShortcut("[", modifiers: .command))
            .accessibilityAction(.escape) { action(dismiss) }
    }
}
