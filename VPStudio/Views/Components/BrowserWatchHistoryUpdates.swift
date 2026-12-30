import SwiftUI

private enum BrowserCoveredByHostedPlaybackKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var browserCoveredByHostedPlayback: Bool {
        get { self[BrowserCoveredByHostedPlaybackKey.self] }
        set { self[BrowserCoveredByHostedPlaybackKey.self] = newValue }
    }
}

/// UI delivery only. The notification and persisted checkpoints still reach
/// other windows, sync, and all non-browser observers as usual.
@MainActor
final class BrowserWatchHistoryDelivery {
    // Deliberately not observable: saving progress shouldn't invalidate the
    // hidden browser even when all we're changing is its pending bit.
    private var pending = false

    func record(isCovered: Bool) -> Bool {
        pending = isCovered
        return !isCovered
    }

    func flush(isCovered: Bool) -> Bool {
        guard !isCovered, pending else { return false }
        discard()
        return true
    }

    func discard() { pending = false }
}

private struct BrowserWatchHistoryUpdates: ViewModifier {
    @Environment(\.browserCoveredByHostedPlayback) private var covered
    @State private var delivery = BrowserWatchHistoryDelivery()
    let action: @MainActor () -> Void

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .watchHistoryDidChange)) { _ in
                if delivery.record(isCovered: covered) { action() }
            }
            .onChange(of: covered) { _, newValue in
                if delivery.flush(isCovered: newValue) { action() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .appWillResetAllData)) { _ in
                delivery.discard()
            }
    }
}

extension View {
    func onBrowserWatchHistoryChange(_ action: @escaping @MainActor () -> Void) -> some View {
        modifier(BrowserWatchHistoryUpdates(action: action))
    }
}
