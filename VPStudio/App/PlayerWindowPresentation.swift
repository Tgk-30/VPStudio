import SwiftUI

#if os(visionOS)
/// Pushes the player from the main browser's window. The environment carries this one object and
/// not a closure: the window makes a new closure with every run of its body, and each one that did
/// not compare equal worked out every page that opens a player again, a Home kept behind another tab
/// too (one body per press of a tab, 2026-12-23).
@MainActor
final class BrowserPlayerPush {
    private var push: @MainActor (PlayerSessionRequest) -> Bool

    init(_ push: @escaping @MainActor (PlayerSessionRequest) -> Bool = { _ in false }) { self.push = push }

    /// What a push does from now on. `push` must not hold the view that keeps this object.
    func update(_ push: @escaping @MainActor (PlayerSessionRequest) -> Bool) { self.push = push }

    func callAsFunction(_ request: PlayerSessionRequest) -> Bool { push(request) }

    /// How the main window opens a player. False asks the caller for a window of the player's own.
    /// A link can take seconds, and the window may be inactive when it arrives (a system prompt, for
    /// example): the film still opens inside it. Only pushing a window needs an active one.
    static func open(_ request: PlayerSessionRequest, hasWindow: Bool, phase: ScenePhase,
                     inside host: (@MainActor (PlayerSessionRequest) -> Bool)?,
                     pushing push: @MainActor (PlayerSessionRequest) -> Bool) -> Bool {
        guard hasWindow else { return false }
        if let host { return host(request) }
        return phase == .active && push(request)
    }
}

private struct BrowserPlayerPushKey: EnvironmentKey {
    static let defaultValue: BrowserPlayerPush? = nil
}

private struct BrowserPlayerHostKey: EnvironmentKey {
    static let defaultValue: (@MainActor (PlayerSessionRequest, UUID) -> Bool)? = nil
}

extension EnvironmentValues {
    /// Only the main browser supplies this action. An already-pushed or
    /// standalone player must not try to push another window.
    var pushPlayerFromBrowser: BrowserPlayerPush? {
        get { self[BrowserPlayerPushKey.self] }
        set { self[BrowserPlayerPushKey.self] = newValue }
    }

    var startBrowserHostedPlayback: (@MainActor (PlayerSessionRequest, UUID) -> Bool)? {
        get { self[BrowserPlayerHostKey.self] }
        set { self[BrowserPlayerHostKey.self] = newValue }
    }
}
#endif

private struct BrowserPlayerCloseKey: EnvironmentKey {
    static let defaultValue: (@MainActor (UUID) -> Void)? = nil
}

extension EnvironmentValues {
    /// Only an in-window player gets this action. It must not dismiss Main.
    var closeBrowserHostedPlayback: (@MainActor (UUID) -> Void)? {
        get { self[BrowserPlayerCloseKey.self] }
        set { self[BrowserPlayerCloseKey.self] = newValue }
    }
}

struct BrowserHostedPlaybackSlot {
    private(set) var request: PlayerSessionRequest?

    /// A duplicate presentation of the mounted request is already handled.
    /// Do not fall through to a second player window for that session.
    mutating func present(_ player: PlayerSessionRequest, claimOrigin: () -> Bool) -> Bool {
        guard !player.isTransportRedactedRestoration else { return false }
        if let request { return request.id == player.id }
        guard claimOrigin() else { return false }
        request = player
        return true
    }

    @discardableResult
    mutating func unmount(sessionID: UUID) -> Bool {
        guard request?.id == sessionID else { return false }
        request = nil
        return true
    }
}

struct PlayerWindowPresentation: DynamicProperty {
    @Environment(\.openWindow) private var openWindow
    #if os(visionOS)
    @Environment(\.pushPlayerFromBrowser) private var pushFromBrowser
    #endif

    /// Call after admitting the exact in-memory session. The dedicated
    /// recovery route remains available without a live browser origin.
    @MainActor func callAsFunction(_ request: PlayerSessionRequest) {
        #if os(visionOS)
        if pushFromBrowser?(request) == true { return }
        #endif
        openWindow(id: "player", value: request)
    }
}
