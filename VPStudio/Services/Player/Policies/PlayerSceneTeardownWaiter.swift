import Foundation

/// A completed AVKit transition can precede its UIKit scene disconnection.
/// Wait for actual scene removal, with a bounded fallback, before opening a browser.
@MainActor
enum PlayerSceneTeardownWaiter {
    struct BrowserReturnSnapshot {
        let sceneIDs: Set<String>

        init(hasRetainedOrigin: Bool, connectedSceneIDs: () -> Set<String>) {
            sceneIDs = hasRetainedOrigin ? [] : connectedSceneIDs()
        }

        func requiresWait(restoreRequested: Bool) -> Bool {
            restoreRequested && !sceneIDs.isEmpty
        }
    }

    static func waitForDisconnection(
        maximumPollCount: Int = 20,
        isConnected: () -> Bool,
        sleep: () async throws -> Void = { try await Task.sleep(for: .milliseconds(50)) }
    ) async -> Bool {
        for _ in 0..<max(0, maximumPollCount) {
            guard !Task.isCancelled else { return false }
            guard isConnected() else { return true }
            do { try await sleep() } catch { return false }
        }
        return !Task.isCancelled && !isConnected()
    }
}
