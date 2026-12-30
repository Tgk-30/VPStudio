import SwiftUI
import Testing
#if os(visionOS)
import UIKit
#endif
@testable import VPStudio

@MainActor @Suite("Finding playback preferences")
struct PlaybackSettingsRouteTests {
    @Test func settingsAndQuickJumpAgreeOnThePageForRealControlNames() {
        let cases: [(PlaybackSettingsRoute, [String])] = [
            (.page(.watching), ["AVPlayer", "ksplayer", "Apple Theater", "expand", "auto play next", "Auto-Play Next Episode",
                                "default speed", "default playback speed", "Show Subtitles", "Remember Choices", "start subtitles off"]),
            (.controls, ["dock position", "Player Controls", "seek", "double tap", "auto hide"]),
            (.page(.streams), ["instant streams", "Data Saver", "maximum file size", "preferred quality", "4K", "source filters",
                               "Hide Confirmed Downloads", "Instant Streams Only", "cached only", "ready only", "Show cached streams only"]),
            (.page(.picture), ["Spatial Audio", "Atmos", "Preferred HDR", "Default Volume", "Use Last Volume",
                               "Prefer Surround Sound Sources", "Prefer files tagged DV",
                               "Prefer Dolby Atmos, Dolby TrueHD and DTS-HD", "Dolby Vision", "HDR10 / HDR10+", "VPStudio Player Hardware Decoding", "Deinterlacing",
                               "Match Display to Film (Trial)"]),
            (.page(.more), ["external player", "guest mode", "diagnostics", "player app", "custom url template", "Skybox", "MoonPlayer", "Apps & Privacy"])
        ]
        for (route, queries) in cases {
            for query in queries {
                #expect(PlaybackSettingsRoute.match(query) == route, "\(query)")
                let settings = SettingsNavigationCatalog.groups(matching: query).flatMap(\.destinations)
                #expect(settings.filter { $0 == .player }.count == 1, "\(query)")
                let rows = QuickJump.results(query, preferences: .init(), canSaveTheme: false)
                #expect(rows.first == .catalog(query))
                if route == .page(.watching) {
                    #expect(rows.filter { $0 == .setting(.player) }.count == 1, "\(query)")
                } else {
                    #expect(rows.dropFirst().first == .playback(route), "\(query)")
                    #expect(!rows.contains(.setting(.player)))
                }
            }
        }
    }

    @Test func playbackResultsCannotDisplaceExistingTabOrHelpCommands() {
        for (query, primary) in [("Downloads", QuickJump.tab(.downloads)), ("Keyboard Shortcuts", .shortcuts),
                                 ("Navigation Tour", .tour), ("Environments", .tab(.environments))] {
            let rows = QuickJump.results(query, preferences: .init(), canSaveTheme: false)
            #expect(rows.first == .catalog(query))
            #expect(rows.dropFirst().first == primary, "\(query)")
        }
        #expect(PlaybackSettingsRoute.match("Downloads") == nil)
        #expect(PlaybackSettingsRoute.match("Hide Confirmed Downloads") == .page(.streams))
    }

    @Test func languageResultsReachRealTrackPreferencesInsteadOfPictureOrNavigation() {
        for query in ["audio language", "preferred audio language", "subtitle timing", "subtitle delay", "subtitles"] {
            let matches = SettingsNavigationCatalog.groups(matching: query).flatMap(\.destinations)
            #expect(matches.contains(.subtitles))
            #expect(!matches.contains(.player))
            #expect(PlaybackSettingsRoute.match(query) == nil)
            #expect(QuickJump.results(query, preferences: .init(), canSaveTheme: false).contains(.setting(.subtitles)))
        }
        for query in ["", "player", "settings", "data saver dock", "avplayer nonsense", "reset all data", "   "] {
            #expect(PlaybackSettingsRoute.match(query) == nil)
        }
    }

