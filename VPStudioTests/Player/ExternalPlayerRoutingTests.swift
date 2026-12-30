import Foundation
import Testing
@testable import VPStudio

@Suite("External Player Routing")
struct ExternalPlayerRoutingTests {
    struct PresetCase: Sendable {
        let app: ExternalPlayerApp
        let expectedPrefix: String
    }

    private let streamURL = URL(string: "https://cdn.example.com/video.m3u8?token=abc&lang=en")!

    private static let presetCases: [PresetCase] = [
        PresetCase(app: .infuse, expectedPrefix: "infuse://x-callback-url/play?url="),
        PresetCase(app: .skybox, expectedPrefix: "skybox://open?url="),
        PresetCase(app: .moonPlayer, expectedPrefix: "moonplayer://open?url="),
        PresetCase(app: .vlc, expectedPrefix: "vlc-x-callback://x-callback-url/stream?url="),
    ]

    @Test
    func appParsingDefaultsToBuiltInForUnknownValues() {
        #expect(ExternalPlayerApp.fromStoredValue(nil) == .builtIn)
        #expect(ExternalPlayerApp.fromStoredValue("  ") == .builtIn)
        #expect(ExternalPlayerApp.fromStoredValue("unknown") == .builtIn)
        #expect(ExternalPlayerApp.fromStoredValue("VLC") == .vlc)
    }

    @Test
    func appLabelsAndSummariesAreStableForSettingsUI() {
        let expectedNames: [ExternalPlayerApp: String] = [
            .builtIn: "Built-In Player",
            .infuse: "Infuse",
            .skybox: "Skybox",
            .moonPlayer: "MoonPlayer",
            .vlc: "VLC",
            .custom: "Custom URL Scheme",
        ]

        for app in ExternalPlayerApp.allCases {
            #expect(app.id == app.rawValue)
            #expect(app.displayName == expectedNames[app])
            #expect(app.summary.isEmpty == false)
        }
    }

    @Test
    func builtInPlayerDoesNotGenerateLaunchURL() {
        let url = ExternalPlayerRouting.launchURL(for: streamURL, app: .builtIn)
        #expect(url == nil)
    }

    @Test(arguments: presetCases)
    func presetAppsGenerateExpectedLaunchURLs(data: PresetCase) {
        let url = launchURLAllowingResolvedHost(for: streamURL, app: data.app)

        let expected = data.expectedPrefix + encoded(streamURL.absoluteString)
        #expect(url?.absoluteString == expected)
    }

    @Test
    func customTemplateReplacesEncodedPlaceholder() {
        let template = "myplayer://open?source={url}"
        let url = launchURLAllowingResolvedHost(for: streamURL, app: .custom, customURLTemplate: template)
        let expected = "myplayer://open?source=\(encoded(streamURL.absoluteString))"
        #expect(url?.absoluteString == expected)
    }

    @Test
    func customTemplateReplacesRawPlaceholder() {
        let sourceURL = URL(string: "https://cdn.example.com/video.m3u8?token=abc")!
        let template = "myplayer://open?source={raw_url}"
        let url = launchURLAllowingResolvedHost(for: sourceURL, app: .custom, customURLTemplate: template)
        let expected = "myplayer://open?source=\(encoded(sourceURL.absoluteString))"
        #expect(url?.absoluteString == expected)
    }

    @Test
    func customTemplateWithoutPlaceholderAppendsEncodedStreamURL() {
        let template = "myplayer://open?source="
        let url = launchURLAllowingResolvedHost(for: streamURL, app: .custom, customURLTemplate: template)
        let expected = "myplayer://open?source=\(encoded(streamURL.absoluteString))"
        #expect(url?.absoluteString == expected)
    }

    @Test
    func customTemplateWithoutPlaceholderAddsURLQueryItem() {
        let template = "myplayer://open?mode=stream"
        let url = launchURLAllowingResolvedHost(for: streamURL, app: .custom, customURLTemplate: template)

        let components = URLComponents(url: try! #require(url), resolvingAgainstBaseURL: false)
        #expect(components?.scheme == "myplayer")
        #expect(components?.host == "open")
        #expect(components?.queryItems?.contains(URLQueryItem(name: "mode", value: "stream")) == true)
        #expect(components?.queryItems?.contains(URLQueryItem(name: "url", value: streamURL.absoluteString)) == true)
    }

    @Test
    func launchURLRejectsUnsafeStreamURLsBeforeEncodingForExternalApps() {
        let privateURL = URL(string: "http://127.0.0.1:8096/movie.mkv")!
        let credentialURL = URL(string: "https://user:password@cdn.example.com/movie.mkv")!

        #expect(ExternalPlayerRouting.launchURL(for: privateURL, app: .vlc) == nil)
        #expect(ExternalPlayerRouting.launchURL(for: credentialURL, app: .vlc) == nil)
        #expect(
            launchURLAllowingResolvedHost(
                for: streamURL,
                app: .custom,
                customURLTemplate: "myplayer://open?source={url}"
            ) != nil
        )
    }

