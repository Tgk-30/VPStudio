import Foundation
import os
import SwiftUI
import Testing
@testable import VPStudio

/// One saved setting that cannot be read, while all others can be read and everything can be saved.
enum UnreadableSetting {
    static func away(_ key: String) -> String {
        """
        ALTER TABLE app_settings RENAME TO fixture_settings;
        CREATE VIEW app_settings AS SELECT key, CASE WHEN key = '\(key)'
            THEN abs(-9223372036854775807 - length(key) / length(key)) ELSE value END AS value FROM fixture_settings;
        CREATE TRIGGER fixture_save INSTEAD OF INSERT ON app_settings BEGIN
            INSERT OR REPLACE INTO fixture_settings (key, value) VALUES (new.key, new.value); END;
        """
    }
    static let back = "DROP VIEW app_settings; ALTER TABLE fixture_settings RENAME TO app_settings;"
}

/// A switch that says "do not send" and cannot be read is not a switch that is on.
@Suite("A sync switch that cannot be read", .serialized)
@MainActor
struct UnreadableSwitchTests {
    nonisolated private static let paths = [
        SettingsKeys.traktSyncWatchlist: "/sync/watchlist",
        SettingsKeys.traktSyncHistory: "/sync/history",
        SettingsKeys.traktSyncRatings: "/sync/ratings"
    ]
    nonisolated private static let switches = [
        SettingsKeys.traktSyncWatchlist, SettingsKeys.traktSyncHistory, SettingsKeys.traktSyncRatings
    ]
    private static let earlier = "2025-01-01T00:00:00Z"

    /// Every request that went out, in order. The service answers all of them.
    private final class Sent: Sendable {
        private let requests = OSAllocatedUnfairLock<[(method: String, path: String)]>(initialState: [])
        var all: [String] { requests.withLock { $0.map { $0.path } } }
        var changes: [String] { requests.withLock { $0.filter { $0.method == "POST" }.map { $0.path } } }