    @Test func specificSettingSurvivesNavigationButDoesNotChangePlaybackOrOutliveItsOrigin() throws {
        let state = AppState(testHooks: .init())
        state.isBootstrapping = false
        let origin = try #require(QuickJumpOrigin(state))
        var received: [PlaybackSettingsRoute] = []
        let result = QuickJump.results("data saver", preferences: .init(), canSaveTheme: false, experience: .simple)
        let command = try #require(result.dropFirst().first)
        #expect(command == .playback(.page(.streams)))
        let accepted = origin.perform(command, in: state, preferences: .init(), experience: .simple,
                                      openPlayback: { received.append($0) }) { _, _ in Issue.record("Lost the page") }
        #expect(accepted)
        #expect(received == [.page(.streams)])
        var path = NavigationPath()
        QuickJumpSettingsTarget.playback(.page(.streams)).push(into: &path)
        var expected = NavigationPath()
        expected.append(PlaybackSettingsRoute.page(.streams))
        #expect(path == expected)
        #expect(state.activePlayerSession == nil)
        state.selectedTab = .library
        let reused = origin.perform(command, in: state, preferences: .init(), openPlayback: { received.append($0) }) {
            _, _ in Issue.record("Stale navigation")
        }
        #expect(!reused)
        #expect(received.count == 1)
    }

