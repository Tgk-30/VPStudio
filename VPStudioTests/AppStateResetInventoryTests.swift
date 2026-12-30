#if os(visionOS)
import Foundation
import GRDB
import Synchronization
import Testing
import UIKit
@testable import VPStudio

@MainActor
@Suite("Reset All Data inventory", .serialized)
struct AppStateResetInventoryTests {
    /// Cancel at secret deletion, after the real filesystem staging but before
    /// any irreversible store is cleared. This is not a UI confirmation test.
    private actor Secrets: SecretStore {
        let cancel: Bool
        private var keys = Set<String>()
        init(cancel: Bool) { self.cancel = cancel }
        func setSecret(_ value: String, for key: String) { keys.insert(key) }
        func getSecret(for key: String) -> String? { keys.contains(key) ? "fixture" : nil }
        func deleteSecret(for key: String) { keys.remove(key) }
        func deleteAllSecrets() throws {
            if cancel { throw CancellationError() }
            keys.removeAll()
        }
    }

    private func inventory(_ database: DatabaseManager) async throws -> [String: Int] {
        try await database.readSnapshot { db in
            let names = try String.fetchAll(db, sql: """
                SELECT name FROM sqlite_master WHERE type = 'table'
                AND name NOT LIKE 'sqlite_%' AND name != 'grdb_migrations'
                """)
            return try Dictionary(uniqueKeysWithValues: names.map { name in
                (name, try Int.fetchOne(db, sql: "SELECT count(*) FROM \(name.quotedDatabaseIdentifier)") ?? -1)
            })
        }
    }

    @Test(arguments: [false, true])
    func resetCommitsOrPreservesTheEntireInventory(cancel: Bool) async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let stores = sandbox.dependencies
        let secrets = Secrets(cancel: cancel)
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let state = AppState(database: database, secretStore: secrets)
        state.resetDependencies = stores

        try await database.saveMediaItem(.init(id: "film", type: .movie, title: "Harbor"))
        try await database.addToLibraryIfMissing(mediaId: "film", listType: .watchlist)
        try await database.saveWatchHistory(.init(id: "progress", mediaId: "film", title: "Harbor",
            progress: 20, duration: 80, watchedAt: .now, isCompleted: false))
        // v24 relies on watch_history's foreign-key cascade, not a separate
        // DELETE. A schema-only inventory would miss a broken cascade.
        let finished = Episode(id: "shore-s01e01", mediaId: "shore", seasonNumber: 1, episodeNumber: 1)
        let next = Episode(id: "shore-s01e02", mediaId: "shore", seasonNumber: 1, episodeNumber: 2)
        try await database.saveMediaItem(.init(id: "shore", type: .series, title: "Shore"))
        try await database.saveEpisodes([next])
        try await database.saveWatchHistory(.init(id: "finished", mediaId: "shore", episodeId: finished.id,
            title: "Shore", progress: 100, duration: 100, watchedAt: .now, isCompleted: true),
            catalogEpisode: finished,
            nextEpisode: .init(episodeId: next.id, seasonNumber: 1, episodeNumber: 2, title: "Low Tide"))
        try await database.saveDownloadTask(.init(mediaId: "film", fileName: "Harbor.mkv"))
        let folder = MediaSource(id: UUID().uuidString, kind: .folder, name: "Harbor", address: nil,
                                 bookmark: Data([1, 2, 3]), requiresAccount: false)
        let sources = MediaSourceStore(database: database, secrets: secrets)
        try await sources.add(folder)
        let server = MediaSource(id: UUID().uuidString, kind: .webDAV, name: "Shelf",
                                 address: "https://127.0.0.1", bookmark: nil, requiresAccount: true)
        try await sources.add(server, account: .init(username: "viewer", password: UUID().uuidString))
        let share = MediaSource(id: UUID().uuidString, kind: .ftp, name: "Films",
                                address: "ftp://127.0.0.1/Films", bookmark: nil, requiresAccount: true)
        try await sources.add(share, account: .init(username: UUID().uuidString, password: UUID().uuidString))
        let cloud = MediaSource(id: UUID().uuidString, kind: .oneDrive, name: "Cloud",
                                address: MediaSource.Kind.oneDrive.cloudOrigin, bookmark: nil, requiresAccount: true)
        let grant = CloudGrant(kind: .oneDrive, clientID: UUID().uuidString, identity: UUID().uuidString,
                               access: UUID().uuidString, refresh: UUID().uuidString, expiry: .distantFuture)
        try await sources.add(cloud, account: grant.account)
        let preferences = [
            SettingsKeys.preferAtmosAudio: "false", SettingsKeys.subtitleFontSize: "36",
            SettingsKeys.audioLanguage: "fr", SettingsKeys.subtitleLanguage: "es",
            SettingsKeys.playerPlaybackMode: PlayerPlaybackMode.apple.rawValue,
            SettingsKeys.networkMode: NetworkMode.offline.rawValue,
            BrowsingExperienceStore.storageKey: BrowsingExperience.simple.rawValue,
            NavigationLanguageStore.key: #"{"language":"fr","follow":false}"#
        ]
        for (key, value) in preferences {
            try await database.setSetting(key: key, value: value)
            try #require(try await database.getSetting(key: key) == value)
        }
        stores.network.mode = .offline
        let before = try await inventory(database)
        // A new persistent table needs an explicit reset decision, even if it
        // starts empty in this scenario.
        let tables: Set<String> = ["media_cache", "episodes", "watch_history", "user_library", "library_folders",
            "download_tasks", "saved_download_subtitles", "app_settings", "debrid_configs", "indexer_configs",
            "user_taste_profiles", "taste_events", "environment_assets", "ai_usage_log", "ai_context_snapshots",
            "trakt_list_mappings", "local_models", "identity_fold_log", "continue_watching_removals",
            "discover_episode_continuations", "media_sources", "source_places"]
        #expect(Set(before.keys) == tables)
        for table in ["media_cache", "episodes", "watch_history", "discover_episode_continuations",
                      "user_library", "download_tasks", "app_settings", "media_sources"] {
            try #require((before[table] ?? 0) > 0, "\(table) was not seeded")
        }