        func session() -> URLSession {
            URLProtocolHarness.makeSession { [self] request in
                let url = try #require(request.url), isChange = request.httpMethod == "POST"
                requests.withLock { $0.append((request.httpMethod ?? "GET", url.path)) }
                let body = !isChange ? "[]" : url.path.contains("scrobble") ? #"{"id":1,"action":"scrobble"}"#
                    : #"{"added":{"movies":1,"shows":0,"episodes":0}}"#
                return (try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)), Data(body.utf8))
            }
        }
    }

    /// A film on the watchlist, one that was seen and one that was rated, none of them sent yet.
    private static func library(_ saved: [String: Bool]) async throws -> (DatabaseManager, SettingsManager) {
        let database = try await UnreadableChoiceTests.database()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        for (key, value) in saved { try await settings.setBool(key: key, value: value) }
        try await settings.setString(key: SettingsKeys.traktLastSyncDate, value: earlier)
        try await database.addToLibrary(UserLibraryEntry(id: UUID().uuidString, mediaId: "tt1160419",
            folderId: LibraryFolder.systemFolderID(for: .watchlist), listType: .watchlist, addedAt: Date()))
        try await database.saveWatchHistory(WatchHistory(id: UUID().uuidString, mediaId: "tt7654321", title: "Seen",
            progress: 0, duration: 0, watchedAt: Date().addingTimeInterval(-86_400), isCompleted: true))
        try await database.saveTasteEvent(TasteEvent(userId: "default", mediaId: "tt0816692", eventType: .rated,
            feedbackScale: .oneToTen, feedbackValue: 9, source: .manual))
        return (database, settings)
    }

    private static func sync(_ database: DatabaseManager, _ settings: SettingsManager, _ sent: Sent) async
        -> TraktSyncOrchestrator.SyncResult {
        let service = TraktSyncService(clientId: "test-client", clientSecret: "test-secret", session: sent.session())
        await service.setTokens(access: "token", refresh: "refresh")
        return await TraktSyncOrchestrator(traktService: service, database: database, settingsManager: settings).sync()
    }

    /// The viewer switched all three off. One of the switches cannot be read.
    @Test(.timeLimit(.minutes(1)), arguments: switches)
    func nothingGoesOutUntilTheSwitchIsReadAgain(key: String) async throws {
        let (database, settings) = try await Self.library(Dictionary(uniqueKeysWithValues: Self.switches.map { ($0, false) }))
        try await database.writeInTransaction { try $0.execute(sql: UnreadableSetting.away(key)) }
        await #expect(throws: (any Error).self) { _ = try await settings.getBool(key: key, default: true) }
        let sent = Sent()
        let result = await Self.sync(database, settings, sent)
        #expect(sent.all.isEmpty, "\(sent.all)")
        // Not "Everything is up to date", and not a sync that took place.
        #expect(result.errors.count == 1, "\(result.errors)")
        #expect(try await settings.getString(key: SettingsKeys.traktLastSyncDate) == Self.earlier)

        // What waited goes once the switch can be read, if it is on.
        try await database.writeInTransaction { try $0.execute(sql: UnreadableSetting.back) }
        try await settings.setBool(key: key, value: true)
        let next = await Self.sync(database, settings, sent)
        let path = try #require(Self.paths[key])
        #expect(sent.changes == [path])
        #expect(!next.hasErrors, "\(next.errors)")
        #expect(try await settings.getString(key: SettingsKeys.traktLastSyncDate) != Self.earlier)
    }

    @Test(.timeLimit(.minutes(1)))
    func theSwitchesThatCanBeReadStillCount() async throws {
        let (database, settings) = try await Self.library([SettingsKeys.traktSyncWatchlist: false,
            SettingsKeys.traktSyncHistory: false, SettingsKeys.traktSyncRatings: true])
        try await database.writeInTransaction { try $0.execute(sql: UnreadableSetting.away(SettingsKeys.traktSyncWatchlist)) }
        let sent = Sent()
        let result = await Self.sync(database, settings, sent)
        #expect(sent.changes == ["/sync/ratings"])
        #expect(!sent.all.contains { $0.contains("watchlist") }, "\(sent.all)")
        #expect(result.errors.count == 1, "\(result.errors)")
    }

    /// As today: a viewer who never touched the switches syncs all three.
    @Test(.timeLimit(.minutes(1)))
    func neverSetIsOn() async throws {
        let (database, settings) = try await Self.library([:])
        let sent = Sent()
        let result = await Self.sync(database, settings, sent)
        #expect(Set(sent.changes) == Set(Self.paths.values))
        #expect(!result.hasErrors, "\(result.errors)")
    }

    /// The end of a film: with the history switch off, or not to be read, the film does not go to the history.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func theEndOfAFilmIsNotSentWhileTheSwitchCannotBeRead(isReadable: Bool) async throws {
        let database = try await UnreadableChoiceTests.database(), secrets = TestSecretStore()
        let settings = SettingsManager(database: database, secretStore: secrets)
        try await settings.setBool(key: SettingsKeys.traktAutoScrobble, value: true)
        try await settings.setString(key: SettingsKeys.traktClientId, value: "test-client")
        try await settings.setString(key: SettingsKeys.traktClientSecret, value: "test-secret")
        try await settings.setTraktTokenPair(accessToken: "token", refreshToken: "refresh")
        // Control: the same film with the switch readable and on.
        try await settings.setBool(key: SettingsKeys.traktSyncHistory, value: isReadable)
        if !isReadable {
            try await database.writeInTransaction { try $0.execute(sql: UnreadableSetting.away(SettingsKeys.traktSyncHistory)) }
        }
        let sent = Sent()
        let coordinator = ScrobbleCoordinator(settingsManager: settings, secretStore: secrets, session: sent.session())
        await coordinator.startPlayback(mediaId: "tt7654321", mediaType: .movie, progress: 0)
        await coordinator.stopPlayback(progress: 95)
        #expect(sent.all == ["/scrobble/start", "/scrobble/stop"] + (isReadable ? ["/sync/history"] : []))
    }

    #if canImport(UIKit)
    /// The page saves every change of a switch, so a failed read must not change one.
    @Test(.timeLimit(.minutes(2)))
    func thePageDoesNotTurnASwitchOnThatItCannotRead() async throws {
        let database = try await UnreadableChoiceTests.database()
        let state = IsolatedAppState.make(database: database)
        try await database.setSetting(key: SettingsKeys.traktSyncHistory, value: "0")
        let live = SwiftUIViewDiagnosticHost.LiveHost(
            NavigationStack { TraktSettingsView() }.environment(state), width: 900, height: 1_800)
        defer { live.close() }
        func shown(_ name: String) -> String? {
            SwiftUIViewDiagnosticHost.elements(live.rootView).first { $0.accessibilityLabel == name }?.accessibilityValue
        }
        let history = "Sync Watch History", ratings = "Sync Ratings"
        let loaded = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) {
            shown(history) != nil && shown(history) != shown(ratings)
        }
        try #require(loaded, "\(String(describing: shown(history))) \(String(describing: shown(ratings)))")
        let off = shown(history)

        try await database.writeInTransaction { try $0.execute(sql: UnreadableSetting.away(SettingsKeys.traktSyncHistory)) }
        // The page reads this one after the history: once it shows as off, the reload got past both.
        try await database.setSetting(key: SettingsKeys.traktSyncRatings, value: "0")
        NotificationCenter.default.post(name: .settingsDidChange, object: nil)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) { shown(ratings) == off })
        try await Task.sleep(for: .milliseconds(300))
        #expect(shown(history) == off)
        try await database.writeInTransaction { try $0.execute(sql: UnreadableSetting.back) }
        #expect(try await database.getSetting(key: SettingsKeys.traktSyncHistory) == "0")
    }
    #endif
}
