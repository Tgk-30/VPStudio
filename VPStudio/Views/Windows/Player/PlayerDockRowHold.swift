import SwiftUI

/// The dock's row is laid out once, when the dock appears. What it was laid out for is kept while
/// it is on screen, so no control moves under a pinch: one that is not ready yet stands in its
/// place, disabled, and one that turns out not to apply keeps its place until the dock is next
/// built (it hid, a sheet covered it, the source changed or the viewer edited the dock).
///
/// Accepted limit: a dock set never to hide is built once for a film. If the film turns out to have
/// no chapters, Chapters stays dimmed in its place until the end, and says why. A place that closes
/// up under the eyes was judged worse.
struct PlayerDockRowHold: Equatable {
    struct Key: Equatable {
        let source: PlayerSourceChoicePolicy.WindowedContext
        let pins: [PlayerControlPreferences.DockShortcut]
        let first: PlayerControlPreferences.DockShortcut
    }

    let key: Key
    let slots: PlayerChromeLayoutPolicy.DockAvailability
    /// An episode's Next: found, or still being looked for. A film has none and gets no place.
    var holdsNext = false
}

/// Keeps `held` equal to what the dock was laid out for. While the dock is hidden the next row is
/// taken only after its fade, so the row doesn't shift as it goes.
struct PlayerDockRowHolder: ViewModifier {
    let isShown: Bool
    let next: PlayerDockRowHold
    @Binding var held: PlayerDockRowHold?

    static let fade: Duration = .milliseconds(600)

    private struct Hidden: Equatable {
        let isShown: Bool
        let next: PlayerDockRowHold?
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: isShown ? next.key : nil, initial: true) { _, key in
                if let key, held?.key != key { held = next }
            }
            .task(id: Hidden(isShown: isShown, next: isShown ? nil : next)) {
                guard !isShown, held != nil, held != next else { return }
                try? await Task.sleep(for: Self.fade)
                if !Task.isCancelled { held = next }
            }
    }
}

/// Every row the dock was laid out with while it was shown, for tests. The dock below the picture is
/// an ornament that a test's window does not show, so what it was told to draw is read here.
@MainActor
final class PlayerDockRowRecorder {
    struct Row: Equatable {
        let position: PlayerChromeLayoutPolicy.DockPresentation
        let plan: PlayerChromeLayoutPolicy.DockPlan
        let width: CGFloat
        var holdsNext = false
        /// The title's own Picture button, in the dock below the picture.
        var titlePicture = TitlePicture.absent
    }

    enum TitlePicture { case absent, waiting, ready }

    private(set) var rows: [Row] = []
    /// Presses on the dock's Subtitles that opened the full list, each with its reasons.
    private(set) var fullLists: [String] = []

    func noteFullList(_ line: String) { fullLists.append(line) }

    func record(_ row: Row?) { if let row { rows.append(row) } }
}

extension EnvironmentValues {
    /// Nil in the app.
    @Entry var playerDockRowRecorder: PlayerDockRowRecorder? = nil
}
