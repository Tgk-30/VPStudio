#if canImport(UIKit)
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// A secret store in which a read can be held (it has its answer and does not give it yet) or refused.
actor HeldSecretStore: SecretStore {
    final class Hold: Sendable {
        private let reached = AsyncStream<Void>.makeStream(), letGo = AsyncStream<Void>.makeStream()
        let fails: Bool
        init(fails: Bool) { self.fails = fails }
        func untilReached() async { for await _ in reached.stream { return } }
        func release() { letGo.continuation.yield() }
        fileprivate func wait() async {
            reached.continuation.yield()
            for await _ in letGo.stream { return }
        }
    }

    private let inner = TestSecretStore()
    private var holds: [String: [Hold]] = [:]
    private var refused: Set<String> = []
    private(set) var saves = 0, refusals = 0

    func holdNextRead(of key: String = SettingsKeys.traktClientId, thenFails: Bool = false) -> Hold {
        let hold = Hold(fails: thenFails)
        holds[SecretKey.setting(key), default: []].append(hold)
        return hold
    }
    func refuseReads(of keys: Set<String>) { refused = Set(keys.map { SecretKey.setting($0) }) }
    /// What is really kept, also while reads are refused.
    func kept(_ key: String) async throws -> String? { try await inner.getSecret(for: SecretKey.setting(key)) }

    func getSecret(for key: String) async throws -> String? {
        let value = try await inner.getSecret(for: key)
        if refused.contains(key) {
            refusals += 1
            throw SecretStoreError.invalidSecretData
        }
        if let hold = holds[key]?.first {
            holds[key]?.removeFirst()
            await hold.wait()
            if hold.fails { throw SecretStoreError.invalidSecretData }
        }
        return value
    }
    func setSecret(_ secret: String, for key: String) async throws {
        saves += 1
        try await inner.setSecret(secret, for: key)
    }
    func deleteSecret(for key: String) async throws {
        saves += 1
        try await inner.deleteSecret(for: key)
    }
    func deleteAllSecrets() async throws { try await inner.deleteAllSecrets() }
}

/// The page saves what changes on it, so what it could not read must neither be shown as empty nor saved.
@Suite("Trakt settings that cannot be read", .serialized)
@MainActor
struct UnreadableTraktPageTests {
    private static let clientID = "fixture-client-first", secret = "fixture-secret-first"

    @MainActor private struct Page {
        let state: AppState
        let store: HeldSecretStore
        let live: SwiftUIViewDiagnosticHost.LiveHost

        /// The text of the fields themselves: a secret is read out as dots.
        func fieldTexts() -> [String] {
            func fields(_ view: UIView) -> [UITextField] {
                ((view as? UITextField).map { [$0] } ?? []) + view.subviews.flatMap { fields($0) }
            }
            return fields(live.rootView).compactMap { $0.text }
        }
        func value(_ name: String) -> String? {
            SwiftUIViewDiagnosticHost.elements(live.rootView).first { $0.accessibilityLabel == name }?.accessibilityValue
        }
        func says(_ words: String) -> Bool { live.accessibleText().contains { $0.contains(words) } }
        func reload() { NotificationCenter.default.post(name: .settingsDidChange, object: nil) }
    }

