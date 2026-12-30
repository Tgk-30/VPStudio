import SwiftUI

/// A mounted scene owns its resolved request until the scene itself disappears.
/// AppState can finish Close before SwiftUI finishes removing that scene's tree.
struct PlayerSceneSessionState {
    let requestID: UUID
    private(set) var retainedSession: PlayerSessionRequest?

    init(requestID: UUID, activeSession: PlayerSessionRequest?) {
        self.requestID = requestID
        retain(activeSession)
    }

    mutating func retain(_ session: PlayerSessionRequest?) {
        if let session = matching(session) { retainedSession = session }
    }

    func resolve(activeSession: PlayerSessionRequest?) -> PlayerSessionRequest? {
        matching(activeSession) ?? retainedSession
    }

    private func matching(_ session: PlayerSessionRequest?) -> PlayerSessionRequest? {
        guard let session, session.id == requestID, !session.isTransportRedactedRestoration else { return nil }
        return session
    }
}

/// A stale window must not interrupt a newer live session, or strand the user without a browser.
enum RestoredPlayerRecoveryPolicy {
    @MainActor
    static func recover(hasActiveSession: Bool, isClosingSession: Bool = false,
                        restoreBrowser: () -> Void, closeStaleWindow: () -> Void) {
        guard !isClosingSession else { return }
        if !hasActiveSession { restoreBrowser() }
        closeStaleWindow()
    }
}

struct RestoredPlayerUnavailableView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var recoveryTask: Task<Void, Never>?
    let request: PlayerSessionRequest?

    var body: some View {
        ContentUnavailableView {
            Label("Resume from your library", systemImage: "play.rectangle")
        } description: {
            Text("This playback session has ended. Return to your library and open the title again.")
        } actions: {
            Button("Return to Library") { recover() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.cancelAction)
                .disabled(recoveryTask != nil)
        }
        .opacity(appState.isPlayerSessionClosing(request?.id) ? 0 : 1)
        .allowsHitTesting(!appState.isPlayerSessionClosing(request?.id))
        .task(id: appState.isPlayerSessionClosing(request?.id)) {
            guard !appState.isPlayerSessionClosing(request?.id) else { return }
            let delay = QARuntimeOptions.restorationRecoveryDelaySeconds ?? 0.6
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            recover()
        }
        .onDisappear { recoveryTask?.cancel(); recoveryTask = nil }
    }

    private func recover() {
        guard recoveryTask == nil else { return }
        guard !appState.isPlayerSessionClosing(request?.id) else { return }
        recoveryTask = Task { @MainActor in
            RestoredPlayerRecoveryPolicy.recover(
                hasActiveSession: appState.activePlayerSession != nil,
                isClosingSession: appState.isPlayerSessionClosing(request?.id),
                restoreBrowser: {
                    appState.clearMainWindowSuppressionForPlayer()
                    if appState.visibleMainWindowIDs.isEmpty { openWindow(id: "main") }
                },
                closeStaleWindow: {} // Close after the browser's scene request has settled.
            )
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            if let request { dismissWindow(id: "player", value: request) }
            else { dismissWindow() }
        }
    }
}

#if DEBUG
/// Exercises a real value-backed stale scene without saving transport credentials or mutating a session.
struct RestoredPlayerRecoveryQALauncher: View {
    @Environment(\.openWindow) private var openWindow
    @State private var didOpen = false

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .task {
                guard QARuntimeOptions.isEnabled, QARuntimeOptions.stalePlayerWindow, !didOpen else { return }
                didOpen = true
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                let data = Data("{\"id\":\"B27F731D-664E-443B-B578-56F761D28205\"}".utf8)
                guard let request = try? JSONDecoder().decode(PlayerSessionRequest.self, from: data) else { return }
                openWindow(id: "player", value: request)
            }
    }
}
#endif