    #if os(visionOS)
    @Test func startVolumeLivesWithSoundRatherThanCrowdingWatching() async throws {
        let app = AppState(testHooks: .init())
        app.isBootstrapping = false
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            PlayerSettingsView(disablesAutomaticTasks: true)
        }.environment(app), height: 3_200)
        defer { host.close() }
        let watching = await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains { $0.hasPrefix("Remember Choices") }
        }
        try #require(watching)
        #expect(!host.accessibleText().contains { $0.hasPrefix("Use Last Volume") })
        let opened = host.activate("Picture & Sound")
        try #require(opened)
        let moved = await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains { $0.hasPrefix("Use Last Volume") }
        }
        #expect(moved)
    }

    @Test func instantOnlyControlWritesFromStreamsAndCanBeReversedFromLimits() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let keys = TestSecretStore()
        let settings = SettingsManager(database: database, secretStore: keys)
        let app = AppState(database: database, secretStore: keys, settingsManager: settings)
        app.isBootstrapping = false
        try await settings.setBool(key: SettingsKeys.preferCachedStreams, value: false)
        for editingLimits in [false, true] {
            // A live host: writing a binding taken from a finished ImageRenderer
            // image aborts on visionOS 27 ("no current update to enqueue action to").
            let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
                PlayerSettingsView(initialPreferCached: false, initialInstantStreamsOnly: editingLimits,
                                   disablesAutomaticTasks: true, sourceLimitsOnly: editingLimits, initialPage: .streams)
            }.environment(app), height: 3_200)
            defer { host.close() }
            try? await Task.sleep(for: .milliseconds(500))
            let label = "Instant Streams Only"
            #expect(host.accessibleText().contains("\(label): \(editingLimits ? 1 : 0)"), "\(host.accessibleText())")
            let target = !editingLimits
            #expect(host.activate(label))
            for _ in 0..<100 {
                if try await settings.sourceFilterOptions().instantStreamsOnly == target { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            var expected = SourceFilterOptions.default
            expected.instantStreamsOnly = target
            let saved = try await settings.playerSourcePreferences()
            #expect(saved.filters == expected)
            #expect(!saved.preferCached)
            #expect(app.activePlayerSession == nil)
        }
    }

    @Test func speedButtonsSendExactRatesAtWideAndNarrowWidths() throws {
        for width in [932.0, 324.0] {
            let probe = PreferencesInputProbe()
            let binding = Binding<Float>(get: { 1.25 }, set: { probe.rates.append($0) })
            let renderer = ImageRenderer(content: PlayerStartSpeed(selection: binding)
                .buttonStyle(SpeedInputStyle(probe: probe)).frame(width: width))
            _ = try #require(renderer.uiImage)
            #expect(probe.rates.isEmpty)
            try #require(!probe.buttons.isEmpty)
            for select in probe.buttons { select() }
            probe.buttons.removeAll()
            withExtendedLifetime(renderer) {}
            #expect(Set(probe.rates) == Set(PlayerControlPreferences.playbackSpeeds))
        }
    }

    @Test func openingChoicesInTheWatchingFormReachTheNextSettingsSnapshot() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let keys = TestSecretStore()
        let settings = SettingsManager(database: database, secretStore: keys)
        let app = AppState(database: database, secretStore: keys, settingsManager: settings)
        try await settings.setString(key: SettingsKeys.defaultPlaybackSpeed, value: "1.25")
        app.isBootstrapping = false
        // Live host, controls found by name: index-based probes broke when a control was added
        // above them, and writing an ImageRenderer binding aborts on visionOS 27.
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { PlayerSettingsView(disablesAutomaticTasks: true) }
            .environment(app), height: 4_000)
        defer { host.close() }
        try? await Task.sleep(for: .milliseconds(500))
        #expect(host.activate("Show Subtitles"), "\(host.accessibleText())")
        #expect(host.activate("Remember Choices"), "\(host.accessibleText())")
        for _ in 0..<100 {
            let result = try await settings.playerTrackPreferenceSnapshot(titleKey: nil)
            if result.defaults.subtitlesOff && !result.defaults.rememberChoices { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let fresh = SettingsManager(database: database, secretStore: keys)
        let loaded = try await PlayerSettingsPolicy.loadConfirmedSettings(from: fresh, runtimeDiagnosticsFallback: false,
                                                                          navigationFallback: .bottomTabBar)
        #expect(loaded.settings.startDefaults == PlaybackStartDefaults(speed: 1.25, subtitlesOff: true, rememberChoices: false))
        #expect(loaded.settings.autoPlay && app.activePlayerSession == nil)
    }

    @Test func playbackSettingsAndCompactEntryPoints() async throws {
        guard let root = ProcessInfo.processInfo.environment["VPSTUDIO_PREFERENCES_OUTPUT"] else { return }
        let directory = URL(fileURLWithPath: root)
        let app = AppState(testHooks: .init())
        func capture(_ view: some View, name: String, width: CGFloat = 980, size: DynamicTypeSize = .large) throws -> CGSize {
            let subject = view.toggleStyle(PreferencesTestToggle()).frame(width: width)
                .background(VPColor.abyss)
                .environment(\.colorScheme, .dark).environment(app).environment(\.dynamicTypeSize, size)
            let image = try #require(ImageRenderer(content: subject).uiImage)
            print("PREFERENCES", name, image.size)
            try #require(image.pngData()).write(to: directory.appending(path: "\(name).png"))
            return image.size
        }
        for page in PlaybackSettingsPage.allCases {
            let view = PlayerSettingsView(disablesAutomaticTasks: true, initialPage: page)
            let inner = try #require((view.body as? any PreferencesTestContent)?.preferencesContent)
            let size = try capture(inner, name: page.rawValue)
            #expect(size.width == 980 && size.height > 300)
            if page == .watching { #expect(size.height < 900) }
        }
        let alternate = PlayerSettingsView(initialPlayerPlaybackMode: .ksPlayerDirect, disablesAutomaticTasks: true)
        _ = try capture(PlayerStartSpeed(selection: .constant(1.25)).buttonStyle(.plain).padding(),
                        name: "speed-large", width: 438, size: .accessibility5)
        let narrow = try #require((alternate.body as? any PreferencesTestContent)?.preferencesContent)
        _ = try capture(narrow, name: "direct", width: 420)
        _ = try capture(narrow, name: "direct-large", width: 440, size: .accessibility5)
        let external = PlayerSettingsView(initialExternalPlayerApp: .infuse, disablesAutomaticTasks: true)
        let override = try #require((external.body as? any PreferencesTestContent)?.preferencesContent)
        _ = try capture(override, name: "external")
        let limits = PlayerSettingsView(disablesAutomaticTasks: true, sourceLimitsOnly: true)
        let recovery = try #require((limits.body as? any PreferencesTestContent)?.preferencesContent)
        _ = try capture(recovery, name: "limits")
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        try await settings.setString(key: BrowsingExperienceStore.storageKey, value: "simple")
        await app.browsingExperience.load(settings, client: YAWFStreamClient(settingsManager: settings))
        #expect(app.browsingExperience.source == .local(.simple))
        let strictPage = PreferencesTestPage(subject: PlayerSettingsView(initialInstantStreamsOnly: true,
            disablesAutomaticTasks: true, initialPage: .streams))
        let full = try capture(strictPage.environment(\.browsingExperience, .advanced), name: "instant-advanced", width: 490)
        let simple = try capture(strictPage.environment(\.browsingExperience, .simple), name: "instant-simple", width: 490)
        #expect(simple.height > 300 && simple.height < full.height)
        let edit = PlayerSettingsView(initialInstantStreamsOnly: true, disablesAutomaticTasks: true, sourceLimitsOnly: true)
        let editPage = PreferencesTestPage(subject: edit).environment(\.browsingExperience, .simple)
        _ = try capture(editPage, name: "instant-limits", width: 470, size: .accessibility5)
        _ = try capture(InstantStreamLimitsMessage().padding(), name: "instant-empty", width: 420, size: .accessibility5)
        let retry = try #require(SourceCacheRecoveryPresentation(unconfirmedCount: 2, isSearching: false,
            hasSearchFailure: false, isChecking: false))
        _ = try capture(SourceCacheCheckNotice(presentation: retry, showsDebridSettings: false, onRetry: {}),
                        name: "instant-retry", width: 440, size: .accessibility5)
        let commands = QuickJump.results("dock position", preferences: .init(), canSaveTheme: false)
        _ = try capture(QuickJumpRows(rows: commands, active: commands.first, appearance: .init()) { _ in },
                        name: "controls", width: 470)
        #expect(app.activePlayerSession == nil)
    }
    #endif
}

