import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@MainActor
@Suite("Downloads Watch returns to its saved titles")
struct DownloadsBrowseWorkspaceTests {
    private let a = DownloadWatchScrollTarget.title("a")
    private let b = DownloadWatchScrollTarget.title("b")
    private let c = DownloadWatchScrollTarget.title("c")
    private let d = DownloadWatchScrollTarget.title("d")

    #if !VPSTUDIO_BROWSER_SCROLL_LEASES_BASELINE
    @Test func aRetiredPhaseCannotCancelTheReturningDownloadsHeadline() throws {
        let viewport = DownloadWatchViewport()
        let complete: [DownloadWatchScrollTarget] = [.top, .continueWatching, a, b, c, d]
        let seed = UUID()
        _ = viewport.attach(owner: seed, scope: 0, targets: complete)
        viewport.rememberVisible([.continueWatching], owner: seed)
        viewport.detach(owner: seed)
        let session = DownloadWatchScrollSession()
        func input(_ targets: [DownloadWatchScrollTarget], pending: Bool) -> DownloadWatchScrollSession.Ownership.Input {
            .init(viewport: ObjectIdentifier(viewport), layout: .init(scope: 0, targets: targets, headlinePending: pending))
        }
        let loading = input([.top, a, b, c, d], pending: true)
        let first = try #require(session.attach(loading, viewport: viewport, replacing: nil))
        let inserted = try #require(session.attach(input([.top, a, b, c, d, .title("inserted")], pending: true),
            viewport: viewport, replacing: first))
        let returned = try #require(session.attach(loading, viewport: viewport, replacing: inserted))
        #expect(returned.input == first.input && returned.owner != first.owner)
        #expect(viewport.waitsForHeadline(owner: returned.owner))
        session.phaseChanged(.tracking, lease: first)
        session.visibleChanged([d], lease: first)
        #expect(!session.detach(first))
        #expect(session.takeRestore(lease: first) == nil && viewport.waitsForHeadline(owner: returned.owner))

        let resolved = try #require(session.attach(input(complete, pending: false), viewport: viewport, replacing: returned))
        session.phaseChanged(.interacting, lease: inserted)
        #expect(session.takeRestore(lease: resolved) == .continueWatching)
        #expect(session.takeRestore(lease: resolved) == nil)
        session.visibleChanged([.continueWatching, a], lease: resolved)
        session.phaseChanged(.tracking, lease: resolved)
        session.visibleChanged([c, d], lease: resolved)
        #expect(session.detach(resolved))
        #expect(viewport.attach(owner: UUID(), scope: 0, targets: complete) == c)
    }
    #endif

    @Test func mainWindowLifecycleKeepsModeAndFilteredViewport() throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        let app = AppState(database: database, secretStore: TestSecretStore())
        app.selectedTab = .downloads
        let firstWindow = UUID()
        let player = UUID()
        let workspace = app.downloadsBrowseWorkspace
        workspace.selectInitialTab(readyCount: 4)
        #expect(workspace.selectedTab == .watch)
        workspace.updateWatchSearch("Étoile S02E03")
        let scope = workspace.watchScope
        #expect(workspace.watchViewport.attach(owner: firstWindow, scope: scope, targets: [.top, a, b, c, d]) == nil)
        workspace.watchViewport.rememberVisible([d, c, .title("not-rendered")], owner: firstWindow)

        app.beginMainWindowSuppressionForPlayer(sessionID: player)
        #expect(app.isMainWindowSuppressedForPlayer)
        workspace.watchViewport.detach(owner: firstWindow)
        app.clearMainWindowSuppressionForPlayer(sessionID: player)

        #expect(app.selectedTab == .downloads)
        #expect(!app.isMainWindowSuppressedForPlayer)
        #expect(app.downloadsBrowseWorkspace === workspace)
        #expect(workspace.watchSearch == "Étoile S02E03")
        let returningWindow = UUID()
        #expect(workspace.watchViewport.attach(owner: returningWindow, scope: scope, targets: [.top, d, a, c, b]) == c)
        workspace.selectedTab = .manage
        workspace.selectInitialTab(readyCount: 4)
        #expect(app.downloadsBrowseWorkspace.selectedTab == .manage)
    }

    @Test func aRemovedTitleRestoresItsNearestSurvivingNeighbor() {
        let viewport = DownloadWatchViewport()
        let original = UUID()
        _ = viewport.attach(owner: original, scope: 0, targets: [.top, a, b, c, d])
        viewport.rememberVisible([b], owner: original)
        #expect(viewport.attach(owner: UUID(), scope: 0, targets: [.top, d, a, c]) == c)

        let second = UUID()
        _ = viewport.attach(owner: second, scope: 0, targets: [.top, a, b, c, d])
        viewport.rememberVisible([b], owner: second)
        #expect(viewport.attach(owner: UUID(), scope: 0, targets: [.top, a, d]) == a)
    }

    @Test func placeholderAndLateWindowReportsCannotOverwriteTheBookmark() {
        let viewport = DownloadWatchViewport()
        let original = UUID()
        _ = viewport.attach(owner: original, scope: 0, targets: [.top, a, b, c, d])
        viewport.rememberVisible([c, d], owner: original)
        let loading = UUID()
        #expect(viewport.attach(owner: loading, scope: 0, targets: [.top]) == nil)
        viewport.rememberVisible([.top], owner: loading)
        viewport.rememberVisible([b], owner: original)
        viewport.detach(owner: original)

        let returned = UUID()
        #expect(viewport.attach(owner: returned, scope: 0, targets: [.top, a, b, c, d]) == c)
        viewport.detach(owner: original)
        viewport.rememberVisible([d], owner: returned)
        #expect(viewport.attach(owner: UUID(), scope: 0, targets: [.top, a, b, c, d]) == d)
    }

    @Test func changingRealSearchTermsResetsPositionEvenWhenReturningToTheOldQuery() {
        let workspace = DownloadsBrowseWorkspace()
        let viewport = workspace.watchViewport
        workspace.updateWatchSearch("Étoile S02 E03")
        let original = UUID()
        let scope = workspace.watchScope
        _ = viewport.attach(owner: original, scope: scope, targets: [.top, a, b, c, d])
        viewport.rememberVisible([c], owner: original)
        workspace.updateWatchSearch(" etoile  S02e03 ")
        #expect(workspace.watchScope == scope)
        #expect(viewport.attach(owner: UUID(), scope: scope, targets: [.top, a, b, c, d]) == c)

        workspace.updateWatchSearch("Étoile S02E04")
        workspace.updateWatchSearch("Étoile S02E03")
        let returned = UUID()
        #expect(viewport.attach(owner: returned, scope: workspace.watchScope, targets: [.top, a, b, c, d]) == nil)
        #expect(viewport.attach(owner: original, scope: scope, targets: [.top, a, b, c, d]) == nil)
        viewport.rememberVisible([d], owner: original)
        viewport.rememberVisible([b], owner: returned)
        #expect(viewport.attach(owner: UUID(), scope: workspace.watchScope, targets: [.top, a, b, c, d]) == b)
    }

    @Test func privacyChangeClearsWatchStateButDoesNotSwitchWorkspaces() {
        let workspace = DownloadsBrowseWorkspace()
        workspace.selectedTab = .manage
        workspace.updateWatchSearch("private title")
        let window = UUID()
        _ = workspace.watchViewport.attach(owner: window, scope: workspace.watchScope, targets: [.top, a, b, c, d])
        workspace.watchViewport.rememberVisible([d], owner: window)
        workspace.clearWatchState()
        #expect(workspace.selectedTab == .manage && workspace.watchSearch.isEmpty)
        #expect(workspace.watchViewport.attach(owner: UUID(), scope: workspace.watchScope, targets: [.top, a, b, c, d]) == nil)
        workspace.reset()
        #expect(workspace.selectedTab == nil)
        workspace.selectInitialTab(readyCount: 0)
        #expect(workspace.selectedTab == .manage)
    }

    @Test func returningFromAHeadlineWaitsForTheSavedPositionLookup() {
        let viewport = DownloadWatchViewport()
        let original = UUID()
        let full: [DownloadWatchScrollTarget] = [.top, .continueWatching, a, b]
        _ = viewport.attach(owner: original, scope: 0, targets: full)
        viewport.rememberVisible([.continueWatching, a], owner: original)

        let returning = UUID()
        #expect(viewport.attach(owner: returning, scope: 0, targets: [.top, a, b], headlinePending: true) == nil)
        #expect(viewport.waitsForHeadline(owner: returning))
        viewport.rememberVisible([.top, a], owner: returning)
        viewport.cancelHeadlineRestore(owner: original)
        viewport.detach(owner: original)
        #expect(viewport.waitsForHeadline(owner: returning))
        #expect(viewport.attach(owner: UUID(), scope: 0, targets: full) == .continueWatching)
    }

    @Test func missingHeadlineFallsBackOnlyOnceTheLookupFinishes() {
        let viewport = DownloadWatchViewport()
        let original = UUID()
        let full: [DownloadWatchScrollTarget] = [.top, .continueWatching, a, b]
        _ = viewport.attach(owner: original, scope: 0, targets: full)
        viewport.rememberVisible([.continueWatching], owner: original)

        let placeholder = UUID(), returning = UUID(), resolved = UUID()
        #expect(viewport.attach(owner: placeholder, scope: 0, targets: [.top]) == nil)
        #expect(viewport.attach(owner: returning, scope: 0, targets: [.top, a, b], headlinePending: true) == nil)
        #expect(viewport.waitsForHeadline(owner: returning))
        #expect(viewport.attach(owner: resolved, scope: 0, targets: [.top, a, b]) == .top)
        #expect(!viewport.waitsForHeadline(owner: resolved))
        #expect(viewport.attach(owner: UUID(), scope: 0, targets: full) == .top)
    }

    @Test func manualScrollDuringAHeadlineLookupOwnsTheNewPosition() {
        let viewport = DownloadWatchViewport()
        let original = UUID(), returning = UUID()
        let full: [DownloadWatchScrollTarget] = [.top, .continueWatching, a, b]
        _ = viewport.attach(owner: original, scope: 0, targets: full)
        viewport.rememberVisible([.continueWatching], owner: original)

        _ = viewport.attach(owner: returning, scope: 0, targets: [.top, a, b], headlinePending: true)
        viewport.cancelHeadlineRestore(owner: returning)
        #expect(!viewport.waitsForHeadline(owner: returning))
        viewport.rememberVisible([b], owner: returning)
        #expect(viewport.attach(owner: UUID(), scope: 0, targets: full) == b)
    }

    @Test func pendingHeadlineDoesNotHoldBackAReadyTitleOrSurviveAReset() {
        let viewport = DownloadWatchViewport()
        let original = UUID(), returning = UUID()
        let full: [DownloadWatchScrollTarget] = [.top, .continueWatching, a, b]
        _ = viewport.attach(owner: original, scope: 0, targets: full)
        viewport.rememberVisible([b], owner: original)
        #expect(viewport.attach(owner: returning, scope: 0, targets: [.top, a, b], headlinePending: true) == b)
        #expect(!viewport.waitsForHeadline(owner: returning))

        let second = UUID()
        _ = viewport.attach(owner: second, scope: 0, targets: full)
        viewport.rememberVisible([.continueWatching], owner: second)
        _ = viewport.attach(owner: returning, scope: 0, targets: [.top, a, b], headlinePending: true)
        #expect(viewport.waitsForHeadline(owner: returning))
        viewport.reset(to: 1)
        #expect(!viewport.waitsForHeadline(owner: returning))
        #expect(viewport.attach(owner: UUID(), scope: 0, targets: full) == nil)
        #expect(viewport.attach(owner: UUID(), scope: 1, targets: full) == nil)
    }
}

