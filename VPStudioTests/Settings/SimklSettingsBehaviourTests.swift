import SwiftUI
import Testing
@testable import VPStudio

/// Simkl is cleanup-only: the page explains sync isn't available and lets a
/// saved sign-in from an earlier version be removed. It must never offer a
/// way to connect or type credentials.
@MainActor
@Suite("Simkl settings behaviour", .serialized)
struct SimklSettingsBehaviourTests {
    private func shown(savedAuthorization: Bool) -> [String] {
        SwiftUIViewDiagnosticHost.accessibleText(
            NavigationStack {
                SimklSettingsView(initialHasSavedAuthorization: savedAuthorization, disablesAutomaticTasks: true)
            }
            .environment(AppState(testHooks: .init()))
        )
    }

    @Test func withASavedSignInThePageOffersOnlyRemovingIt() {
        let text = shown(savedAuthorization: true)
        #expect(text.contains { $0.contains("Sync Isn’t Available") }, "\(text)")
        #expect(text.contains { $0.contains("Saved Authorization") }, "\(text)")
        #expect(text.contains { $0.hasPrefix("Disconnect") }, "\(text)")
    }

    @Test func withoutASavedSignInThereIsNothingToDisconnect() {
        let text = shown(savedAuthorization: false)
        #expect(text.contains { $0.contains("Sync Isn’t Available") }, "\(text)")
        #expect(!text.contains { $0.hasPrefix("Disconnect") }, "\(text)")
    }

    @Test func noConnectOrCredentialEntryIsOffered() {
        for saved in [true, false] {
            let text = shown(savedAuthorization: saved).map { $0.lowercased() }
            for forbidden in ["connect simkl", "sign in", "authorize", "client id", "client secret", "pin"] {
                #expect(!text.contains { $0.contains(forbidden) && !$0.contains("disconnect") }, "\(forbidden) in \(text)")
            }
        }
    }
}