        let home = DiscoverHomeLayoutStore(defaults: stores.defaults)
        let originalHome = home.snapshot
        let appearance = VPAppearanceStore(defaults: stores.defaults)
        let navigation = VPNavigationStore(defaults: stores.defaults)
        var look = VPAppearancePreferences()
        look.theme = .daybreak
        var nav = VPNavigationPreferences()
        nav.labels = .icons
        let layout = DiscoverHomeLayout(order: [.services, .featured])
        let settings: [String: Any] = ["player.native_engine_enabled": false,
            VPAppearanceStore.storageKey: try JSONEncoder().encode(look),
            VPNavigationStore.storageKey: try JSONEncoder().encode(nav),
            DiscoverHomeLayoutStore.storageKey: try layout.encoded(),
            PlayerControlPreferences.storageKey: PlayerControlPreferences.focused.encoded,
            "CinemaEnvironment.screenWidth": 12.0, "settings.search_query": "Harbor",
            "settings.last_destination": "player", "onboarding.soft_setup_dismissed": true,
            "unrecognized.preference": "also private"]
        stores.defaults.setPersistentDomain(settings, forName: sandbox.domain)
        appearance.reload()
        navigation.reload()
        home.reload()
        try #require(appearance.preferences == look && navigation.preferences == nav && home.snapshot.layout == layout)
        for key in ["account", "provider"] { await secrets.setSecret("fixture", for: key) }

