import SwiftUI
import Testing
@testable import VPStudio

/// Player settings show what is saved, write only what the viewer changes,
/// and say so when a save fails.
@MainActor
@Suite("Player settings behaviour", .serialized)
struct PlayerSettingsBehaviourTests {
    private let domain = "player-settings.\(UUID())"
    private var defaults: UserDefaults { UserDefaults(suiteName: domain)! }

    private func page(seed: [String: String] = [:]) async throws
        -> (SwiftUIViewDiagnosticHost.LiveHost, AppState, DatabaseManager) {
        let database = try DatabaseManager(inMemoryNamed: "player-settings-\(UUID().uuidString)")
        try await database.migrate()
        for (key, value) in seed { try await database.setSetting(key: key, value: value) }
        let state = AppState(database: database, secretStore: TestSecretStore())
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { PlayerSettingsView() }.environment(state)
            .defaultAppStorage(defaults), height: 4_000)
        await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains { $0.hasPrefix("Default Speed") }
        }
        return (host, state, database)
    }

    private func open(_ tab: String, in host: SwiftUIViewDiagnosticHost.LiveHost) async {
        let label = tab == "Picture & Sound" ? "Prefer Dolby Atmos, Dolby TrueHD and DTS-HD" : "Enable Runtime Diagnostics"
        #expect(host.activate(tab), "\(host.accessibleText())")
        await SwiftUIViewDiagnosticHost.waitUntil { toggle(host.accessibleText(), label) != nil }
    }

    private func toggle(_ text: [String], _ label: String) -> String? {
        text.first { $0.hasPrefix(label + ":") }
    }

    #if os(visionOS)
    /// The rows of the second card stood closer than those of the first (walk of candidate 97).
    @Test func theSwitchesOfBothPictureCardsStandEquallyFarBelowTheirHeading() async throws {
        defer { defaults.removePersistentDomain(forName: domain) }
        let (host, _, _) = try await page()
        defer { host.close() }
        await open("Picture & Sound", in: host)
        func frame(_ label: String, button: Bool = false) -> CGRect? {
            // "Picture & Sound" is also the tab above.
            SwiftUIViewDiagnosticHost.elements(host.rootView).last {
                ($0.accessibilityLabel ?? "").hasPrefix(label) && (button || !$0.accessibilityTraits.contains(.button))
            }?.accessibilityFrame
        }
        await SwiftUIViewDiagnosticHost.waitUntil { frame("VPStudio Player Hardware Decoding", button: true) != nil }
        let above = try #require(frame("Picture & Sound"))
        let first = try #require(frame("Prefer Dolby Atmos", button: true)).midY - above.midY
        // "VPStudio Player Hardware Decoding" begins with the same words as the heading, and comes after it.
        let heading = try #require(SwiftUIViewDiagnosticHost.elements(host.rootView)
            .first { $0.accessibilityLabel == "VPStudio Player" }?.accessibilityFrame)
        let second = try #require(frame("VPStudio Player Hardware Decoding", button: true)).midY - heading.midY
        print("PICTURE_CARD_ROWS first=\(first) second=\(second)")
        #expect(first > 0 && abs(first - second) < 2, "\(first) and \(second)")
    }

    @Test func pictureShowsTheSavedDeinterlacingChoiceOnlyInVPStudioPlayer() async throws {
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(PlayerDeinterlacingMode.off.rawValue, forKey: PlayerDeinterlacingMode.preferenceKey)
        let (host, _, _) = try await page()
        defer { host.close() }
        #expect(!host.accessibleText().contains { $0.hasPrefix("Deinterlacing") })
        await open("Picture & Sound", in: host)
        // The row sits below the toggle `open` waits for and can mount a
        // moment later (1 fresh run in 10 read the page before it had).
        await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains { $0.hasPrefix("Deinterlacing") } }
        let text = host.accessibleText()
        #expect(text.contains { $0.hasPrefix("VPStudio Player Hardware Decoding") }, "\(text)")
        // The picker reads either as one element ("Deinterlacing: Off") or,
        // before the host has merged it, as its label followed by its value
        // (candidate 52's run read "Deinterlacing", "Off"). Both show the
        // saved choice on the row.
        let merged = text.contains { $0.hasPrefix("Deinterlacing") && $0.contains("Off") }
        let label = text.firstIndex(of: "Deinterlacing")
        let split = label.map { $0 + 1 < text.count && text[$0 + 1] == "Off" } ?? false
        #expect(merged || split, "\(text)")
        #expect(PlayerDeinterlacingMode.saved(in: defaults) == .off)
    }
    #endif

    #if os(visionOS)
    @Test func matchingTheDisplayToTheFilmIsOffUntilItIsChosen() async throws {
        defer { defaults.removePersistentDomain(forName: domain) }
        let label = "Match Display to Film (Trial)"
        let (host, _, _) = try await page()
        defer { host.close() }
        await open("Picture & Sound", in: host)
        await SwiftUIViewDiagnosticHost.waitUntil { toggle(host.accessibleText(), label) != nil }
        #expect(toggle(host.accessibleText(), label) == label + ": 0", "\(host.accessibleText())")
        #expect(defaults.object(forKey: DisplayRateWish.preferenceKey) == nil)
        #expect(host.activate(label))
        await SwiftUIViewDiagnosticHost.waitUntil { toggle(host.accessibleText(), label) == label + ": 1" }
        #expect(defaults.bool(forKey: DisplayRateWish.preferenceKey))
    }
    #endif

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func subtitleStyleOverrideIsOptInAndSurvivesReopening(size: DynamicTypeSize) async throws {
        defer { defaults.removePersistentDomain(forName: domain) }
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let app = AppState(database: database, secretStore: TestSecretStore())
        let label = "Use My Style for ASS and SSA"
        let key = PlayerSubtitleStyleOverride.preferenceKey
        for wasOn in [false, true] {
            let host = SwiftUIViewDiagnosticHost.LiveHost(
                NavigationStack { SubtitleSettingsView() }.environment(app)
                    .environment(\.dynamicTypeSize, size).defaultAppStorage(defaults), height: 3_300)
            defer { host.close() }
            let appeared = await SwiftUIViewDiagnosticHost.waitUntil {
                toggle(host.accessibleText(), label) == label + (wasOn ? ": 1" : ": 0")
            }
            try #require(appeared, "\(host.accessibleText())")
            let text = host.accessibleText()
            let heading = try #require(text.firstIndex(of: "Appearance"))
            let control = try #require(text.firstIndex { $0.hasPrefix(label) })
            let offset = try #require(text.firstIndex(of: "Sync Offset"))
            #expect(heading < control && control < offset)
            try #require(host.activate(label))
            let saved = await SwiftUIViewDiagnosticHost.waitUntil { defaults.bool(forKey: key) != wasOn }
            #expect(saved)
        }
        #expect(SettingsDestination.subtitles.matches("subtitle style"))
    }

    @Test func savedValuesAreShownAndLoadingWritesNothingBack() async throws {
        let (host, _, database) = try await page(seed: [SettingsKeys.preferAtmosAudio: "false"])
        defer { host.close() }
        await open("Picture & Sound", in: host)
        let text = host.accessibleText()
        #expect(toggle(text, "Prefer Dolby Atmos, Dolby TrueHD and DTS-HD") == "Prefer Dolby Atmos, Dolby TrueHD and DTS-HD: 0", "\(text)")
        #expect(try await database.getSetting(key: SettingsKeys.preferAtmosAudio) == "false")
        // Keys the viewer never touched stay unwritten after the page loads.
        #expect(try await database.getSetting(key: SettingsKeys.runtimeDiagnosticsEnabled) == nil)
    }

    @Test func flippingAToggleSavesThatValue() async throws {
        let (host, _, database) = try await page(seed: [SettingsKeys.preferAtmosAudio: "false"])
        defer { host.close() }
        await open("Picture & Sound", in: host)
        #expect(host.activate("Prefer Dolby Atmos, Dolby TrueHD and DTS-HD"))
        let deadline = ContinuousClock.now + .seconds(5)
        while try await database.getSetting(key: SettingsKeys.preferAtmosAudio) == "false", ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        let stored = try await database.getSetting(key: SettingsKeys.preferAtmosAudio)
        #expect(stored == "true" || stored == "1", "stored \(String(describing: stored))")
    }

    @Test func runtimeDiagnosticsTurnOnForTheApp() async throws {
        let (host, state, database) = try await page()
        defer { host.close() }
        await open("Apps & Privacy", in: host)
        guard toggle(host.accessibleText(), "Enable Runtime Diagnostics") != nil else {
            Issue.record("Enable Runtime Diagnostics not found on any tab: \(host.accessibleText())")
            return
        }
        #expect(host.activate("Enable Runtime Diagnostics"))
        await SwiftUIViewDiagnosticHost.waitUntil { state.runtimeDiagnosticsEnabled }
        let deadline = ContinuousClock.now + .seconds(5)
        while try await database.getSetting(key: SettingsKeys.runtimeDiagnosticsEnabled) == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(state.runtimeDiagnosticsEnabled)
        #expect(try await database.getSetting(key: SettingsKeys.runtimeDiagnosticsEnabled) != nil)
    }

    /// VPStudio Player is the only window engine: there is no previous
    /// engine to switch back to.
    @Test func thereIsNoPreviousEngineToggle() async throws {
        let (host, _, _) = try await page()
        defer { host.close() }
        #expect(toggle(host.accessibleText(), "Use VPStudio’s new player engine") == nil, "\(host.accessibleText())")
    }

    @Test func aFailedSaveIsShown() async throws {
        let (host, _, database) = try await page()
        defer { host.close() }
        await open("Picture & Sound", in: host)
        let before = host.accessibleText()
        try await database.writeInTransaction { db in try db.execute(sql: "DROP TABLE app_settings") }
        #expect(host.activate("Prefer Dolby Atmos, Dolby TrueHD and DTS-HD"))
        await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains(AppError.savedDataMessage) }
        let appeared = host.accessibleText().filter { !before.contains($0) }
        #expect(appeared.contains(AppError.savedDataMessage), "\(appeared)")
    }
}

