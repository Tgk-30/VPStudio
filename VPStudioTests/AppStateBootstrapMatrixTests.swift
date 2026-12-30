import Foundation
import Testing
@testable import VPStudio

@Suite(.serialized)
struct AppStateBootstrapMatrixTests {
    struct CaseData: Sendable {
        let id: Int
        let failMigrate: Bool
        let failDebridInit: Bool
        let failEnvironmentBootstrap: Bool
        let hasDebridConfig: Bool
        let hasReadyService: Bool
        let hasActiveEnvironment: Bool
    }

    private static let allCases: [CaseData] = {
        var cases: [CaseData] = []
        var id = 0
        for failMigrate in [false, true] {
            for failDebridInit in [false, true] {
                for failEnvironmentBootstrap in [false, true] {
                    for hasDebridConfig in [false, true] {
                        for hasReadyService in [false, true] {
                            for hasActiveEnvironment in [false, true] {
                                cases.append(
                                    CaseData(
                                        id: id,
                                        failMigrate: failMigrate,
                                        failDebridInit: failDebridInit,
                                        failEnvironmentBootstrap: failEnvironmentBootstrap,
                                        hasDebridConfig: hasDebridConfig,
                                        hasReadyService: hasReadyService,
                                        hasActiveEnvironment: hasActiveEnvironment
                                    )
                                )
                                id += 1
                            }
                        }
                    }
                }
            }
        }
        return cases
    }()

    @Test(arguments: ExhaustiveMode.choose(fast: Array(allCases.prefix(16)), full: allCases))
    @MainActor
    func bootstrapStateMatrix(data: CaseData) async throws {
        struct HookError: Error {}
        let database = try DatabaseManager(inMemoryNamed: "bootstrap-matrix-\(data.id)-\(UUID().uuidString)")

        let environmentAsset = data.hasActiveEnvironment
            ? EnvironmentAsset(id: "env-\(data.id)", name: "Env", sourceType: .bundled, assetPath: "theater", isActive: true)
            : nil

        let hooks = AppState.TestHooks(
            migrate: {
                if data.failMigrate {
                    throw HookError()
                }
                try await database.migrate()
            },
            initializeDebrid: {
                if data.failDebridInit { throw HookError() }
            },
            bootstrapEnvironments: {
                if data.failEnvironmentBootstrap { throw HookError() }
            },
            fetchActiveEnvironment: {
                environmentAsset
            },
            fetchDebridConfigs: {
                data.hasDebridConfig
                    ? [DebridConfig(serviceType: .realDebrid, apiTokenRef: "ref")]
                    : []
            },
            availableDebridServices: {
                data.hasReadyService ? [.realDebrid] : []
            },
            fetchMetadataApiKey: {
                "omdb-key"
            }
        )

        let appState = AppState(database: database, secretStore: TestSecretStore(), testHooks: hooks)
        await appState.bootstrap()

        #expect(appState.isBootstrapping == false)

        // Migration or debrid init failure is fatal — triggers setup mode
        let fatalFailure = data.failMigrate || data.failDebridInit
        if fatalFailure {
            #expect(appState.isShowingSetup)
            #expect(appState.setupRecommendationNeeded == false)
            return
        }

        // Environment bootstrap failure is non-fatal — app continues normally
        let expectRecommendation = !data.hasDebridConfig || !data.hasReadyService
        #expect(appState.isShowingSetup == false)
        #expect(appState.setupRecommendationNeeded == expectRecommendation)

        if !data.failEnvironmentBootstrap {
            #expect(appState.selectedEnvironmentAsset?.id == environmentAsset?.id)
        } else {
            // Environment failed, so no active environment was set
            #expect(appState.selectedEnvironmentAsset == nil)
        }
    }

    @Test @MainActor
    func reconstructedWindowJoinsStartupAndDoesNotRepeatItAfterCompletion() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        let probe = MigrationProbe(holdFirst: true)
        let state = AppState(database: database, secretStore: TestSecretStore(), testHooks: Self.hooks(migrate: {
            _ = await probe.enter()
            try await database.migrate()
        }))
        // The presentation flag can be cleared independently by the root UI.
        state.isBootstrapping = false
        let firstWindow = Task { await state.bootstrap() }
        await probe.waitUntilEntered()
        firstWindow.cancel()
        let (joining, caller) = AsyncStream<Void>.makeStream()
        var secondReturned = false
        let secondWindow = Task {
            caller.yield()
            caller.finish()
            await state.bootstrap()
            secondReturned = true
        }
        for await _ in joining { break }
        #expect(!secondReturned)
        await probe.release()
        await firstWindow.value
        await secondWindow.value
        await state.bootstrap()