        let support = try #require(stores.supportRoot)
        let folders = [support.appendingPathComponent("VPStudio/Downloads"),
                       support.appendingPathComponent("VPStudio/Environments"),
                       LocalDownloadService.modelsDirectoryURL(appSupportDirectory: support)]
        let bytes = Data([1, 2, 3])
        for folder in folders {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try bytes.write(to: folder.appendingPathComponent("fixture"))
        }
        let url = try #require(URL(string: "https://image.tmdb.org/t/p/w500/Harbor.png"))
        let request = URLRequest(url: url)
        let response = URLResponse(url: url, mimeType: "image/png", expectedContentLength: 3, textEncodingName: nil)
        stores.responses.storeCachedResponse(.init(response: response, data: bytes), for: request)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { context in
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        let bitmap = try #require(image.cgImage)
        let png = try #require(image.pngData())
        let key = HDRICacheKey(assetID: "room", modificationDate: nil, fileSizeBytes: nil)
        stores.panoramas.store(.init(sky: bitmap, imageBasedLighting: bitmap, isHDR: false), for: key)
        sandbox.memory.store(bitmap, for: url)
        await stores.disk.rememberDecodedBody(png, for: url, generation: sandbox.memory.generation)
        try #require(await stores.disk.data(for: url, generation: sandbox.memory.generation) == png)
        try #require(stores.responses.cachedResponse(for: request)?.data == bytes)
        try #require(stores.panoramas.entry(for: key) != nil && sandbox.memory.image(for: url) != nil)

        let delivered = Mutex<[Notification.Name]>([])
        let network = stores.network
        let modeAtDelivery = Mutex<NetworkMode?>(nil)
        let names: [Notification.Name] = [.appWillResetAllData, .networkModeDidChange, .settingsDidChange, .appDidResetAllData]
        let observers = names.map { name in
            stores.notifications.addObserver(forName: name, object: nil, queue: nil) { note in
                delivered.withLock { $0.append(note.name) }
                if note.name == .networkModeDidChange { modeAtDelivery.withLock { $0 = network.mode } }
            }
        }
        defer { observers.forEach { stores.notifications.removeObserver($0) } }
        if cancel {
            await #expect(throws: CancellationError.self) { try await state.resetAllData() }
        } else {
            try await state.resetAllData()
        }
        #expect(delivered.withLock { $0 } == (cancel ? [.appWillResetAllData] : names))
        #expect(!state.isResettingAllData)
        #expect(network.mode == (cancel ? .offline : .standard))
        #expect(modeAtDelivery.withLock { $0 } == (cancel ? nil : NetworkMode.standard))
        // These three mirrors observe defaults changes asynchronously. Do not
        // reload them from the test after reset: the live UI must catch up.
        let mirrorsUpdated = await SwiftUIViewDiagnosticHost.waitUntil {
            appearance.preferences == (cancel ? look : .init())
                && navigation.preferences == (cancel ? nav : .init())
                && home.snapshot.layout == (cancel ? layout : originalHome.layout)
        }
        #expect(mirrorsUpdated)
        let after = try await inventory(database)
        #expect(after == (cancel ? before : before.mapValues { _ in 0 }))
        for (key, value) in preferences {
            #expect(try await database.getSetting(key: key) == (cancel ? value : nil), "Setting: \(key)")
        }
        let remaining = stores.defaults.persistentDomain(forName: sandbox.domain) ?? [:]
        if cancel {
            #expect(NSDictionary(dictionary: remaining).isEqual(to: settings))
        } else {
            #expect(Set(remaining.keys) == ["app.secret_store_namespace", "onboarding.soft_setup_dismissed",
                                             "settings.last_destination", "settings.search_query"])
            #expect(remaining["onboarding.soft_setup_dismissed"] as? Bool == false)
            #expect(remaining["settings.last_destination"] as? String == "")
            #expect(remaining["settings.search_query"] as? String == "")
        }
        for key in ["account", "provider", server.secretKey, share.secretKey, cloud.secretKey] {
            #expect(await secrets.getSecret(for: key) == (cancel ? "fixture" : nil))
        }
        for folder in folders {
            #expect(FileManager.default.fileExists(atPath: folder.path) == cancel)
            if cancel { #expect(try Data(contentsOf: folder.appendingPathComponent("fixture")) == bytes) }
        }
        #expect(stores.responses.cachedResponse(for: request)?.data == (cancel ? bytes : nil))
        #expect((stores.panoramas.entry(for: key) != nil) == cancel)
        #expect((sandbox.memory.image(for: url) != nil) == cancel)
        #expect(await stores.disk.data(for: url, generation: sandbox.memory.generation) == (cancel ? png : nil))
    }
}
#endif