/// Caption size and control customization: what is saved is shown, and the
/// pickers say what they choose.
@MainActor
@Suite("Caption size and control customization", .serialized)
struct CaptionAndCustomizationBehaviourTests {
    @Test func aSavedCaptionSizeIsShownAndNotOverwrittenOnLoad() async throws {
        let database = try DatabaseManager(inMemoryNamed: "caption-size-\(UUID().uuidString)")
        try await database.migrate()
        try await database.setSetting(key: SettingsKeys.subtitleFontSize, value: "36")
        let state = AppState(database: database, secretStore: TestSecretStore())
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { SubtitleSettingsView() }.environment(state), height: 2_600)
        defer { host.close() }
        try? await Task.sleep(for: .milliseconds(900))
        let text = host.accessibleText()
        #expect(text.contains("Subtitle size: 150%"), "\(text)")
        #expect(try await database.getSetting(key: SettingsKeys.subtitleFontSize) == "36")
    }

    @Test func captionSizePresetsCoverTheWholeRange() {
        #expect(PlayerCaptionSizePolicy.presets == [12, 18, 24, 30, 36, 48])
        #expect(PlayerCaptionSizePolicy.presets.map(PlayerCaptionSizePolicy.label) == ["50%", "75%", "100%", "125%", "150%", "200%"])
    }

    @Test func customizationPickersHaveVisibleLabels() {
        let text = SwiftUIViewDiagnosticHost.accessibleText(NavigationStack { PlayerCustomizationView() }, height: 2_400)
        for label in ["Control layout", "Dock position", "Hide controls after"] {
            #expect(text.contains { $0.hasPrefix(label) }, "\(label) missing from \(text)")
        }
    }
}