        #expect(secondReturned)
        #expect(await probe.calls == 1)
        #expect(!state.isBootstrapping)
        #expect(!state.isShowingSetup)
        #expect(state.setupRecommendationNeeded)
    }

    @Test @MainActor
    func fatalStartupFailureCanBeRetriedButSuccessfulRetryIsRetained() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        let probe = MigrationProbe()
        let state = AppState(database: database, secretStore: TestSecretStore(), testHooks: Self.hooks(migrate: {
            if await probe.enter() == 1 { throw FixtureError.startup }
            try await database.migrate()
        }))
        await state.bootstrap()
        #expect(state.isShowingSetup && !state.isBootstrapping)
        state.isShowingSetup = false
        await state.bootstrap()
        await state.bootstrap()

        #expect(await probe.calls == 2)
        #expect(!state.isShowingSetup)
        #expect(state.setupRecommendationNeeded)
    }

    @Test @MainActor
    func failedWatchHistoryMaintenanceDoesNotCoverTheBrowserWithSetup() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let row = WatchHistory(id: "last-resume", mediaId: "series-omdb-tt14986406",
            episodeId: "series-omdb-tt14986406-s2e1", title: "Last Episode", progress: 95.25, duration: 1_800,
            watchedAt: Date(timeIntervalSince1970: 10_000), isCompleted: false)
        try await database.saveWatchHistory(row)
        try await database.writeInTransaction {
            try $0.execute(sql: "ALTER TABLE watch_history RENAME TO fixture_unavailable_boot_history")
        }
        let debrid = MigrationProbe()
        let state = AppState(database: database, secretStore: TestSecretStore(), testHooks: .init(
            initializeDebrid: { _ = await debrid.enter() }, bootstrapEnvironments: {},
            fetchActiveEnvironment: { nil }, fetchDebridConfigs: { [] }, availableDebridServices: { [] },
            fetchMetadataApiKey: { "fixture" }
        ))
        await state.bootstrap()
        #expect(!state.isShowingSetup)
        #expect(!state.isBootstrapping)
        #expect(await debrid.calls == 1)
        try await database.writeInTransaction {
            try $0.execute(sql: "ALTER TABLE fixture_unavailable_boot_history RENAME TO watch_history")
        }
        #expect(try await database.fetchWatchHistory(mediaId: row.mediaId)?.progress == 95.25)
        await state.bootstrap()
        #expect(await debrid.calls == 1)
    }

    @Test @MainActor
    func resetDrainsCancelledStartupBeforeRecreatingServices() async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        try await database.setSetting(key: "startup-reset-fixture", value: "kept")
        let probe = MigrationProbe(holdFirst: true)
        let debrid = MigrationProbe()
        let hooks = Self.hooks(migrate: {
            _ = await probe.enter()
        }, initializeDebrid: {
            _ = await debrid.enter()
        }, cleanup: { _ in
            // Deliberately stop before the destructive portion of reset.
            throw FixtureError.stopBeforeWipe
        })
        let state = AppState(database: database, secretStore: TestSecretStore(), testHooks: hooks)
        state.resetDependencies = sandbox.dependencies
        let startup = Task { await state.bootstrap() }
        await probe.waitUntilEntered()
        var resetReturned = false
        let (startingReset, caller) = AsyncStream<Void>.makeStream()
        let reset = Task {
            caller.yield()
            caller.finish()
            defer { resetReturned = true }
            do {
                try await state.resetAllData()
                Issue.record("Expected the isolated reset hook to stop before the wipe")
            } catch {
                #expect(error as? FixtureError == .stopBeforeWipe)
            }
        }
        for await _ in startingReset { break }
        #expect(state.isResettingAllData)
        await state.bootstrap()
        #expect(!resetReturned)
        #expect(await probe.calls == 1)
        await probe.release()
        await startup.value
        await reset.value
        #expect(await debrid.calls == 0)
        #expect(!state.isShowingSetup)
        #expect(try await database.getSetting(key: "startup-reset-fixture") == "kept")

        await state.bootstrap()
        await state.bootstrap()
        #expect(await probe.calls == 2)
        #expect(await debrid.calls == 1)
        #expect(!state.isResettingAllData)
    }

    private enum FixtureError: Error, Equatable {
        case startup
        case stopBeforeWipe
    }

    private static func hooks(
        migrate: @escaping @Sendable () async throws -> Void,
        initializeDebrid: @escaping @Sendable () async throws -> Void = {},
        cleanup: (@Sendable ([LocalModelDescriptor]) throws -> Void)? = nil
    ) -> AppState.TestHooks {
        .init(migrate: migrate, initializeDebrid: initializeDebrid, bootstrapEnvironments: {},
              cleanupPersistentArtifacts: cleanup, fetchActiveEnvironment: { nil },
              fetchDebridConfigs: { [] }, availableDebridServices: { [] }, fetchMetadataApiKey: { nil })
    }

    private actor MigrationProbe {
        private let holdFirst: Bool
        private var released = false
        private var entered: CheckedContinuation<Void, Never>?
        private var blocker: CheckedContinuation<Void, Never>?
        private(set) var calls = 0

        init(holdFirst: Bool = false) { self.holdFirst = holdFirst }

        func enter() async -> Int {
            calls += 1
            let call = calls
            entered?.resume()
            entered = nil
            if call == 1, holdFirst, !released {
                await withCheckedContinuation { blocker = $0 }
            }
            return call
        }

        func waitUntilEntered() async {
            guard calls == 0 else { return }
            await withCheckedContinuation { entered = $0 }
        }

        func release() {
            released = true
            blocker?.resume()
            blocker = nil
        }
    }
}
