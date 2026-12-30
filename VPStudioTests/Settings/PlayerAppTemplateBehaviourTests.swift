import SwiftUI
import Testing
@testable import VPStudio

#if os(visionOS)
/// A custom player app is opened through a URL template the viewer types in.
/// The page checks a saved template and says what is wrong with it before it
/// is ever used, and explains the placeholder when it is valid.
@MainActor
@Suite("Player settings: custom player template", .serialized)
struct PlayerAppTemplateBehaviourTests {
    @Test(arguments: [
        "player://open?url={title}",
        "https://example.com/watch?u={url}",
        "open?url={url}",
        "player://open?url={url}",
    ])
    func aSavedCustomTemplateIsCheckedOnThePage(template: String) async throws {
        let database = try DatabaseManager(inMemoryNamed: "player-template-\(UUID().uuidString)")
        try await database.migrate()
        try await database.setSetting(key: SettingsKeys.externalPlayerApp, value: ExternalPlayerApp.custom.rawValue)
        try await database.setSetting(key: SettingsKeys.externalPlayerURLTemplate, value: template)
        let state = AppState(database: database, secretStore: TestSecretStore())
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { PlayerSettingsView() }.environment(state), height: 4_000)
        defer { host.close() }
        try? await Task.sleep(for: .milliseconds(900))
        #expect(host.activate("Apps & Privacy"), "\(host.accessibleText())")
        try? await Task.sleep(for: .milliseconds(600))
        let text = host.accessibleText()
        // A filled text field reads as its text.
        #expect(text.contains(template), "the saved template isn't in its field: \(text)")
        let expected: String
        switch ExternalPlayerRouting.validationResult(forCustomTemplate: template) {
        case .valid: expected = "Use {url} for the stream URL. VPStudio percent-encodes it before launch."
        case .invalid(let message): expected = message
        case .empty: Issue.record("fixture \(template) is empty"); return
        }
        #expect(text.contains(expected), "\(expected) not shown in \(text)")
        // Loading the page writes nothing back over the saved template.
        let stored = try await database.getSetting(key: SettingsKeys.externalPlayerURLTemplate)
        #expect(stored == template)
    }
}
#endif
