import Foundation
import SwiftUI
import Testing
@testable import VPStudio

/// Continue Watching and History keep a film from Sources only as a digest of its location.
/// Resume has to find that very film again, or say why not. It must never offer something else.
@Suite("Resuming a film from Sources", .serialized)
@MainActor
struct SourceResumeTests {
    private struct Shelf {
        let app: AppState
        let browser: SourceBrowser
        let root: URL
        let store: MediaSourceStore
        func close() { try? FileManager.default.removeItem(at: root) }
    }

    /// Two folders with a film of the same name, so that a wrong pick shows.
    private func shelf() async throws -> Shelf {
        let app = IsolatedAppState.make()
        let store = MediaSourceStore(database: app.database, secrets: app.secretStore,
                                     gate: app.dataMutationGate, generation: app.dataMutationGeneration)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        for (folder, size) in [("First", 3), ("Second", 5)] {
            let url = root.appendingPathComponent(folder, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try Data(repeating: 1, count: size).write(to: url.appendingPathComponent("Harbor.mp4"))
        }
        return Shelf(app: app, browser: SourceBrowser(store: store), root: root, store: store)
    }

    /// Browse to it and open it, as the Sources page does, then leave it at 40 seconds.
    @discardableResult
    private func watch(_ source: MediaSource, folder: String, on shelf: Shelf, completed: Bool = false) async throws -> WatchHistory {
        let listing = try await shelf.browser.listing(source, path: folder, order: .name, videosOnly: true, refresh: true)
        let item = try #require(listing.items.first { !$0.isFolder })
        let request = try await shelf.browser.open(source, item: item).request
        let history = WatchHistory(id: UUID().uuidString, mediaId: request.mediaId ?? "", title: "Harbor",
                                   progress: completed ? 120 : 40, duration: 120, watchedAt: .now, isCompleted: completed)
        return try await shelf.app.database.saveWatchHistory(history)
    }

    private func resume(_ history: WatchHistory, in app: AppState) async throws -> PlayerSessionRequest? {
        let fence = ResumeHistoryCommitFence()
        let request = try await app.resolveContinueWatchingSession(history: history,
            preview: .init(id: history.mediaId, type: .movie, title: history.title ?? ""), historyCommitFence: fence)
        try fence.requireConfirmationForHandoff()
        return request
    }

    private func places(_ shelf: Shelf) async throws -> Int {
        try await shelf.app.database.readSnapshot { try SourcePlace.fetchCount($0) }
    }

    @Test(arguments: ["First", "Second"])
    func aFilmInAFolderResumesAsItselfAtItsPosition(folder: String) async throws {
        let shelf = try await shelf()
        defer { shelf.close() }
        let source = try await shelf.browser.save(shelf.root)
        let first = try await watch(source, folder: "First", on: shelf)
        let second = try await watch(source, folder: "Second", on: shelf)
        let history = folder == "First" ? first : second
        let request = try #require(try await resume(history, in: shelf.app))
        #expect(request.mediaId == history.mediaId && request.playbackScope.admits(request.stream))
        #expect(Array(request.stream.streamURL.pathComponents.suffix(2)) == [folder, "Harbor.mp4"])
        #expect(request.initialDownloadedStart == .resume(40))
    }

    @Test func aPickedFileResumesEvenIfItWasWatchedBeforePlacesWereKept() async throws {
        let shelf = try await shelf()
        defer { shelf.close() }
        let source = try await shelf.browser.save(shelf.root.appendingPathComponent("Second/Harbor.mp4"))
        let history = try await watch(source, folder: "", on: shelf)
        try await shelf.app.database.writeInTransaction { _ = try SourcePlace.deleteAll($0) }
        let request = try #require(try await resume(history, in: shelf.app))
        #expect(request.mediaId == history.mediaId && request.initialDownloadedStart == .resume(40))
    }

    @Test func whatCannotBeOpenedSaysSoAndKeepsThePosition() async throws {
        let shelf = try await shelf()
        defer { shelf.close() }
        let source = try await shelf.browser.save(shelf.root)
        let history = try await watch(source, folder: "First", on: shelf)
        try FileManager.default.removeItem(at: shelf.root.appendingPathComponent("First/Harbor.mp4"))
        await #expect(throws: ContinueWatchingResumeError.source(.missing)) { try await resume(history, in: shelf.app) }
        try await shelf.app.database.writeInTransaction { _ = try SourcePlace.deleteAll($0) }
        await #expect(throws: ContinueWatchingResumeError.source(nil)) { try await resume(history, in: shelf.app) }
        let kept = try await shelf.app.database.fetchWatchHistory(mediaId: history.mediaId)
        #expect(kept?.progress == 40)
        let failure = try #require(ContinueWatchingResumeError.source(nil).sourceFailure)
        #expect(failure.opensSources && failure.guidance != nil)
        #expect(!SavedResumeSourceFailure.noReadyCopy.opensSources)
    }

    @Test func thePlaceGoesWithTheLocationAndWithTheLastHistory() async throws {
        let shelf = try await shelf()
        defer { shelf.close() }
        let source = try await shelf.browser.save(shelf.root)
        let first = try await watch(source, folder: "First", on: shelf)
        try await watch(source, folder: "Second", on: shelf)
        #expect(try await places(shelf) == 2)
        let saved = try #require(try await shelf.app.database.fetchWatchHistory(mediaId: first.mediaId))
        #expect(try await shelf.app.database.removeWatchHistorySnapshot(saved))
        #expect(try await places(shelf) == 1)
        try await shelf.store.forget(source)
        #expect(try await places(shelf) == 0)
    }

    /// Finishing replaces the unfinished entry. Going back afterwards makes a new one, which must resume too.
    @Test func finishingAFilmDoesNotLoseItsPlace() async throws {
        let shelf = try await shelf()
        defer { shelf.close() }
        let source = try await shelf.browser.save(shelf.root)
        let history = try await watch(source, folder: "First", on: shelf)
        var finished = history
        finished.isCompleted = true
        finished.progress = 120
        finished.watchedAt = .now
        try await shelf.app.database.saveWatchHistory(finished)
        #expect(try await places(shelf) == 1)
    }

    @Test func guestViewingAndAFilmWithoutHistoryLeaveNoPlace() async throws {
        let shelf = try await shelf()
        defer { shelf.close() }
        let source = try await shelf.browser.save(shelf.root)
        func open(_ folder: String) async throws {
            let listing = try await shelf.browser.listing(source, path: folder, order: .name, videosOnly: true, refresh: true)
            _ = try await shelf.browser.open(source, item: try #require(listing.items.first))
        }
        try await open("First")
        try await open("Second")
        #expect(try await places(shelf) == 1, "a film that was opened but not watched is still listed")
        try await shelf.app.database.writeInTransaction { _ = try SourcePlace.deleteAll($0) }
        _ = try await shelf.app.database.setGuestModeAndUpdateSearchHistoryAuthority("true")
        try await open("First")
        #expect(try await places(shelf) == 0)
    }

    /// Old finished entries go by themselves, and so do the places nothing refers to.
    @Test func placesGoWhenOldHistoryIsClearedAway() async throws {
        let shelf = try await shelf()
        defer { shelf.close() }
        let source = try await shelf.browser.save(shelf.root)
        try await watch(source, folder: "First", on: shelf, completed: true)
        try await watch(source, folder: "Second", on: shelf)
        _ = try await shelf.app.database.applyWatchHistoryRetentionPolicy(maxEntries: 5, ttl: 86_400, now: .now)
        #expect(try await places(shelf) == 2)
        _ = try await shelf.app.database.applyWatchHistoryRetentionPolicy(maxEntries: 0, ttl: 86_400, now: .now)
        #expect(try await places(shelf) == 1)
        let current = try await shelf.app.database.readSnapshot { try SourcePlace.fetchAll($0) }.first?.mediaID
        try await shelf.app.database.writeInTransaction { _ = try WatchHistory.deleteAll($0) }
        _ = try await shelf.app.database.applyWatchHistoryRetentionPolicy(now: .now, playing: current)
        #expect(try await places(shelf) == 1, "the film that is playing lost its place")
        _ = try await shelf.app.database.applyWatchHistoryRetentionPolicy(now: .now)
        #expect(try await places(shelf) == 0)
    }

    /// A long server folder arrives in parts; the film may be in a later one.
    @Test func aFilmOnALaterPageIsFound() async throws {
        let cursor = UUID().uuidString
        let fixture = CloudFixture { request in
            guard request.url?.path == "/drive/v3/files" else { throw SourceIssue.permission }
            let last = CloudFixture.query(request.url)["pageToken"] == cursor
            var reply: [String: Any] = ["files": [["id": last ? "film" : "other", "name": last ? "Z.mp4" : "A.mp4",
                                                   "mimeType": "video/mp4", "size": "512", "version": "1"]]]
            if !last { reply["nextPageToken"] = cursor }
            return try .json(reply)
        }
        defer { withExtendedLifetime(fixture) {} }
        let drive = try await fixture.source(.googleDrive)
        let browser = SourceBrowser(store: drive.store, cloudNetwork: fixture.network)
        func item(_ id: String) -> SourceItem { SourceItem(id: id, name: "Z.mp4", isFolder: false) }
        try await drive.store.database.saveWatchHistory(.init(id: "one", mediaId: drive.source.mediaID(for: "film"),
            title: "Z", progress: 40, duration: 120, watchedAt: .now, isCompleted: false))
        try await drive.store.remember(item("film"), in: "", of: drive.source)
        // Found: opening it reaches the file itself, which this server refuses.
        await #expect(throws: SourceIssue.unavailable) { try await browser.reopen(mediaID: drive.source.mediaID(for: "film")) }
        try await drive.store.remember(item("gone"), in: "", of: drive.source)
        await #expect(throws: SourceIssue.missing) { try await browser.reopen(mediaID: drive.source.mediaID(for: "gone")) }
        let unknown = try await browser.reopen(mediaID: drive.source.mediaID(for: "never"))
        #expect(unknown == nil)
    }

    #if os(visionOS)
    @Test func askingForSourcesOpensThemInLibrary() async throws {
        let app = IsolatedAppState.make()
        app.openMediaSources()
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { LibraryView() }.environment(app), width: 1_100, height: 1_000)
        defer { host.close() }
        let opened = await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains("Add Folder") && host.accessibleText().contains("Open File")
        }
        #expect(opened, "\(host.accessibleText())")
        #expect(app.selectedTab == .library && !app.wantsMediaSources)
    }

