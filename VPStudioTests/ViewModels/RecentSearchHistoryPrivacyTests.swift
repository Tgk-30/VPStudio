import Foundation
import Testing
@testable import VPStudio

@Suite("Recent search history privacy", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct RecentSearchHistoryPrivacyTests {
    @Test func browserDisappearanceRequiresFreshAuthorityWithoutWritingTheList() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let view = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Search/SearchView.swift"), encoding: .utf8)
        let end = try #require(view.range(of: ".onChange(of: searchResultIDsForQAAutoOpen)"))
        let start = try #require(view.range(of: ".onDisappear {", options: .backwards, range: view.startIndex..<end.lowerBound))
        let teardown = view[start.lowerBound..<end.lowerBound]
        #expect(teardown.contains("hasHydratedRecentSearches = false"))
        #expect(!teardown.contains("saveRecentSearches"))
        #expect(view.contains("hasHydratedRecentSearches ? viewModel.recentSearchHistoryAccess : .checking"))
    }

    @Test func guestDoesNotReadOrAppendTheOwnersSearchesAndOrdinaryModeRestoresThem() async throws {
        let settings = try await makeSettings()
        try await settings.setString(key: SettingsKeys.recentSearches, value: "[\"Personal search\"]")
        let model = SearchViewModel()
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        await model.loadRecentSearchesAndAwait(from: settings)
        #expect(model.recentSearchHistoryAccess == .guest && model.recentSearches.isEmpty)
        #expect(try await settings.recentSearchHistorySnapshot() == .guest)

        model.recordRecentSearch("Guest-only search", using: settings)
        #expect(model.saveRecentSearches(to: settings) == nil)
        #expect(try await !settings.saveRecentSearchHistory("[\"Guest-only search\"]", authority: nil))
        #expect(try await settings.getString(key: SettingsKeys.recentSearches) == "[\"Personal search\"]")

        model.invalidateRecentSearchPrivacy()
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: false)
        await model.loadRecentSearchesAndAwait(from: settings)
        #expect(model.recentSearchHistoryAccess == .available && model.recentSearches == ["Personal search"])
        model.addRecentSearch("Ordinary search")
        await model.saveRecentSearches(to: settings)?.value
        let reopened = SearchViewModel()
        await reopened.loadRecentSearchesAndAwait(from: settings)
        #expect(reopened.recentSearches == ["Ordinary search", "Personal search"])
    }

    @Test func oldAuthorizationsCannotWriteEvenAfterGuestModeTurnsOff() async throws {
        let settings = try await makeSettings()
        let initial = try await settings.recentSearchHistorySnapshot()
        #expect(initial == .available(json: nil, authority: nil))
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: false)
        #expect(try await settings.recentSearchHistorySnapshot() == initial)

        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: false)
        let reopened = try await settings.recentSearchHistorySnapshot()
        guard case .available(nil, let newAuthority) = reopened else {
            Issue.record("Expected the ordinary history with a renewed authority.")
            return
        }
        try #require(newAuthority != nil)
        #expect(try await !settings.saveRecentSearchHistory("[\"Stale write\"]", authority: nil))
        #expect(try await settings.recentSearchHistorySnapshot() == reopened)
        #expect(try await settings.saveRecentSearchHistory("[\"Fresh write\"]", authority: newAuthority))
    }

    @Test func refusingAStaleVisibleEditReturnsTheWorkspaceToGuest() async throws {
        let settings = try await makeSettings()
        try await settings.setString(key: SettingsKeys.recentSearches, value: "[\"Owner\"]")
        let model = SearchViewModel()
        await model.loadRecentSearchesAndAwait(from: settings)
        // The real settings write commits before Explore's notification handler.
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        model.addRecentSearch("Stale visible edit")
        await model.saveRecentSearches(to: settings)?.value
        #expect(model.recentSearchHistoryAccess == .guest && model.recentSearches.isEmpty)
        #expect(try await settings.getString(key: SettingsKeys.recentSearches) == "[\"Owner\"]")
    }

    @Test func delayedOrdinaryReadCannotExposeHistoryAfterSwitchingToGuest() async throws {
        let settings = try await makeSettings()
        try await settings.setString(key: SettingsKeys.recentSearches, value: "[\"Do not expose\"]")
        let held = HeldSettings(settings, holding: .read)
        let model = SearchViewModel()
        let old = Task { await model.loadRecentSearchesAndAwait(from: held) }
        await held.waitForHold()
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        model.invalidateRecentSearchPrivacy()
        await model.loadRecentSearchesAndAwait(from: settings)
        await held.release()
        await old.value
        #expect(model.recentSearchHistoryAccess == .guest && model.recentSearches.isEmpty)
    }

    @Test func browserReopeningDoesNotReadOldTermsWhileAnEditIsCommitting() async throws {
        let settings = try await makeSettings()
        try await settings.setString(key: SettingsKeys.recentSearches, value: "[\"Remove me\",\"Keep me\"]")
        let held = HeldSettings(settings, holding: .save)
        let model = SearchViewModel()
        await model.loadRecentSearchesAndAwait(from: held)
        model.removeRecentSearch("Remove me")
        let edit = try #require(model.saveRecentSearches(to: held))
        await held.waitForHold()

        let reopen = Task { await model.loadRecentSearchesAndAwait(from: held) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(await held.reads == 1)
        #expect(model.recentSearches == ["Keep me"])
        await held.release()
        await edit.value
        await reopen.value
        #expect(await held.reads == 2)
        #expect(model.recentSearches == ["Keep me"])
        #expect(try await settings.getString(key: SettingsKeys.recentSearches) == "[\"Keep me\"]")
    }

    @Test func failedEditSurvivesBrowserRecreationAndRetryPersistsIt() async throws {
        let settings = try await makeSettings()
        try await settings.setString(key: SettingsKeys.recentSearches, value: "[\"Old term\",\"Keep this\"]")
        let proxy = HeldSettings(settings, holding: .failSave)
        let model = SearchViewModel()
        await model.loadRecentSearchesAndAwait(from: proxy)
        model.removeRecentSearch("Old term")
        await model.saveRecentSearches(to: proxy)?.value
        #expect(model.recentSearchSaveFailed && model.recentSearches == ["Keep this"])
        let persistedBeforeRetry = try await settings.getString(key: SettingsKeys.recentSearches)
        #expect(persistedBeforeRetry == "[\"Old term\",\"Keep this\"]")

        await proxy.failNextRead()
        await model.loadRecentSearchesAndAwait(from: proxy)
        #expect(model.recentSearchHistoryAccess == .unavailable)
        #expect(model.saveRecentSearches(to: proxy) == nil)
        #expect(model.recentSearches == ["Keep this"])
        await model.loadRecentSearchesAndAwait(from: proxy)
        #expect(model.recentSearchHistoryAccess == .available)
        #expect(model.recentSearchSaveFailed && model.recentSearches == ["Keep this"])
        await model.saveRecentSearches(to: proxy)?.value
        #expect(!model.recentSearchSaveFailed && model.recentSearches == ["Keep this"])
        #expect(try await settings.getString(key: SettingsKeys.recentSearches) == "[\"Keep this\"]")
    }

    private func makeSettings() async throws -> SettingsManager {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        return SettingsManager(database: database, secretStore: TestSecretStore())
    }

    private actor HeldSettings: SearchSettingsStorage {
        enum Point { case read, save, failRead, failSave }
        enum Failure: Error { case denied }
        let settings: SettingsManager
        private var point: Point?
        private var suspended: CheckedContinuation<Void, Never>?
        private var observer: CheckedContinuation<Void, Never>?
        private(set) var reads = 0

        init(_ settings: SettingsManager, holding point: Point) {
            self.settings = settings
            self.point = point
        }

        func recentSearchHistorySnapshot() async throws -> RecentSearchHistorySnapshot {
            reads += 1
            if point == .failRead {
                point = nil
                throw Failure.denied
            }
            let captured = try await settings.recentSearchHistorySnapshot()
            if point == .read { await hold() }
            return captured
        }

        func failNextRead() { point = .failRead }

        func saveRecentSearchHistory(_ json: String, authority: String?) async throws -> Bool {
            if point == .save { await hold() }
            if point == .failSave {
                point = nil
                throw Failure.denied
            }
            return try await settings.saveRecentSearchHistory(json, authority: authority)
        }

        func waitForHold() async {
            guard suspended == nil else { return }
            await withCheckedContinuation { observer = $0 }
        }

        func release() {
            suspended?.resume()
            suspended = nil
        }

        private func hold() async {
            point = nil
            await withCheckedContinuation {
                suspended = $0
                observer?.resume()
                observer = nil
            }
        }
    }
}
