import SwiftUI
import Testing
@testable import VPStudio

/// Fixes from the 2026-12-19 non-player acceptance sweep
/// (docs/PRODUCT_PARITY_AND_REDESIGN_2026-10-22.md, "Acceptance sweep, 2026-12-19").
@MainActor
@Suite("Parity sweep accessibility fixes", .serialized)
struct ParitySweepAccessibilityTests {
    // Take the first complete snapshot. Check for duplicate or unlabelled
    // elements in that same snapshot, never wait for unwanted text to vanish.
    private func visibleText(in host: SwiftUIViewDiagnosticHost.LiveHost,
                        when ready: ([String]) -> Bool) async throws -> [String] {
        var text: [String] = []
        let loaded = await SwiftUIViewDiagnosticHost.waitUntil {
            text = host.accessibleText()
            return ready(text)
        }
        try Task.checkCancellation()
        try #require(loaded, "Expected accessibility fields did not appear")
        return text
    }

    /// A filled text field with no name reads only what was typed, so a
    /// VoiceOver user hears "batman" without knowing which field it is.
    @Test func aFilledSearchFieldSaysItIsTheSearchField() async throws {
        let model = SearchViewModel()
        model.queryDraft = "batman"
        let bar = SearchQueryBar(viewModel: model, seed: SearchQuerySeed(text: "batman"),
                                 onSubmit: { _ in Issue.record("Reading the field must not submit") },
                                 onClear: { Issue.record("Reading the field must not clear") })
        let host = SwiftUIViewDiagnosticHost.LiveHost(bar.frame(width: 600).padding(16), height: 300)
        defer { host.close() }
        let text = try await visibleText(in: host) { text in
            text.contains("Search titles: batman")
        }
        #expect(text.contains("Search titles: batman"), "\(text)")
        #expect(!text.contains("batman"), "the typed text is read without a name: \(text)")
    }