    @Test func historyLeadsAFilmFromSourcesToSourcesAndNotToATitlePage() async throws {
        let source = MediaSource(id: "shelf", kind: .folder, name: "Films", address: nil, bookmark: nil, requiresAccount: false)
        let rows = [source.mediaID(for: "Harbor.mp4"), "movie-1"].enumerated().map { index, id in
            WatchHistory(id: "row-\(index)", mediaId: id, title: "Harbor \(index)", progress: 40, duration: 120,
                         watchedAt: Date(timeIntervalSince1970: Double(index)), isCompleted: false)
        }
        var details: [String] = [], sources = 0
        let workspace = LibraryHistoryWorkspace(
            presentation: .init(rows: LibraryHistoryPolicy.rows(from: rows, metadata: [:])), resolving: nil,
            viewport: LibraryHistoryViewport(), query: .init(""), onResume: { _ in }, onStartOver: { _ in },
            onDetails: { details.append($0.history.id) }, onRemove: { _ in }, onOpenSources: { sources += 1 })
        let host = SwiftUIViewDiagnosticHost.LiveHost(workspace, width: 1_100, height: 900)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains { $0.hasPrefix("Open Sources, Harbor 0") }
        }, "\(host.accessibleText())")
        #expect(host.activate("Open Sources, Harbor 0") && host.activate("Open details for Harbor 1"))
        #expect(sources == 1 && details == ["row-1"])
    }
    #endif
}
