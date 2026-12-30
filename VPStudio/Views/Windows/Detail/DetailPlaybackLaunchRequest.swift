import Foundation

/// A single explicit Play tap. Held by the browser route, not the Detail view,
/// so rebuilding the browser after closing playback cannot replay the tap.
final class DetailPlaybackLaunchRequest: Hashable, Sendable {
    let id = UUID()
    let discoverPlayNext: DiscoverPlayNextSelection?
    @MainActor private var wasClaimed = false

    init?(action: DetailInitialAction, discoverPlayNext: DiscoverPlayNextSelection? = nil) {
        guard DetailInitialActionPolicy.isPlayOnOpen(action) else { return nil }
        self.discoverPlayNext = action == .playBestCached ? discoverPlayNext : nil
    }

    @MainActor
    func claim(isCurrent: () -> Bool) -> Bool {
        guard !Task.isCancelled, !wasClaimed, isCurrent() else { return false }
        wasClaimed = true
        return true
    }

    static func == (lhs: DetailPlaybackLaunchRequest, rhs: DetailPlaybackLaunchRequest) -> Bool {
        lhs === rhs
    }

    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