@MainActor
@Suite("Downloads playback check ownership")
struct DownloadPlaybackPreparationTests {
    @Test func cancelledCheckCannotOpenOrRetireAReplacementCheck() async throws {
        let preparation = DownloadPlaybackPreparation()
        let oldGate = Gate(), replacementGate = Gate()
        defer { oldGate.release(); replacementGate.release() }
        let title = "Northern Pass · S02E03"
        var opened: [UUID] = []
        let old = try #require(preparation.start(title: title, dataGeneration: 4) { attempt in
            await oldGate.hold()
            guard preparation.owns(attempt, dataGeneration: 4) else { return }
            opened.append(attempt.id)
        })
        try await oldGate.waitForEntry()
        let oldAttempt = try #require(preparation.active)
        #expect(oldAttempt.title == title)
        #expect(preparation.start(title: "Another title", dataGeneration: 4) { _ in
            Issue.record("Concurrent playback checks must not enter")
        } == nil)

        preparation.cancel(id: oldAttempt.id)
        #expect(preparation.active == nil && old.isCancelled)
        let replacement = try #require(preparation.start(title: title, dataGeneration: 4) { attempt in
            await replacementGate.hold()
            guard preparation.owns(attempt, dataGeneration: 4) else { return }
            opened.append(attempt.id)
        })
        let newAttempt = try #require(preparation.active)
        try await replacementGate.waitForEntry()
        preparation.cancel(id: oldAttempt.id)
        oldGate.release()
        await old.value
        #expect(preparation.active == newAttempt && !replacement.isCancelled)
        #expect(opened.isEmpty)
        replacementGate.release()
        await replacement.value
        #expect(opened == [newAttempt.id] && preparation.active == nil)
    }

    @Test func resetInvalidatesTheOldGenerationBeforePresentationObserversRun() async throws {
        let preparation = DownloadPlaybackPreparation()
        let gate = Gate()
        defer { gate.release() }
        var generation: UInt64 = 4
        var published = false
        let worker = try #require(preparation.start(title: "Northern Pass", dataGeneration: generation) { attempt in
            await gate.hold()
            published = preparation.owns(attempt, dataGeneration: generation)
        })
        try await gate.waitForEntry()
        preparation.cancelIfStale(dataGeneration: generation)
        #expect(!worker.isCancelled)
        generation += 1
        // Simulate the reply racing the SwiftUI reset observer.
        gate.release()
        await worker.value
        #expect(!published && preparation.active == nil)
        let fresh = try #require(preparation.start(title: "New catalog", dataGeneration: generation) { _ in
            Issue.record("Invalidated scheduled operation must not enter")
        })
        preparation.cancelIfStale(dataGeneration: generation + 1)
        await fresh.value
        #expect(preparation.active == nil && fresh.isCancelled)
    }

    @MainActor
    private final class Gate {
        private var ready = false
        private var continuation: CheckedContinuation<Void, Never>?

        func hold() async {
            if !ready { await withCheckedContinuation { continuation = $0 } }
        }

        func waitForEntry() async throws {
            for _ in 0..<300 {
                if continuation != nil { return }
                try await Task.sleep(for: .milliseconds(5))
            }
            throw URLError(.timedOut)
        }

        func release() {
            ready = true
            continuation?.resume()
            continuation = nil
        }
    }
}
