import SwiftUI
import UIKit
import Testing
@testable import VPStudio

#if os(visionOS)
/// Saved API keys and tokens load into secure fields: the page works with
/// them, but they are never shown or read aloud as text. These host the real
/// settings pages and read what VoiceOver gets (labels and values).
@MainActor
@Suite("Saved keys are never shown as text", .serialized)
struct SettingsSecretDisplayTests {
    actor UnreadableSecretStore: SecretStore {
        struct Unreadable: Error {}
        var values: [String: String] = [:]
        var refusesReads = false
        func refuseReads() { refusesReads = true }
        func setSecret(_ value: String, for key: String) async throws { values[key] = value }
        func getSecret(for key: String) async throws -> String? {
            if refusesReads { throw Unreadable() }
            return values[key]
        }
        func deleteSecret(for key: String) async throws { values[key] = nil }
        func deleteAllSecrets() async throws { values.removeAll() }
    }

    private func makeState(secretStore: any SecretStore = TestSecretStore()) async throws -> AppState {
        let database = try DatabaseManager(inMemoryNamed: "secret-display-\(UUID().uuidString)")
        try await database.migrate()
        return AppState(database: database, secretStore: secretStore)
    }

    /// Hosts `page` and waits until `ready` holds for what VoiceOver reads
    /// (polling, not a fixed sleep). Callers close the host with `defer`.
    private func open<Content: View>(_ state: AppState, expanding labels: [String] = [],
                                     ready: @escaping ([String]) -> Bool = { !$0.isEmpty },
                                     _ page: () -> Content) async throws -> SwiftUIViewDiagnosticHost.LiveHost {
        let content = page()
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { content }.environment(state), height: 2_400)
        for label in labels {
            try await waitUntil("\(label) to appear: \(host.accessibleText())") {
                host.accessibleText().contains { $0.hasPrefix(label) }
            }
            #expect(host.activate(label), "\(label) not found in \(host.accessibleText())")
        }
        try await waitUntil("the page to load: \(host.accessibleText())") { ready(host.accessibleText()) }
        return host
    }

    /// Polls `condition` every 50 ms for up to `timeout`; records an issue if it never holds.
    private func waitUntil(_ what: @autoclosure () -> String, timeout: Duration = .seconds(5),
                           _ condition: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while try await !condition() {
            guard ContinuousClock.now < deadline else { Issue.record("timed out waiting for \(what())"); return }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// A filled secure field with no name reads as bullets only: VoiceOver
    /// can't say which key it is.
    private func unnamedSecureFields(in text: [String]) -> Int {
        text.filter { !$0.isEmpty && $0.allSatisfy { $0 == "•" } }.count
    }

    /// A filled secure field with a name reads "Name: •••".
    private func namedSecureField(_ name: String, in text: [String]) -> Bool {
        text.contains { line in
            guard line.hasPrefix("\(name): ") else { return false }
            let value = line.dropFirst(name.count + 2)
            return !value.isEmpty && value.allSatisfy { $0 == "•" }
        }
    }

    /// Reads a saved value into a plain local, so a failed expectation prints
    /// the value rather than the whole app state.
    private func saved(_ key: String, in state: AppState) async throws -> String? {
        let settings = state.settingsManager
        return try await settings.getString(key: key)
    }

    private func expectNotShown(_ secrets: [String], in text: [String]) {
        for secret in secrets {
            #expect(!text.contains { $0.contains(secret) }, "\(secret) is readable in \(text)")
        }
    }

    // MARK: - Metadata

    @Test func savedMetadataKeysLoadAsSavedButAreNeverReadable() async throws {
        let omdb = "omdb-shown-check-7f3a91"
        let tmdb = "tmdb-shown-check-91c2d4"
        let state = try await makeState()
        try await state.settingsManager.setString(key: SettingsKeys.omdbApiKey, value: omdb)
        try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: tmdb)
        let host = try await open(state,
                                  ready: { $0.contains("OMDb Plan: Free, saved") && $0.contains("TMDB images: Standard, saved") }) {
            MetadataSettingsView()
        }
        defer { host.close() }
        let text = host.accessibleText()
        // Both keys loaded: each provider reports its saved plan, and TMDB is
        // never presented as legacy or a fallback.
        #expect(text.contains("OMDb Plan: Free, saved"), "\(text)")
        #expect(text.contains("TMDB images: Standard, saved"), "\(text)")
        #expect(!text.contains { $0.localizedCaseInsensitiveContains("legacy") }, "\(text)")
        #expect(text.contains { $0.contains("OMDb (optional)") }, "\(text)")
        // Each filled key says which key it is, and still reads as bullets.
        #expect(namedSecureField("OMDb API key", in: text), "\(text)")
        #expect(namedSecureField("TMDB API key or read token", in: text), "\(text)")
        #expect(unnamedSecureFields(in: text) == 0, "a filled key has no name: \(text)")
        expectNotShown([omdb, tmdb], in: text)
    }

    @Test func withoutKeysTheMetadataPageAsksForOne() async throws {
        let state = try await makeState()
        let host = try await open(state, ready: { $0.contains("Add an API key to continue") }) { MetadataSettingsView() }
        defer { host.close() }
        let text = host.accessibleText()
        #expect(text.contains("Add an API key to continue"), "\(text)")
        // TMDB is the key to add; nothing recommends leaving it out.
        #expect(!text.contains { $0.contains("Not configured (recommended)") }, "\(text)")
        #expect(text.contains { $0.contains("Add a TMDB key") }, "\(text)")
        #expect(!text.contains { $0.hasSuffix(", saved") }, "\(text)")
    }

    @Test func anEditedKeyIsUnsavedUntilSavedAndABlankedKeyIsRemoved() async throws {
        let state = try await makeState()
        try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "tmdb-old-key")
        final class Count: @unchecked Sendable { var value = 0 }
        let posted = Count()
        let observer = NotificationCenter.default.addObserver(forName: .metadataApiKeyDidChange, object: nil, queue: .main) { _ in
            posted.value += 1
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let host = try await open(state, ready: { $0.contains("Unsaved changes") }) {
            MetadataSettingsView(initialOMDbApiKey: "omdb-new-key", initialTMDbApiKey: "",
                                 initialBaselineOMDbApiKey: "", initialBaselineTMDbApiKey: "tmdb-old-key",
                                 disablesAutomaticTasks: true)
        }
        defer { host.close() }
        #expect(host.accessibleText().contains("Unsaved changes"), "\(host.accessibleText())")
        #expect(host.activate("Save changes"), "\(host.accessibleText())")
        try await waitUntil("the save") {
            try await saved(SettingsKeys.omdbApiKey, in: state) == "omdb-new-key" && posted.value >= 1
        }
        let omdb = try await saved(SettingsKeys.omdbApiKey, in: state)
        let tmdb = try await saved(SettingsKeys.tmdbApiKey, in: state)
        #expect(omdb == "omdb-new-key")
        #expect(tmdb == nil)
        #expect(posted.value >= 1, "other screens were not told the keys changed")
        expectNotShown(["omdb-new-key", "tmdb-old-key"], in: host.accessibleText())
    }

    // MARK: - Subtitles

    @Test func savedOpenSubtitlesKeyIsNeverReadable() async throws {
        let key = "opensubs-shown-check-55e1"
        let state = try await makeState()
        try await state.settingsManager.setString(key: SettingsKeys.openSubtitlesApiKey, value: key)
        let host = try await open(state, ready: { $0.contains { $0.hasPrefix("OpenSubtitles API key") } }) {
            SubtitleSettingsView()
        }
        defer { host.close() }
        let text = host.accessibleText()
        #expect(text.contains { $0.hasPrefix("OpenSubtitles API key") }, "\(text)")
        #expect(!text.contains { $0.contains("Couldn't read the saved API key") }, "\(text)")
        expectNotShown([key], in: text)
    }

    @Test func anUnreadableOpenSubtitlesKeyIsReportedAndLeftUntouched() async throws {
        let store = UnreadableSecretStore()
        let state = try await makeState(secretStore: store)
        try await state.settingsManager.setString(key: SettingsKeys.openSubtitlesApiKey, value: "opensubs-kept-key")
        await store.refuseReads()
        let host = try await open(state, ready: { $0.contains { $0.hasPrefix("Reload Saved Key") } }) {
            SubtitleSettingsView()
        }
        defer { host.close() }
        let text = host.accessibleText()
        #expect(text.contains { $0.contains("Couldn't read the saved API key. It has not been changed.") }, "\(text)")
        #expect(text.contains { $0.hasPrefix("Reload Saved Key") }, "\(text)")
        // Leaving the page must not write the blank field over the saved key. (A fixed wait:
        // this checks that a write never happens, so there is nothing to poll for.)
        host.close()
        try await Task.sleep(for: .milliseconds(600))
        let kept = await store.values[SecretKey.setting(SettingsKeys.openSubtitlesApiKey)]
        #expect(kept == "opensubs-kept-key")
    }

    // MARK: - Debrid, Trakt, Simkl

    @Test func savedDebridTokenIsNeverReadable() async throws {
        let token = "debrid-shown-check-c0ffee"
        let store = TestSecretStore()
        let state = try await makeState(secretStore: store)
        let config = DebridConfig(id: "qa-secret-debrid", serviceType: .realDebrid, apiTokenRef: "")
        try await store.setSecret(token, for: config.secretKey)
        try await state.database.saveDebridConfig(config)
        let host = try await open(state, ready: { $0.contains { $0.contains(DebridServiceType.realDebrid.displayName) } }) {
            DebridSettingsView()
        }
        defer { host.close() }
        let text = host.accessibleText()
        #expect(text.contains { $0.contains(DebridServiceType.realDebrid.displayName) }, "\(text)")
        expectNotShown([token], in: text)
    }

    /// The key typed into Add Service is a secure field: it reads as bullets
    /// under the field's name, never as text.
    @Test func aKeyTypedIntoAddServiceReadsOnlyAsBullets() async throws {
        let typed = "debrid-typed-check-9a7b3c"
        let state = try await makeState()
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            DebridSettingsView(initialShowingAddSheet: true, initialNewServiceType: .realDebrid,
                               initialNewApiKey: typed, disablesAutomaticTasks: true)
        }.environment(state), height: 2_400)
        defer { host.close() }
        let name = "\(DebridServiceType.realDebrid.displayName) API key"
        try await waitUntil("the Add Service sheet: \(host.presentedText())") {
            host.presentedText().contains { $0.hasPrefix(name) }
        }
        let sheet = host.presentedText()
        #expect(namedSecureField(name, in: sheet), "\(sheet)")
        #expect(unnamedSecureFields(in: sheet) == 0, "the typed key has no name: \(sheet)")
        expectNotShown([typed], in: sheet + host.accessibleText())
    }

    @Test func traktClientSecretIsNeverReadable() async throws {
        let secret = "trakt-secret-shown-check-42"
        let state = try await makeState()
        let host = try await open(state, ready: { $0.contains { $0.hasPrefix("Trakt client secret") } }) {
            TraktSettingsView(initialShowAdvanced: true, initialClientId: "trakt-client-id-visible",
                              initialClientSecret: secret, disablesAutomaticReload: true)
        }
        defer { host.close() }
        let text = host.accessibleText()
        #expect(namedSecureField("Trakt client secret", in: text), "\(text)")
        #expect(unnamedSecureFields(in: text) == 0, "the filled secret has no name: \(text)")
        #expect(text.contains("Trakt client ID: trakt-client-id-visible"), "the client ID has no name: \(text)")
        expectNotShown([secret], in: text)
    }

    @Test func theTraktDeviceCodeCanBeCopied() async throws {
        let state = try await makeState()
        let host = try await open(state, ready: { $0.contains { $0.hasPrefix("Copy Trakt device code") } }) {
            TraktSettingsView(initialIsAuthenticating: true, initialDeviceUserCode: "QA7-CODE-42",
                              initialDeviceVerificationURL: "https://trakt.tv/activate", disablesAutomaticReload: true)
        }
        defer { host.close() }
        // The pasteboard is the simulator's, shared with everything else: put back what was there.
        let previous = UIPasteboard.general.items
        defer { UIPasteboard.general.items = previous }
        UIPasteboard.general.string = ""
        #expect(host.activate("Copy Trakt device code"), "\(host.accessibleText())")
        try await waitUntil("the copy") { UIPasteboard.general.string == "QA7-CODE-42" }
        #expect(UIPasteboard.general.string == "QA7-CODE-42")
    }

    /// U66: the code a viewer has to type elsewhere stood at one size whatever the text size was.
    @Test func theTraktDeviceCodeGrowsWithTheText() async throws {
        let state = try await makeState()
        func height(_ size: DynamicTypeSize) async throws -> CGFloat {
            let host = try await open(state, ready: { $0.contains { $0.contains("QA7-CODE-42") } }) {
                TraktSettingsView(initialIsAuthenticating: true, initialDeviceUserCode: "QA7-CODE-42",
                                  initialDeviceVerificationURL: "https://trakt.tv/activate", disablesAutomaticReload: true)
                    .environment(\.dynamicTypeSize, size)
            }
            defer { host.close() }
            let code = SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                "\($0.accessibilityLabel ?? "") \($0.accessibilityValue ?? "")".contains("QA7-CODE-42")
            }
            return try #require(code, "\(host.accessibleText())").accessibilityFrame.height
        }
        let standard = try await height(.large), largest = try await height(.accessibility5)
        print("U66_TRAKT_CODE standard=\(standard) largest=\(largest)")
        #expect(standard > 0 && largest > standard * 1.4, "\(standard) to \(largest)")
    }

    @Test func disconnectingTraktAsksFirstThenRemovesTheSavedSignIn() async throws {
        let state = try await makeState()
        try await state.settingsManager.setTraktTokenPair(accessToken: "trakt-access-fixture",
                                                          refreshToken: "trakt-refresh-fixture")
        func savedPair() async throws -> TraktTokenPair? {
            let settings = state.settingsManager
            return try await settings.getTraktTokenPair()
        }
        let host = try await open(state, ready: { $0.contains { $0.hasPrefix("Disconnect") } }) {
            TraktSettingsView(initialIsConnected: true, disablesAutomaticReload: true)
        }
        defer { host.close() }
        expectNotShown(["trakt-access-fixture", "trakt-refresh-fixture"], in: host.accessibleText())
        #expect(host.activate("Disconnect"), "\(host.accessibleText())")
        try await waitUntil("the confirmation") { host.presentedText().contains { $0.contains("Disconnect Trakt?") } }
        #expect(host.presentedText().contains { $0.contains("Disconnect Trakt?") }, "\(host.presentedText())")
        let beforeConfirming = try await savedPair()
        #expect(beforeConfirming?.accessToken == "trakt-access-fixture", "the sign-in was removed before confirming")
        var confirmed = false
        for _ in 0..<20 where !confirmed {
            try await Task.sleep(for: .milliseconds(150))
            confirmed = host.activatePresented("Disconnect")
        }
        #expect(confirmed, "\(host.presentedText())")
        var after = try await savedPair()
        for _ in 0..<20 where after?.isConnected != false {
            try await Task.sleep(for: .milliseconds(150))
            after = try await savedPair()
        }
        #expect(after?.accessToken == nil && after?.refreshToken == nil, "\(String(describing: after))")
    }

    @Test func disconnectingSimklRemovesEverySavedValue() async throws {
        let state = try await makeState()
        for key in [SettingsKeys.simklClientId, SettingsKeys.simklAccessToken, SettingsKeys.simklRefreshToken] {
            try await state.settingsManager.setString(key: key, value: "simkl-saved-\(key)")
        }
        let host = try await open(state, ready: { $0.contains { $0.hasPrefix("Disconnect") } }) {
            SimklSettingsView(initialHasSavedAuthorization: true, disablesAutomaticTasks: true)
        }
        defer { host.close() }
        expectNotShown(["simkl-saved-"], in: host.accessibleText())
        #expect(host.activate("Disconnect"), "\(host.accessibleText())")
        var confirmed = false
        for _ in 0..<20 where !confirmed {
            try await Task.sleep(for: .milliseconds(150))
            confirmed = host.activatePresented("Disconnect")
        }
        #expect(confirmed, "\(host.presentedText())")
        let keys = [SettingsKeys.simklClientId, SettingsKeys.simklAccessToken, SettingsKeys.simklRefreshToken]
        var remaining: [String] = keys
        for _ in 0..<20 where !remaining.isEmpty {
            try await Task.sleep(for: .milliseconds(150))
            var still: [String] = []
            for key in keys where try await saved(key, in: state) != nil { still.append(key) }
            remaining = still
        }
        #expect(remaining.isEmpty, "still saved: \(remaining); dialog: \(host.presentedText())")
    }
}
#endif