    /// Folders on, the other lists off, an own client ID and secret, signed in.
    private func open() async throws -> Page {
        let store = HeldSecretStore(), database = try await UnreadableChoiceTests.database()
        let state = IsolatedAppState.make(database: database, secretStore: store)
        let settings = state.settingsManager
        try await settings.setString(key: SettingsKeys.traktClientId, value: Self.clientID)
        try await settings.setString(key: SettingsKeys.traktClientSecret, value: Self.secret)
        try await settings.setTraktTokenPair(accessToken: "token", refreshToken: "refresh")
        for key in [SettingsKeys.traktSyncWatchlist, SettingsKeys.traktSyncHistory, SettingsKeys.traktSyncRatings] {
            try await settings.setBool(key: key, value: false)
        }
        try await settings.setBool(key: SettingsKeys.traktSyncFolders, value: true)
        let page = Page(state: state, store: store, live: SwiftUIViewDiagnosticHost.LiveHost(
            NavigationStack { TraktSettingsView(initialShowAdvanced: true) }.environment(state), width: 900, height: 2_200))
        let loaded = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) {
            page.fieldTexts().contains(Self.clientID) && page.value(folders) != nil && page.value(folders) != page.value(ratings)
                && page.says("Sync Now")
        }
        try #require(loaded, "\(page.live.accessibleText())")
        return page
    }
    private let folders = "Sync Folders as Trakt Lists", ratings = "Sync Ratings", history = "Sync Watch History"

    @Test(.timeLimit(.minutes(2)), arguments: [
        SettingsKeys.traktSyncFolders, SettingsKeys.traktClientId, SettingsKeys.traktClientSecret
    ])
    func whatCannotBeReadStaysAsItIsShown(key: String) async throws {
        let page = try await open(), database = page.state.database
        defer { page.live.close() }
        let on = page.value(folders)
        try await database.writeInTransaction { try $0.execute(sql: UnreadableSetting.away(key)) }
        try await database.setSetting(key: SettingsKeys.traktSyncRatings, value: "1")
        page.reload()
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) { page.value(ratings) == on })
        // Longer than the page waits before it saves a typed text.
        try await Task.sleep(for: .seconds(1))
        #expect(page.value(folders) == on)
        #expect(page.fieldTexts().contains(Self.clientID) && page.fieldTexts().contains(Self.secret))
        try await database.writeInTransaction { try $0.execute(sql: UnreadableSetting.back) }
        let settings = page.state.settingsManager
        #expect(try await settings.getBool(key: SettingsKeys.traktSyncFolders))
        #expect(try await settings.getString(key: SettingsKeys.traktClientId) == Self.clientID)
        #expect(try await settings.getString(key: SettingsKeys.traktClientSecret) == Self.secret)
    }

    /// Two reloads at once. The first to end once let the page save what the second could not read: nothing.
    @Test(.timeLimit(.minutes(2)))
    func aFailedReadBesideAnotherReloadDeletesNothing() async throws {
        let page = try await open()
        defer { page.live.close() }
        let first = await page.store.holdNextRead()
        page.reload()
        await first.untilReached()
        let second = await page.store.holdNextRead(thenFails: true)
        page.reload()
        await second.untilReached()
        first.release()
        try await Task.sleep(for: .milliseconds(300))
        second.release()
        try await Task.sleep(for: .seconds(1))
        #expect(page.fieldTexts().contains(Self.clientID))
        #expect(try await page.state.settingsManager.getString(key: SettingsKeys.traktClientId) == Self.clientID)
    }

    @Test(.timeLimit(.minutes(2)))
    func anOlderReloadDoesNotBringBackAnOldValue() async throws {
        let page = try await open(), settings = page.state.settingsManager, newer = "fixture-client-second"
        defer { page.live.close() }
        let older = await page.store.holdNextRead()
        page.reload()
        await older.untilReached()
        try await settings.setString(key: SettingsKeys.traktClientId, value: newer)
        page.reload()
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) { page.fieldTexts().contains(newer) })
        older.release()
        try await Task.sleep(for: .seconds(1))
        #expect(page.fieldTexts().contains(newer))
        #expect(try await settings.getString(key: SettingsKeys.traktClientId) == newer)
    }

    /// The viewer's own change counts at any moment, also while the page reads.
    @Test(.timeLimit(.minutes(2)))
    func aSwitchPressedDuringAReloadIsSaved() async throws {
        let page = try await open(), settings = page.state.settingsManager
        defer { page.live.close() }
        let reload = await page.store.holdNextRead()
        page.reload()
        await reload.untilReached()
        #expect(page.live.activate(history))
        try await Task.sleep(for: .milliseconds(300))
        reload.release()
        try await Task.sleep(for: .seconds(1))
        #expect(try await settings.getBool(key: SettingsKeys.traktSyncHistory))
        #expect(page.value(history) == page.value(folders))
    }

    /// What the page has read is not a change by the viewer.
    @Test(.timeLimit(.minutes(2)))
    func openingThePageSavesNothing() async throws {
        let page = try await open()
        defer { page.live.close() }
        let saves = await page.store.saves
        try await Task.sleep(for: .seconds(1))
        #expect(await page.store.saves == saves)
        // Written past the page, and read by it: again nothing to save.
        try await page.state.settingsManager.setString(key: SettingsKeys.traktClientId, value: "fixture-client-second")
        let written = await page.store.saves
        page.reload()
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) {
            page.fieldTexts().contains("fixture-client-second")
        })
        try await Task.sleep(for: .seconds(1))
        #expect(await page.store.saves == written)
    }

    /// The player reports nothing until the viewer has switched it on, and the page shows that. Opening it saves nothing.
    @Test(.timeLimit(.minutes(2)))
    func autoScrobbleThatWasNeverSetIsShownAsOff() async throws {
        let database = try await UnreadableChoiceTests.database(), key = SettingsKeys.traktAutoScrobble
        // Set apart from the others, so that it shows when the page has read them.
        try await database.setSetting(key: SettingsKeys.traktSyncRatings, value: "0")
        let live = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { TraktSettingsView() }
            .environment(IsolatedAppState.make(database: database)), width: 900, height: 1_800)
        defer { live.close() }
        func value(_ name: String) -> String? {
            SwiftUIViewDiagnosticHost.elements(live.rootView).first { $0.accessibilityLabel == name }?.accessibilityValue
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) {
            value(ratings) != nil && value(ratings) != value(history)
        })
        try await Task.sleep(for: .seconds(1))
        #expect(value("Auto-Scrobble") == value(ratings))
        #expect(try await database.getSetting(key: key) == nil)
        // Switched on by the viewer, it is saved and shown.
        #expect(live.activate("Auto-Scrobble"))
        try await Task.sleep(for: .seconds(1))
        #expect(try await database.getSetting(key: key) == "1")
        #expect(value("Auto-Scrobble") == value(history))
    }

    @Test(.timeLimit(.minutes(2)))
    func thePageSaysWhatAutoScrobbleDoesWithAFinishedFilm() async throws {
        let page = try await open()
        defer { page.live.close() }
        #expect(page.says("even when Sync Watch History is off"), "\(page.live.accessibleText())")
    }

    /// Not only "1 error(s)".
    @Test(.timeLimit(.minutes(2)))
    func syncNowSaysThatASwitchCouldNotBeRead() async throws {
        let page = try await open(), database = page.state.database
        defer { page.live.close() }
        // Nothing is left that would go out.
        try await database.setSetting(key: SettingsKeys.traktSyncFolders, value: "0")
        try await database.writeInTransaction { try $0.execute(sql: UnreadableSetting.away(SettingsKeys.traktSyncHistory)) }
        #expect(page.live.activate("Sync Now"))
        let said = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) { page.says("couldn’t read every Trakt switch") }
        #expect(said, "\(page.live.accessibleText())")
    }
}
#endif
