import Foundation
#if os(visionOS)
import SwiftUI
#endif

/// When a room closes without the viewer asking, and what follows.
enum RoomLifecyclePolicy {
    /// How soon after the system closed a room the app may still reach the
    /// background for that close to count as part of going away (sleep, doff,
    /// the app switcher), rather than the viewer leaving with the Crown.
    static let systemDismissalSuspensionWindow: TimeInterval = 10

    /// The app staged no dismissal and none was in progress: visionOS closed
    /// the space (the Digital Crown, sleep or the app leaving the foreground).
    static func isSystemDismissal(appStagedDismiss: Bool, transitionInFlight: Bool) -> Bool {
        !appStagedDismiss && !transitionInFlight
    }

    /// How long after the room closed the window may still stop being active
    /// for the two to be one departure. A Crown exit leaves the window
    /// active; doffing or sleep takes both away together.
    static let windowDepartureGrace: TimeInterval = 1.5

    /// `windowLeftActiveAt` is when the player's window last stopped being
    /// active (it has not been active since). A window that was still in
    /// front well after the room closed saw a Crown exit, not a departure.
    static func adoptsSystemDismissal(dismissedAt: TimeInterval, windowLeftActiveAt: TimeInterval,
                                      now: TimeInterval) -> Bool {
        guard dismissedAt.isFinite, windowLeftActiveAt.isFinite, now.isFinite, now >= dismissedAt,
              now - dismissedAt <= systemDismissalSuspensionWindow else { return false }
        return windowLeftActiveAt - dismissedAt <= windowDepartureGrace
    }

    /// Reset All Data closes any room still open once a mounted player had the
    /// chance to close its own (a room opened from Environments has no player).
    static let resetDismissGrace: Duration = .milliseconds(300)

    static func dismissesRoomForReset(isSpaceOpen: Bool, isTransitionInFlight: Bool) -> Bool {
        isSpaceOpen && !isTransitionInFlight
    }
}

#if os(visionOS)
/// Mounted on the browser window, which outlives every player: closes the
/// room for Reset All Data even when no player is there to do it.
struct RoomResetDismissal: ViewModifier {
    let appState: AppState
    @ImmersiveSpaceDismisser private var dismissImmersiveSpace

    func body(content: Content) -> some View {
        content.onReceive(NotificationCenter.default.publisher(for: .appWillResetAllData)) { _ in
            Task { @MainActor in
                try? await Task.sleep(for: RoomLifecyclePolicy.resetDismissGrace)
                guard RoomLifecyclePolicy.dismissesRoomForReset(isSpaceOpen: appState.isImmersiveSpaceOpen,
                                                                isTransitionInFlight: appState.isImmersiveTransitionInFlight),
                      appState.beginImmersiveTransition() else { return }
                appState.stageImmersiveDismiss(reason: .userInitiated)
                await dismissImmersiveSpace()
                appState.completeImmersiveDismissIfStillPending()
            }
        }
    }
}
#endif
