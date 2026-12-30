import Foundation
import Testing
#if os(visionOS)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@MainActor
@Suite("Search Resume replacement sources", .serialized)
struct SearchResumeSourceRecoveryTests {
    @Test func aMissingDownloadCanRevealSourcesWithoutConsumingItsCheckpoint() async throws {
        let fixture = try await SearchReplacementFixture()
        let selection = try await fixture.selection()
        let fence = ResumeHistoryCommitFence()
        do {
            _ = try await fixture.app.resolveContinueWatchingSession(history: selection.history, preview: selection.destination,
                requiresCurrentCheckpoint: true, historyCommitFence: fence)
            Issue.record("The recorded copy is deliberately absent")
        } catch {
            #expect(error as? ContinueWatchingResumeError == .savedDownloadUnavailable)
        }
        try #require(fence.isConfirmed)
        let recovery = try fixture.recovery(selection)
        let destination = try await recovery.confirmedDestination(spotlight: fixture.item, in: fixture.db,
            afterWrites: fixture.app.playbackCheckpointQueue, ownsRequest: { true })
        #expect(destination == fixture.item)
        #expect(try await fixture.selection() == selection)
        #expect(fixture.app.activePlayerSession == nil)
    }

    @Test func onlySavedCopyFailuresOfferReplacementSources() async throws {
        let fixture = try await SearchReplacementFixture()
        let selection = try await fixture.selection()
        let scope = fixture.scope(query: fixture.item.title)
        let sourceErrors: [ContinueWatchingResumeError] = [
            .savedDownloadUnavailable, .savedSourceUnavailable, .readyLinkTimedOut, .playbackModeUnavailable(.apple),
        ]
        for error in sourceErrors {
            #expect(SearchSpotlightResumeSourceRecovery(error: error, selection: selection, scope: scope) != nil)
        }
        let confirmationErrors: [ContinueWatchingResumeError] = [
            .checkpointChanged, .checkpointUnconfirmed, .historyUnavailable, .downloadLibraryUnavailable, .playbackSettingsUnavailable,
        ]
        for error in confirmationErrors {
            #expect(SearchSpotlightResumeSourceRecovery(error: error, selection: selection, scope: scope) == nil)
        }
        let recovery = try fixture.recovery(selection)
        #expect(recovery.matches(selection: selection, scope: scope))
        #expect(!recovery.matches(selection: selection, scope: fixture.scope(query: fixture.item.title, generation: 9)))
        #expect(!recovery.matches(selection: nil, scope: scope))
    }

    @Test(arguments: [false, true])
    func anAlreadySubmittedCheckpointCanRetireTheOldSourceAction(leaveSearch: Bool) async throws {
        let fixture = try await SearchReplacementFixture()
        let selection = try await fixture.selection()
        let recovery = try fixture.recovery(selection)
        let hold = SearchReplacementWriteHold()
        defer { Task { await hold.release() } }
        let queue = fixture.app.playbackCheckpointQueue
        let pending = queue.enqueue(checkpoint: .init(mediaID: fixture.item.id, episodeID: nil)) {
            await hold.wait()
            do {
                try await fixture.save(position: 315, time: selection.history.watchedAt.addingTimeInterval(90))
            } catch { Issue.record("Failed to update the fixture checkpoint: \(error)") }
        }
        var isCurrent = true
        var entered = false
        var finished = false
        let checking = Task {
            defer { finished = true }
            return try await recovery.confirmedDestination(spotlight: fixture.item, in: fixture.db, afterWrites: queue) {
                entered = true
                return isCurrent
            }
        }
        defer { checking.cancel() }
        let deadline = ContinuousClock.now + .seconds(3)
        while !entered && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(entered)
        #expect(!finished)
        isCurrent = !leaveSearch
        await hold.release()
        await pending.value
        if leaveSearch {
            await #expect(throws: CancellationError.self) { _ = try await checking.value }
        } else {
            await #expect(throws: ContinueWatchingResumeError.checkpointChanged) { _ = try await checking.value }
        }
        #expect(try await fixture.selection().position == 315)
        #expect(fixture.app.activePlayerSession == nil)
    }

