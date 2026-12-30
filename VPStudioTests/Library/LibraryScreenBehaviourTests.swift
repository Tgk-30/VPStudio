import SwiftUI
import Testing
@testable import VPStudio

#if os(visionOS)
import UIKit

/// What the real Library page shows for an empty list, a saved title and its
/// folders, and where its empty-state action goes.
@MainActor
@Suite("Library screen behaviour", .serialized)
struct LibraryScreenBehaviourTests {
    // The unsplit body was 22,864 bytes before accounting for the temporary
    // copies in each getter. Also exercise cold navigation on a 1 MiB stack:
    // this check alone cannot detect a deep nested getter or cached metadata.
    @Test func libraryRootModifierChainStaysBounded() {
        #expect(MemoryLayout<LibraryView.Body>.stride <= 8_192)
    }

    private func hasBackButton(_ host: SwiftUIViewDiagnosticHost.LiveHost) -> Bool {
        // The native bar names Back after the previous page ("Settings").
        // Daybreak's replacement uses the literal accessibility label "Back".
        SwiftUIViewDiagnosticHost.elements(host.rootView).contains { element in
            element.accessibilityTraits.contains(.button)
                && (element.accessibilityLabel == "Back" || element.accessibilityLabel == "Settings")
        }
    }

    @Test func settingsLibraryExposesBack() async throws {
        let name = "settings-library-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let database = try DatabaseManager(inMemoryNamed: name)
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore())
        state.selectedTab = .settings
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            NavigationStack(path: .constant([SettingsDestination.library])) {
                SettingsView(disablesAutomaticTasks: true)
            }
            .defaultAppStorage(defaults)
            .environment(\.browsingExperience, .advanced)
            .environment(state), width: 1_100, height: 1_200)
        defer { host.close() }
        let appeared = await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains("Watchlist") && hasBackButton(host)
        }
        #expect(appeared, "\(host.accessibleText())")
    }

    private func library(seed: (DatabaseManager) async throws -> Void = { _ in })
        async throws -> (SwiftUIViewDiagnosticHost.LiveHost, AppState) {
        let database = try DatabaseManager(inMemoryNamed: "library-screen-\(UUID().uuidString)")
        try await database.migrate()
        try await seed(database)
        let state = AppState(database: database, secretStore: TestSecretStore())
        state.selectedTab = .library
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { LibraryView() }.environment(state),
                                                      width: 1_100, height: 1_200)
        try? await Task.sleep(for: .milliseconds(1_200))
        return (host, state)
    }

    private struct RetainedHistory: View {
        let state: AppState
        @State private var push = BrowserPlayerPush { _ in true }

        var body: some View {
            let covered = state.activePlayerSession != nil
            NavigationStack { LibraryView(initialSelectedList: .history) }
                .environment(state)
                .environment(\.pushPlayerFromBrowser, push)
                .environment(\.browserCoveredByHostedPlayback, covered)
                .accessibilityHidden(covered)
                .overlay { if covered { Text("Hosted playback") } }
        }
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func resumingAnOlderEpisodeUpdatesItsProgressAndStartOverOnReturn(size: DynamicTypeSize) async throws {
        let database = try DatabaseManager(inMemoryNamed: "history-return-\(UUID())")
        try await database.migrate()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let downloads = DownloadManager(database: database, downloadsDirectory: directory, resumePersistedDownloadsOnInit: false)
        let state = AppState(database: database, secretStore: TestSecretStore(), downloadManager: downloads)
        state.selectedTab = .library
        let series = "series-omdb-tt1234667"
        let episode = "\(series)-s1e3"
        let file = directory.appendingPathComponent("Harbor.S01E03.mp4")
        // Only resolve the local request. No player or decoder is mounted.
        try Data(repeating: 1, count: 8).write(to: file)
        try await database.saveDownloadTask(DownloadTask(id: "harbor-3", mediaId: series, episodeId: episode,
            fileName: file.lastPathComponent, status: .completed, bytesWritten: 8, totalBytes: 8,
            destinationPath: file.path, mediaTitle: "Harbor", mediaType: "series", seasonNumber: 1, episodeNumber: 3))
        try await database.saveMediaItem(MediaItem(id: series, type: .series, title: "Harbor"))
        let now = Date()
        var older = WatchHistory(id: "resume::\(series)::\(episode)", mediaId: series, episodeId: episode,
            title: "Harbor", progress: 75.5, duration: 300, watchedAt: now.addingTimeInterval(-60), isCompleted: false)
        try await database.saveWatchHistory(older)
        try await database.saveWatchHistory(.init(id: "later", mediaId: series, episodeId: "\(series)-s1e4",
            title: "Harbor", progress: 135.5, duration: 300, watchedAt: now.addingTimeInterval(-30), isCompleted: false))

        let host = SwiftUIViewDiagnosticHost.LiveHost(
            RetainedHistory(state: state).environment(\.dynamicTypeSize, size), width: 1_100, height: 1_400)
        defer { host.close() }
        let resume = "Resume Harbor, S1 · E3"
        let restart = "Start over Harbor, S1 · E3"
        func progress(_ value: Double) -> Bool {
            SwiftUIViewDiagnosticHost.elements(host.rootView).contains {
                $0.accessibilityLabel == "Playback progress" &&
                    $0.accessibilityValue == value.formatted(.percent.precision(.fractionLength(0)))
            }
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains(resume) && progress(0.25)
        }, "\(host.accessibleText())")
        #expect(!host.accessibleText().contains(restart))
        try #require(host.activate(resume))
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("Hosted playback") })
        let request = try #require(state.activePlayerSession)
        #expect(request.episodeId == episode && request.initialContinueWatchingResume == 75.5)
        let fingerprint = try #require(request.stream.localCheckpointFingerprint)
        older.downloadedCopyFingerprint = fingerprint
        older.progress = 81.509
        older.watchedAt = now
        try await database.saveWatchHistory(older)
        NotificationCenter.default.post(name: .watchHistoryDidChange, object: nil)
        state.activePlayerSession = nil
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains(restart) && progress(0.27) && progress(0.45) && !progress(0.25)
        }, "\(host.accessibleText())")
        #expect(state.libraryActiveList == .history)
        #expect(host.accessibleText().filter { $0 == resume }.count == 1)
    }

    @Test func deepHistoryStillScrollsToAndReportsTheEpisodeBookmark() async throws {
        let rows = (1...32).map { number in
            WatchHistory(id: "bookmark-\(number)", mediaId: "series", episodeId: "s1e\(number)", title: "Harbor",
                progress: 75, duration: 300, watchedAt: Date(timeIntervalSince1970: Double(number)), isCompleted: false)
        }
        let presentation = LibraryHistoryPresentation(rows: LibraryHistoryPolicy.rows(from: rows, metadata: [:]))
        let target = try #require(presentation.rows.first { $0.history.id == "bookmark-5" })
        let viewport = LibraryHistoryViewport()
        let query = LibraryTextFilter.Query("")
        let workspace = LibraryHistoryWorkspace(presentation: presentation, resolving: nil, viewport: viewport,
            query: query, restorationAnchor: target.id, onResume: { _ in }, onStartOver: { _ in },
            onDetails: { _ in }, onRemove: { _ in })
        let host = SwiftUIViewDiagnosticHost.LiveHost(workspace, width: 1_100, height: 600)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            viewport.row(for: query) == target.id && host.accessibleText().contains("Resume Harbor, S1 · E5")
        }, "\(host.accessibleText())")
    }

    /// A gradient as wide as a card is painted on the main thread for every visible card, again at each step of a
    /// scroll: it took most of History's time per refresh. SwiftUI paints it in a layer of its own, which this looks for.
    @Test func historyCardsHaveNoEdgeThatIsPaintedAgainWhileScrolling() async throws {
        func painted(_ layer: CALayer) -> [CGSize] {
            let own = String(describing: type(of: layer)).contains("PaintShapeLayer") ? [layer.bounds.size] : []
            return own + (layer.sublayers ?? []).flatMap(painted)
        }
        func isCard(_ size: CGSize) -> Bool { size.width > 600 && size.height > 60 }
        // The search has to find the gradient edge where there is one, or it proves nothing.
        let known = SwiftUIViewDiagnosticHost.LiveHost(
            Color.black.frame(width: 1_000, height: 150).glassStroke(cornerRadius: 20), width: 1_100, height: 600)
        let finds = await SwiftUIViewDiagnosticHost.waitUntil { painted(known.rootView.layer).contains(where: isCard) }
        known.close()
        try #require(finds, "a gradient edge is no longer painted in a layer this test knows")

        let rows = (1...12).map { number in
            WatchHistory(id: "edge-\(number)", mediaId: "movie-\(number)", episodeId: nil, title: "Harbor \(number)",
                progress: 75, duration: 300, watchedAt: Date(timeIntervalSince1970: Double(number)), isCompleted: number % 2 == 0)
        }
        var opened: [String] = [], removed: [String] = []
        let workspace = LibraryHistoryWorkspace(
            presentation: .init(rows: LibraryHistoryPolicy.rows(from: rows, metadata: [:])), resolving: nil,
            viewport: LibraryHistoryViewport(), query: .init(""), onResume: { _ in }, onStartOver: { _ in },
            onDetails: { opened.append($0.history.id) }, onRemove: { removed.append($0.history.id) })
        let host = SwiftUIViewDiagnosticHost.LiveHost(workspace, width: 1_100, height: 900)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains { $0.hasPrefix("Open details for Harbor 11") }
        }, "\(host.accessibleText())")
        let cards = painted(host.rootView.layer).filter(isCard)
        #expect(cards.isEmpty, "\(cards.count) card edges are painted: \(cards.prefix(3))")
        #expect(host.activate("Open details for Harbor 11") && host.activate("Remove Harbor 11"))
        #expect(opened == ["edge-11"] && removed == ["edge-11"])
    }

    @Test func serverPickerNamesDLNAWithoutChangingTheSavedProtocol() {
        let kind = MediaSource.Kind.upnp
        #expect(SourceServerForm.protocolName(kind) == "UPnP / DLNA media server")
        #expect(kind.rawValue == "UPnP media server")
        #expect(SourceServerForm.protocolName(.webDAV) == MediaSource.Kind.webDAV.rawValue)
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func sourcesOpensInLibraryWithSeparateFullSizeActions(size: DynamicTypeSize) async throws {
        let database = try DatabaseManager(inMemoryNamed: "sources-entry-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore())
        state.selectedTab = .library
        let built = MediaSourcesView.timesBuilt
        let width: CGFloat = size.isAccessibilitySize ? 600 : 1_100
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            NavigationStack { LibraryView() }
                .environment(\.dynamicTypeSize, size)
                .environment(state), width: width, height: 1_200)
        defer { host.close() }
        let labels = ["Sources", "Sort", "More Library Actions"]
        let appeared = await SwiftUIViewDiagnosticHost.waitUntil {
            let text = host.accessibleText()
            return labels.allSatisfy { text.contains($0) }
        }
        try #require(appeared, "\(host.accessibleText())")
        let elements = SwiftUIViewDiagnosticHost.elements(host.rootView)
        var previous: CGRect?
        for label in labels {
            let frame = try #require(elements.first {
                $0.accessibilityTraits.contains(.button) && $0.accessibilityLabel == label
            }?.accessibilityFrame)
            #expect(frame.width >= 60 && frame.height >= 60, "\(label) has frame \(frame)")
            if let previous {
                #expect(frame.minX >= previous.maxX + 8 || frame.minY >= previous.maxY + 8)
            }
            previous = frame
        }
        // `navigationDestination(isPresented:)` builds what it is given at once: the page itself would be made
        // anew, and compared, every time Library is worked out.
        #expect(MediaSourcesView.timesBuilt == built, "Library built the Sources page before anyone opened it")
        try #require(host.activate("Sources"))
        let opened = await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains("Add Folder") && host.accessibleText().contains("Open File")
        }
        #expect(opened, "\(host.accessibleText())")
        #expect(MediaSourcesView.timesBuilt > built, "the open page was not counted, so the count above says nothing")
        #expect(host.accessibleText().contains { $0.contains("Choose Add Server for WebDAV, Google Drive, Dropbox or OneDrive.") })
        #expect(state.selectedTab == .library)
    }

    @Test func nearbyServersAreOfferedOnlyWhenAddingAndDoNotConnectOnAppearance() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let browser = SourceBrowser(store: MediaSourceStore(database: database, secrets: TestSecretStore()))
        let saved = MediaSource(id: "saved", kind: .webDAV, name: "Saved server",
            address: "https://example.invalid", bookmark: nil, requiresAccount: true)
        for source in [nil, saved] {
            let form = SourceServerForm(browser: browser, source: source) { _ in Issue.record("Unexpected connection") }
            let host = SwiftUIViewDiagnosticHost.LiveHost(form, width: 760, height: 1_200)
            defer { host.close() }
            let ready = await SwiftUIViewDiagnosticHost.waitUntil {
                let rows = host.accessibleText()
                return rows.contains { $0.hasPrefix("Connect") }
                    && rows.contains { $0.contains(source == nil ? "Find Nearby Servers" : "Saved server") }
            }
            try #require(ready, "\(host.accessibleText())")
            let elements = SwiftUIViewDiagnosticHost.elements(host.rootView)
            #expect(elements.contains { $0.accessibilityLabel == "Find Nearby Servers" } == (source == nil))
            #expect(elements.contains { $0.accessibilityLabel == "Connect" && $0.accessibilityTraits.contains(.notEnabled) })
        }
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func cloudLocationsRequireExplicitSignInAndDriveCanExtendItsSelection(size: DynamicTypeSize) async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let browser = SourceBrowser(store: MediaSourceStore(database: database, secrets: TestSecretStore()))
        for (provider, identifier, hint) in [
            ("Google Drive", "Client ID", "Google Cloud Console"),
            ("Dropbox", "App key", "Dropbox App Console"),
            ("OneDrive", "Client ID", "Microsoft Entra")
        ] {
            let kind = try #require(MediaSource.Kind(rawValue: provider))
            let source = MediaSource(id: UUID().uuidString, kind: kind, name: "Saved location",
                address: "https://example.invalid", bookmark: nil, requiresAccount: true)
            let form = SourceServerForm(browser: browser, source: source) { _ in Issue.record("Unexpected sign-in") }
            let host = SwiftUIViewDiagnosticHost.LiveHost(form.environment(\.dynamicTypeSize, size),
                                                          width: 760, height: 1_400)
            defer { host.close() }
            let ready = await SwiftUIViewDiagnosticHost.waitUntil {
                let rows = host.accessibleText()
                return rows.contains { $0.contains(hint) } && rows.contains { $0.hasPrefix("Sign In") }
            }
            try #require(ready, "\(host.accessibleText())")
            let elements = SwiftUIViewDiagnosticHost.elements(host.rootView)
            #expect(elements.contains { $0.accessibilityLabel == "Sign In" && $0.accessibilityTraits.contains(.notEnabled) })
            let text = host.accessibleText()
            #expect(text.contains { $0.contains(identifier) })
            #expect(!text.contains { ["Username", "Password", "Server address", "Find Nearby Servers"].contains($0) })
            #expect(!text.contains { $0.contains("example.invalid") })
            guard provider == "Google Drive" else { continue }
            var requests = 0
            let action = SourceAccountAction(source: source, hasError: false) { requests += 1 }
            let panel = SwiftUIViewDiagnosticHost.LiveHost(action.environment(\.dynamicTypeSize, size),
                                                           width: 480, height: 260)
            defer { panel.close() }
            let visible = await SwiftUIViewDiagnosticHost.waitUntil {
                panel.accessibleText().contains("Choose More Files")
            }
            try #require(visible)
            #expect(requests == 0)
            try #require(panel.activate("Choose More Files"))
            #expect(requests == 1)
        }
    }

    @Test func anEmptyWatchlistExplainsItselfAndItsActionOpensBrowsing() async throws {
        let (host, state) = try await library()
        defer { host.close() }
        let text = host.accessibleText()
        #expect(!hasBackButton(host))
        #expect(text.contains { $0.contains(LibraryEmptyStateCTAPolicy.title(for: .watchlist)) }, "\(text)")
        #expect(text.contains { $0.contains(LibraryEmptyStateCTAPolicy.description(for: .watchlist)) }, "\(text)")
        #expect(host.activate(LibraryEmptyStateCTAPolicy.ctaLabel(for: .watchlist)), "\(text)")
        try? await Task.sleep(for: .milliseconds(300))
        let tab = state.selectedTab
        #expect(tab == .discover)
    }

    @Test func aSavedTitleReplacesTheEmptyStateAndFoldersAreBrowsable() async throws {
        let (host, _) = try await library { database in
            try await database.saveMediaItem(MediaItem(id: "tt-library-screen", type: .movie, title: "Library Screen Fixture",
                                                       tmdbId: 6_161))
            _ = try await database.createLibraryFolder(name: "Weekend", listType: .watchlist)
            try await database.addToLibraryIfMissing(mediaId: "tt-library-screen", listType: .watchlist)
        }
        defer { host.close() }
        let text = host.accessibleText()
        #expect(text.contains { $0.hasPrefix("Library Screen Fixture") }, "\(text)")
        #expect(!text.contains { $0.contains(LibraryEmptyStateCTAPolicy.title(for: .watchlist)) }, "\(text)")
        #expect(text.contains { $0.hasPrefix("Browse Folders: ") }, "the folder control has no readable place: \(text)")
        #expect(text.contains { $0.hasPrefix("Sort") }, "\(text)")
    }
}
#endif
