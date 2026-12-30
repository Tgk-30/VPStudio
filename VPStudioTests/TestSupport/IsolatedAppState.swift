import Foundation
import Testing
@testable import VPStudio

/// An AppState that never opens the test host's real store. Its database is
/// a freshly migrated in-memory one: no indexers, no debrid configuration,
/// no saved keys, default settings. Secrets go to an in-memory store, and the
/// indexer manager is empty and already initialized, so nothing seeds the
/// default indexers. A test that needs an indexer, a debrid account or a
/// setting adds a fixture one explicitly.
///
/// `AppState()` and `AppState(testHooks:)` without a database fall back to
/// the host app's on-disk store; use this instead.
@MainActor
enum IsolatedAppState {
    static func make(testHooks: AppState.TestHooks = .init(), label: String = #function) -> AppState {
        make(database: migratedDatabase(label: label), testHooks: testHooks)
    }

    /// A test may pass its own secret store or download manager; the indexer manager
    /// stays empty and initialized either way.
    static func make(database: DatabaseManager, secretStore: (any SecretStore)? = nil,
                     downloadManager: DownloadManager? = nil, testHooks: AppState.TestHooks = .init()) -> AppState {
        let secrets = secretStore ?? TestSecretStore()
        return AppState(database: database, secretStore: secrets,
                        indexerManager: IndexerManager(database: database, secretStore: secrets,
                                                       indexers: [], hasInitialized: true),
                        downloadManager: downloadManager, testHooks: testHooks)
    }

    /// The same isolated state with stand-in sources: the given indexers (and nothing seeded)
    /// and, if given, a debrid manager built on stand-in services. For journey tests that walk
    /// the title page's own source search.
    static func make(database: DatabaseManager, secretStore: any SecretStore, indexers: [any TorrentIndexer],
                     debridManager: DebridManager? = nil) -> AppState {
        AppState(database: database, secretStore: secretStore, debridManager: debridManager,
                 indexerManager: IndexerManager(database: database, secretStore: secretStore,
                                                indexers: indexers, hasInitialized: true))
    }

    /// Migrated synchronously so view-construction tests (which are not
    /// async) can use it. The database is its own actor and never needs the
    /// main actor, so waiting here cannot deadlock.
    nonisolated static func migratedDatabase(label: String = "isolated") -> DatabaseManager {
        final class Outcome: @unchecked Sendable {
            var database: DatabaseManager?
            var failure: String?
        }
        let outcome = Outcome()
        let done = DispatchSemaphore(value: 0)
        let name = "isolated-\(label)-\(UUID().uuidString)"
        Task.detached {
            do {
                let database = try DatabaseManager(inMemoryNamed: name)
                try await database.migrate()
                outcome.database = database
            } catch {
                outcome.failure = String(describing: error)
            }
            done.signal()
        }
        done.wait()
        if let database = outcome.database { return database }
        let message = "Isolated test store failed to migrate: \(outcome.failure ?? "unknown")"
        Issue.record(Comment(rawValue: message))
        return DatabaseManager.unavailable(message: message)
    }
}