    @Test
    func launchURLRejectsStreamURLsThatFailResolvedDestinationPolicy() {
        let publicLookingRebindURL = URL(string: "https://public-looking.example/video.mkv")!
        let fileURL = URL(fileURLWithPath: "/Users/test/Downloads/movie.mkv")

        #expect(ExternalPlayerRouting.launchURL(
            for: publicLookingRebindURL,
            preference: ExternalPlayerPreference(app: .vlc),
            destinationPolicy: { _ in false }
        ) == nil)
        #expect(ExternalPlayerRouting.launchURL(
            for: fileURL,
            preference: ExternalPlayerPreference(app: .vlc),
            destinationPolicy: { _ in true }
        ) == nil)
    }

    @Test
    func customTemplateRequiresNonEmptyValue() {
        let nilTemplate = ExternalPlayerRouting.launchURL(for: streamURL, app: .custom, customURLTemplate: nil)
        let emptyTemplate = ExternalPlayerRouting.launchURL(for: streamURL, app: .custom, customURLTemplate: "   ")
        #expect(nilTemplate == nil)
        #expect(emptyTemplate == nil)
        #expect(ExternalPlayerRouting.validationResult(forCustomTemplate: nil) == .empty)
        #expect(ExternalPlayerRouting.validationResult(forCustomTemplate: " \n\t ") == .empty)
    }

    @Test
    func customTemplateRejectsUnsupportedPlaceholders() {
        let url = ExternalPlayerRouting.launchURL(
            for: streamURL,
            app: .custom,
            customURLTemplate: "myplayer://open?source={token}"
        )
        #expect(url == nil)
        #expect(
            ExternalPlayerRouting.validationResult(forCustomTemplate: "myplayer://open?source={token}")
                == .invalid("Unsupported placeholder {token}. Use {url}.")
        )
    }

    @Test
    func customTemplateReportsAllUnsupportedPlaceholders() {
        #expect(
            ExternalPlayerRouting.validationResult(forCustomTemplate: "myplayer://open?source={token}&name={name}")
            == .invalid("Unsupported placeholder {token}, {name}. Use {url}.")
        )
    }

    @Test
    func customTemplateRequiresAScheme() {
        let url = ExternalPlayerRouting.launchURL(
            for: streamURL,
            app: .custom,
            customURLTemplate: "open?source={url}"
        )
        #expect(url == nil)
        #expect(
            ExternalPlayerRouting.validationResult(forCustomTemplate: "open?source={url}")
                == .invalid("Template must start with a URL scheme such as player://")
        )
    }

    @Test
    func customTemplateRejectsWebFileAndScriptSchemes() {
        for scheme in ["http", "https", "file", "data", "javascript", "about"] {
            #expect(
                ExternalPlayerRouting.validationResult(forCustomTemplate: "\(scheme)://open?source={url}")
                    == .invalid("Template must use an app URL scheme, not \(scheme)://")
            )
            #expect(
                launchURLAllowingResolvedHost(
                    for: streamURL,
                    app: .custom,
                    customURLTemplate: "\(scheme)://open?source={url}"
                ) == nil
            )
        }
    }

    @Test
    func preferenceInitializerNormalizesTemplatesAndUsageFlag() {
        let builtIn = ExternalPlayerPreference(app: .builtIn, customURLTemplate: " player://open?url={raw_url} ")
        let custom = ExternalPlayerPreference(storedApp: " custom ", customURLTemplate: " player://open?url={raw_url} ")

        #expect(builtIn.usesExternalPlayer == false)
        #expect(builtIn.customURLTemplate == "player://open?url={url}")
        #expect(custom.app == .custom)
        #expect(custom.usesExternalPlayer)
        #expect(custom.customURLTemplate == "player://open?url={url}")
    }

    @Test
    func settingsLoaderReadsExternalPlayerValues() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let database = try DatabaseManager(inMemoryNamed: "external-player-settings-\(UUID().uuidString)")
        try await database.migrate()

        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        try await settings.setString(key: SettingsKeys.externalPlayerApp, value: ExternalPlayerApp.vlc.rawValue)
        try await settings.setString(
            key: SettingsKeys.externalPlayerURLTemplate,
            value: " custom://play?url={raw_url} "
        )

        let preference = await ExternalPlayerSettings.loadPreference(from: settings)
        #expect(preference.app == .vlc)
        #expect(preference.customURLTemplate == "custom://play?url={url}")
    }

    @Test
    func settingsLoaderDefaultsToBuiltInWhenValuesAreMissing() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let database = try DatabaseManager(inMemoryNamed: "external-player-empty-settings-\(UUID().uuidString)")
        try await database.migrate()

        let settings = SettingsManager(database: database, secretStore: TestSecretStore())

        let preference = await ExternalPlayerSettings.loadPreference(from: settings)
        #expect(preference.app == .builtIn)
        #expect(preference.customURLTemplate == nil)
        #expect(preference.usesExternalPlayer == false)
    }

    private func encoded(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private func launchURLAllowingResolvedHost(
        for streamURL: URL,
        app: ExternalPlayerApp,
        customURLTemplate: String? = nil
    ) -> URL? {
        ExternalPlayerRouting.launchURL(
            for: streamURL,
            preference: ExternalPlayerPreference(app: app, customURLTemplate: customURLTemplate),
            destinationPolicy: { _ in true }
        )
    }
}