    @Test func aFilledFolderSearchSaysItFindsFolders() async throws {
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            LibraryFolderBrowser(listName: "Watchlist", places: [], query: .constant("sci"), onDismiss: {}) { _ in EmptyView() },
            height: 700)
        defer { host.close() }
        let text = try await visibleText(in: host) { text in
            text.contains("Find a folder: sci")
        }
        #expect(text.contains("Find a folder: sci"), "\(text)")
        #expect(!text.contains("sci"), "the typed text is read without a name: \(text)")
    }

    /// The field is named after the list it searches, so the filled field
    /// reads "Search Watchlist: <text>" rather than the bare text.
    @Test func theLibrarySearchFieldIsNamedAfterItsList() async throws {
        let state = IsolatedAppState.make(testHooks: .init())
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            NavigationStack { LibraryView(initialSelectedList: .watchlist, initialIsLoadingSelection: false,
                                          disablesAutomaticTasks: true) }.environment(state),
            height: 900)
        defer { host.close() }
        let text = try await visibleText(in: host) { text in
            text.contains { $0.hasPrefix("Search Watchlist: ") }
        }
        #expect(text.contains { $0.hasPrefix("Search Watchlist: ") }, "\(text)")
    }

    /// Every YAWF sign-in field says what it is once filled.
    @Test func filledYAWFSignInFieldsAreNamed() async throws {
        let state = IsolatedAppState.make(testHooks: .init())
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            YAWFStreamSettingsView(initialServerURL: "https://yawf.sweep.invalid", initialUsername: "sweep-viewer",
                                   initialPassword: "sweep-password-1", initialTOTPCode: "123456",
                                   disablesAutomaticTasks: true)
        }.environment(state), height: 2_000)
        defer { host.close() }
        let text = try await visibleText(in: host) { text in
            text.contains("YAWF server URL: https://yawf.sweep.invalid")
                && text.contains("YAWF username: sweep-viewer")
                && text.contains { $0.hasPrefix("YAWF password: •") }
                && text.contains { $0.hasPrefix("Two-factor code: •") }
        }
        #expect(text.contains("YAWF server URL: https://yawf.sweep.invalid"), "\(text)")
        #expect(text.contains("YAWF username: sweep-viewer"), "\(text)")
        #expect(text.contains { $0.hasPrefix("YAWF password: •") }, "\(text)")
        #expect(text.contains { $0.hasPrefix("Two-factor code: •") }, "\(text)")
        #expect(!text.contains { !$0.isEmpty && $0.allSatisfy { $0 == "•" } }, "a filled secret has no name: \(text)")
        #expect(!text.contains { $0.contains("sweep-password-1") }, "\(text)")
    }

    @Test func aFilledOllamaAddressIsNamed() async throws {
        let state = IsolatedAppState.make(testHooks: .init())
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            AISettingsView(initialOllamaURL: "http://localhost:11434", initialSelectedProvider: .ollama,
                           disablesAutomaticTasks: true)
        }.environment(state), height: 2_400)
        defer { host.close() }
        let text = try await visibleText(in: host) { text in
            text.contains("Ollama server URL: http://localhost:11434")
        }
        #expect(text.contains("Ollama server URL: http://localhost:11434"), "\(text)")
    }

    /// Appearance menu pickers say their current choice; before, VoiceOver
    /// read "Corners, Corners" and the value was a separate element.
    @Test func appearanceMenuPickersReadTheirCurrentChoice() async throws {
        let suite = "sweep-appearance-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = VPAppearanceStore(defaults: defaults)
        let corners = store.preferences.corners.title
        let density = store.preferences.density.title
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { AppearanceSettingsView(store: store) }, height: 3_200)
        defer { host.close() }
        let text = try await visibleText(in: host) { text in
            text.contains { $0.hasPrefix("Corners") && $0.hasSuffix(": \(corners)") }
                && text.contains { $0.hasPrefix("Density") && $0.hasSuffix(": \(density)") }
        }
        #expect(text.contains { $0.hasPrefix("Corners") && $0.hasSuffix(": \(corners)") }, "\(text)")
        #expect(text.contains { $0.hasPrefix("Density") && $0.hasSuffix(": \(density)") }, "\(text)")
        #expect(!text.contains("Corners"), "the row title is read again on its own: \(text)")
    }

    /// Navigation pickers say their current choice, as Appearance's do.
    @Test func navigationMenuPickersReadTheirCurrentChoice() async throws {
        let suite = "sweep-navigation-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = VPNavigationStore(defaults: defaults)
        let state = IsolatedAppState.make(testHooks: .init())
        let layout = state.navigationLayout.displayName
        let labels = store.preferences.labels.title
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { NavigationSettingsView(store: store) }.environment(state), height: 2_400)
        defer { host.close() }
        let text = try await visibleText(in: host) { text in
            text.contains { $0.hasPrefix("Position") && $0.hasSuffix(": \(layout)") }
                && text.contains { $0.hasPrefix("Labels") && $0.hasSuffix(": \(labels)") }
                && text.contains { $0.hasPrefix("Start screen") && $0.hasSuffix(": Last used") }
        }
        #expect(text.contains { $0.hasPrefix("Position") && $0.hasSuffix(": \(layout)") }, "\(text)")
        #expect(text.contains { $0.hasPrefix("Labels") && $0.hasSuffix(": \(labels)") }, "\(text)")
        #expect(text.contains { $0.hasPrefix("Start screen") && $0.hasSuffix(": Last used") }, "\(text)")
    }

    /// At accessibility sizes each Navigation row stacks its picker under its
    /// name; the stack used to centre in the card instead of starting at its edge.
    @Test func stackedNavigationRowsStartAtTheLeadingEdge() async throws {
        let suite = "sweep-navigation-ax-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = IsolatedAppState.make(testHooks: .init())
        let width: CGFloat = 1_000
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            NavigationSettingsView(store: VPNavigationStore(defaults: defaults))
        }.environment(state).environment(\.dynamicTypeSize, .accessibility5), width: width, height: 3_000)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            let elements = SwiftUIViewDiagnosticHost.elements(host.rootView)
            guard let picker = elements.first(where: { ($0.accessibilityLabel ?? "").hasPrefix("Labels") }),
                  let heading = elements.first(where: { $0.accessibilityLabel == "Navigation" }) else { return false }
            return !picker.accessibilityFrame.isEmpty && !heading.accessibilityFrame.isEmpty
        })
        let elements = SwiftUIViewDiagnosticHost.elements(host.rootView)
        let picker = try #require(elements.first { ($0.accessibilityLabel ?? "").hasPrefix("Labels") }, "\(host.accessibleText())")
        let heading = try #require(elements.first { $0.accessibilityLabel == "Navigation" }, "\(host.accessibleText())")
        // Both frames are in the same (screen) space: the picker starts near the page's leading edge.
        let offset = picker.accessibilityFrame.minX - heading.accessibilityFrame.minX
        #expect(offset < width * 0.15, "the stacked picker starts \(offset) points in from the heading on a \(width)-point page")
    }

    /// The Add Service key field names the service whose key it holds.
    @Test func aFilledDebridKeySaysWhichServiceItIsFor() async throws {
        let state = IsolatedAppState.make(testHooks: .init())
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            DebridSettingsView(initialShowingAddSheet: true, initialNewServiceType: .realDebrid,
                               initialNewApiKey: "debrid-sweep-key-1", disablesAutomaticTasks: true)
        }.environment(state), height: 1_400)
        defer { host.close() }
        var text: [String] = []
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(150))
            text = host.presentedText()
            if text.contains(where: { $0.hasPrefix("Real-Debrid API key") }) { break }
        }
        #expect(text.contains { $0.hasPrefix("Real-Debrid API key: •") }, "\(text)")
        #expect(!text.contains { !$0.isEmpty && $0.allSatisfy { $0 == "•" } }, "a filled key has no name: \(text)")
        #expect(!text.contains { $0.contains("debrid-sweep-key-1") }, "\(text)")
    }

    /// The reset list names what is erased, without the symbols' names.
    @Test func resetListDoesNotReadItsSymbols() async throws {
        let state = IsolatedAppState.make(testHooks: .init())
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            ResetDataView(initialStep: .secondConfirmation)
        }.environment(state), height: 1_200)
        defer { host.close() }
        let text = try await visibleText(in: host) { text in
            text.contains("Environment Assets") && text.contains("All Settings")
        }
        #expect(text.contains("Environment Assets") && text.contains("All Settings"), "\(text)")
        #expect(!text.contains { $0.contains("Mountain") || $0.contains("Gear Shape") || $0 == "Passwords" }, "\(text)")
    }

    #if os(visionOS)
    @Test(arguments: [false, true], [DynamicTypeSize.large, .accessibility5])
    func roomChoicesPrecedeAdviceButNotExit(open: Bool, size: DynamicTypeSize) async throws {
        let state = IsolatedAppState.make(testHooks: .init())
        if open {
            state.activeEnvironment = .cinemaEnvironment
            state.isImmersiveSpaceOpen = true
        }
        let screen = EnvironmentsTabView(initialIsLoading: false, disablesAutomaticTasks: true)
            .environment(state).environment(\.dynamicTypeSize, size)
        let host = SwiftUIViewDiagnosticHost.LiveHost(screen, width: 1_200, height: 1_600)
        defer { host.close() }
        let status = open ? "Exit Environment" : EnvironmentPreviewRowPolicy.appleEnvironmentSelectedTitle
        _ = try await visibleText(in: host) { $0.contains("Your Rooms") && $0.contains(status) }
        let elements = SwiftUIViewDiagnosticHost.elements(host.rootView)
        let rooms = try #require(elements.first { $0.accessibilityLabel == "Your Rooms" })
        let panel = try #require(elements.first { $0.accessibilityLabel == status })
        if open {
            #expect(panel.accessibilityFrame.maxY <= rooms.accessibilityFrame.minY)
        } else {
            #expect(rooms.accessibilityFrame.maxY <= panel.accessibilityFrame.minY)
        }
    }

    /// Downloads section headings read their name and count, not the name of
    /// their decorative symbol ("Exclamation Mark In A Filled Circle",
    /// or "Selected" for the checkmark).
    @Test func downloadSectionHeadingsDoNotReadTheirSymbols() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sweep-downloads-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try DatabaseManager(inMemoryNamed: "sweep-downloads-\(UUID().uuidString)")
        try await database.migrate()
        try await database.saveDownloadTask(DownloadTask(id: "failed-copy", mediaId: "movie-tmdb-712", fileName: "Failed Copy.mp4",
            status: .failed, progress: 0.2, bytesWritten: 4, totalBytes: 20, destinationPath: nil,
            mediaTitle: "Failed Copy", mediaType: "movie"))
        let manager = DownloadManager(database: database, downloadsDirectory: root, performer: { _, _, _ in
            Issue.record("Reading the page must not start a transfer")
            throw CancellationError()
        }, resumePersistedDownloadsOnInit: false)
        let app = AppState(database: database, secretStore: TestSecretStore(), downloadManager: manager)
        let model = DownloadsViewModel(appState: app, downloadManager: manager)
        await model.load()
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            DownloadsView(viewModel: model, disablesAutomaticTasks: true)
        }.environment(app), width: 1_100, height: 1_200)
        defer { host.close() }
        let text = try await visibleText(in: host) { text in
            text.contains("Needs Attention")
                && text.contains("1 Needs Attention")
        }
        #expect(text.contains("Needs Attention"), "\(text)")
        #expect(text.contains("1 Needs Attention"), "\(text)")
        let elements = SwiftUIViewDiagnosticHost.elements(host.rootView)
        let retry = try #require(elements.first { $0.accessibilityLabel == "Retry transfer" })
        let storage = try #require(elements.first { $0.accessibilityLabel == "Download Storage" })
        #expect(retry.accessibilityFrame.maxY <= storage.accessibilityFrame.minY)
        #expect(!text.contains { $0.contains("Exclamation Mark") }, "\(text)")
    }
    #endif
}