    @Test func exactEpisodeRecoveryDoesNotNavigateToTheNewerSibling() async throws {
        let fixture = try await SearchReplacementFixture(type: .series)
        let titleQuery = fixture.item.title
        let episodeQuery = "\(titleQuery) S02E04"
        let original = try await fixture.selection(query: titleQuery)
        let explicit = try await fixture.selection(query: episodeQuery)
        let latestEpisode = try fixture.recovery(original, query: titleQuery)
        let exactEpisode = try fixture.recovery(explicit, query: episodeQuery)
        try await fixture.save(position: 184, time: original.history.watchedAt.addingTimeInterval(90), episodeID: "s2e5")
        let queue = fixture.app.playbackCheckpointQueue
        await #expect(throws: ContinueWatchingResumeError.checkpointChanged) {
            _ = try await latestEpisode.confirmedDestination(spotlight: fixture.item, in: fixture.db,
                afterWrites: queue, ownsRequest: { true })
        }
        let destination = try await exactEpisode.confirmedDestination(spotlight: fixture.item, in: fixture.db,
            afterWrites: queue, ownsRequest: { true })
        #expect(destination.episodeId == "s2e4")
        #expect(destination.seasonNumber == 2 && destination.episodeNumber == 4)
        #expect(fixture.app.activePlayerSession == nil)
    }

    @Test func bothSearchCardLayoutsUseTheSourceOnlyRoute() throws {
        let repo = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(contentsOf: repo.appendingPathComponent("VPStudio/Views/Windows/Search/SearchView.swift"), encoding: .utf8)
        let action = try #require(source.range(of: "private func openSpotlightResumeSources("))
        let end = try #require(source.range(of: "private func verifiedSpotlightResume(", range: action.upperBound..<source.endIndex))
        let body = source[action.lowerBound..<end.lowerBound]
        #expect(body.contains("await recovery.confirmedDestination"))
        #expect(body.contains("guard ownsRecovery() else { return }"))
        #expect(body.contains("openDetail(for: destination, action: .chooseSources)"))
        #expect(!body.contains("Session(request)"))
        #expect(!body.contains("presentPlayerWindow"))
        #expect(source.contains("onChooseSources: chooseResumeSources"))
        #expect(source.contains("onChooseResumeSources: chooseResumeSources"))
        #expect(source.contains("offersResumeSourceRecovery: chooseResumeSources != nil"))
    }

    #if os(visionOS)
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func chooseSourcesFitsBothTextSizesAndTheCheckingState(size: DynamicTypeSize) async throws {
        let fixture = try await SearchReplacementFixture()
        let selection = try await fixture.selection()
        let width: CGFloat = size.isAccessibilitySize ? 380 : 640
        let error = ContinueWatchingResumeError.savedDownloadUnavailable.localizedDescription
        func render(_ label: String, opening: Bool, allowsSources: Bool) throws -> UIImage {
            let view = SearchSpotlightResumeRow(selection: selection, isOpening: opening, error: error,
                onResume: { Issue.record("Render invoked Resume") }, onCancel: { Issue.record("Render invoked Cancel") },
                onChooseSources: allowsSources ? { Issue.record("Render invoked Choose Sources") } : nil)
                .frame(width: width).padding(20).background(VPColor.abyss)
                .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            if let path = ProcessInfo.processInfo.environment["VPSTUDIO_SEARCH_SOURCE_RECOVERY_RENDER"] {
                let url = URL(fileURLWithPath: path).appendingPathComponent("\(label)-\(size.isAccessibilitySize ? "largest" : "standard").png")
                try #require(image.pngData()).write(to: url)
            }
            return image
        }
        let errorOnly = try render("message-only", opening: false, allowsSources: false)
        let recovery = try render("choose-sources", opening: false, allowsSources: true)
        let checking = try render("checking-sources", opening: true, allowsSources: true)
        #expect(recovery.size.width == errorOnly.size.width && recovery.size.height > errorOnly.size.height)
        #expect(checking.size == recovery.size)
    }
    #endif
}

@MainActor
private struct SearchReplacementFixture {
    let db: DatabaseManager
    let app: AppState
    let item: MediaPreview

    init(type: MediaType = .movie) async throws {
        let item = MediaPreview(id: "\(type.rawValue)-omdb-tt1000902", type: type, title: "After the Tide")
        let db = try DatabaseManager(inMemoryNamed: "search-replacement-\(UUID())")
        try await db.migrate()
        try await db.saveMediaItem(.init(id: item.id, type: item.type, title: item.title))
        self.item = item
        self.db = db
        app = AppState(database: db, secretStore: TestSecretStore())
        try await save(position: 167.5, time: Date(timeIntervalSince1970: 1_765_000_000),
                       episodeID: type == .series ? "s2e4" : nil)
    }

    func save(position: TimeInterval, time: Date, episodeID: String? = nil) async throws {
        try await db.saveWatchHistory(.init(id: "tide-\(episodeID ?? "movie")", mediaId: item.id,
            episodeId: episodeID, title: item.title, progress: position, duration: 3_600,
            downloadedCopyFingerprint: String(repeating: "a", count: 64), watchedAt: time, isCompleted: false))
    }

    func selection(query: String? = nil) async throws -> SearchSpotlightResume {
        try #require(try await SearchSpotlightResume.load(spotlight: item, query: query ?? item.title, database: db))
    }

    func recovery(_ selection: SearchSpotlightResume, query: String? = nil) throws -> SearchSpotlightResumeSourceRecovery {
        try #require(SearchSpotlightResumeSourceRecovery(error: .savedDownloadUnavailable, selection: selection,
            scope: scope(query: query ?? item.title)))
    }

    func scope(query: String, generation: Int = 2) -> SearchSpotlightResumeWorkspace.Request {
        SearchSpotlightResumeWorkspace().request(for: .init(resultID: item.id, query: query, searchGeneration: generation,
            dataGeneration: app.dataMutationGeneration))
    }
}

private actor SearchReplacementWriteHold {
    private var released = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        guard !released else { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}
