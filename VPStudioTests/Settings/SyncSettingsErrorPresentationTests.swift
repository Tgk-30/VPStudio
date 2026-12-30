import Foundation
import Testing
@testable import VPStudio

/// Trakt/Simkl save and sync errors are shown on screen, so they must never
/// show a credential the error happened to carry.
@Suite("Sync settings error presentation")
struct SyncSettingsErrorPresentationTests {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    @Test func secretsInAnErrorAreRedactedBeforeTheyAreShown() {
        let error = Failure(errorDescription:
            "Request failed: https://api.trakt.tv/oauth/token?client_id=abc123id&client_secret=topsecret99&code=XYZ")
        let shown = SyncSettingsErrorPresentationPolicy.displayMessage(for: error)
        #expect(!shown.contains("topsecret99"), "\(shown)")
        #expect(!shown.contains("XYZ"), "\(shown)")
        #expect(shown.contains("Request failed"), "the readable part of the message stays")
    }

    @Test func plainMessagesPassThroughUnchanged() {
        let shown = SyncSettingsErrorPresentationPolicy.displayMessage(for: Failure(errorDescription: "The database is locked."))
        #expect(shown == "The database is locked.")
    }
}