#if os(visionOS)
// Resolve the form's environment *before* extracting the shell. Otherwise
// both Simple and Advanced silently take the default Advanced branch.
extension PlayerSettingsView: @retroactive DynamicProperty {}
private struct PreferencesTestPage: View {
    var subject: PlayerSettingsView
    var body: some View { (subject.body as? any PreferencesTestContent)?.preferencesContent }
}

@MainActor private final class PreferencesInputProbe {
    var inputs: [Binding<Bool>] = []
    var buttons: [() -> Void] = []
    var rates: [Float] = []
}

private struct SpeedInputStyle: PrimitiveButtonStyle {
    let probe: PreferencesInputProbe
    func makeBody(configuration: Configuration) -> some View {
        probe.buttons.append { configuration.trigger() }
        // A bare Configuration.Label can bypass makeBody in ImageRenderer.
        return configuration.label.padding(1)
    }
}

private struct PreferencesInputStyle: ToggleStyle {
    let probe: PreferencesInputProbe
    func makeBody(configuration: Configuration) -> some View {
        probe.inputs.append(configuration.$isOn)
        return HStack {
            configuration.label
            Spacer()
            Text(configuration.isOn ? "On" : "Off")
        }
    }
}

// A detached ScrollView doesn't draw the whole form, and UISwitch needs a window.
// Render the real shell content and labels, without exercising control input.
@MainActor private protocol PreferencesTestContent { var preferencesContent: AnyView? { get } }
extension SubscriptionView: PreferencesTestContent {
    @MainActor fileprivate var preferencesContent: AnyView? { (content as? any PreferencesTestContent)?.preferencesContent }
}
extension ModifiedContent: PreferencesTestContent {
    fileprivate var preferencesContent: AnyView? { (content as? any PreferencesTestContent)?.preferencesContent }
}
extension VPPageShell: PreferencesTestContent {
    fileprivate var preferencesContent: AnyView? {
        AnyView(VStack(alignment: .leading, spacing: VPSpace.section) {
            VPPageHeading(title: title)
            content()
        }.padding(VPSpace.roomy))
    }
}

private struct PreferencesTestToggle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label.fixedSize(horizontal: false, vertical: true)
            Spacer()
            Text(configuration.isOn ? "On" : "Off").font(.body.weight(.medium))
        }
    }
}
#endif
