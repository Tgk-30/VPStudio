import Foundation
import Testing
@testable import VPStudio

@Suite(.serialized)
struct DeferredResetCleanupTests {
    @Test("retired keychain namespaces are bounded below the active namespace")
    func pendingNamespaceValidation() {
        let suiteName = "DeferredResetCleanupTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(7, forKey: "app.secret_store_namespace")
        AppState.setPendingSecretCleanupNamespaces([-1, 0, 3, 3, 6, 7, 99], defaults: defaults)

        #expect(AppState.pendingSecretCleanupNamespaces(defaults: defaults) == [0, 3, 6])
    }

    @Test("only app-owned staged artifact paths are persisted and retried")
    @MainActor
    func stagedArtifactValidationAndRetry() async throws {
        let fileManager = FileManager.default
        let suiteName = "DeferredResetArtifactCleanupTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let appSupport = root.appendingPathComponent("ApplicationSupport", isDirectory: true)
        let caches = root.appendingPathComponent("Caches", isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? fileManager.removeItem(at: root)
        }

        let staged = appSupport
            .appendingPathComponent("VPStudio", isDirectory: true)
            .appendingPathComponent(".vpstudio-reset-staged-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: staged, withIntermediateDirectories: true)
        try Data("retired".utf8).write(to: staged.appendingPathComponent("artifact.bin"))

        let outside = root.appendingPathComponent(".vpstudio-reset-staged-outside", isDirectory: true)
        try fileManager.createDirectory(at: outside, withIntermediateDirectories: true)

        AppState.setPendingArtifactCleanupPaths(
            [outside.path, staged.path],
            defaults: defaults,
            fileManager: fileManager,
            appSupportDirectory: appSupport,
            cachesDirectory: caches
        )
        #expect(
            AppState.pendingArtifactCleanupPaths(
                defaults: defaults,
                fileManager: fileManager,
                appSupportDirectory: appSupport,
                cachesDirectory: caches
            ) == [staged.path]
        )

        let appState = AppState(database: DatabaseManager.unavailable(message: "not needed"), secretStore: TestSecretStore())
        await appState.retryDeferredResetCleanup(
            defaults: defaults,
            fileManager: fileManager,
            appSupportDirectory: appSupport,
            cachesDirectory: caches
        )

        #expect(!fileManager.fileExists(atPath: staged.path))
        #expect(fileManager.fileExists(atPath: outside.path))
        #expect(
            AppState.pendingArtifactCleanupPaths(
                defaults: defaults,
                fileManager: fileManager,
                appSupportDirectory: appSupport,
                cachesDirectory: caches
            ).isEmpty
        )
        #expect(appState.resetCleanupWarning == nil)
    }

    @Test("failed retired-keychain cleanup remains visible and succeeds on retry")
    @MainActor
    func retiredKeychainCleanupRetries() async {
        let suiteName = "DeferredResetSecretCleanupTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(9, forKey: "app.secret_store_namespace")
        AppState.setPendingSecretCleanupNamespaces([2, 5], defaults: defaults)

        let probe = NamespaceCleanupProbe(failingNamespaces: [5])
        let appState = AppState(
            database: DatabaseManager.unavailable(message: "not needed"),
            secretStore: TestSecretStore(),
            testHooks: .init(
                cleanupRetiredSecretNamespace: { namespace in
                    try await probe.cleanup(namespace)
                }
            )
        )

        await appState.retryDeferredResetCleanup(defaults: defaults)

        #expect(await probe.cleanedNamespaces() == [2, 5])
        #expect(AppState.pendingSecretCleanupNamespaces(defaults: defaults) == [5])
        #expect(appState.resetCleanupWarning == AppState.deferredResetCleanupMessage)

        await probe.allowAll()
        await appState.retryDeferredResetCleanup(defaults: defaults)

        #expect(AppState.pendingSecretCleanupNamespaces(defaults: defaults).isEmpty)
        #expect(appState.resetCleanupWarning == nil)
    }
}

private actor NamespaceCleanupProbe {
    enum Failure: Error {
        case simulated
    }

    private var failingNamespaces: Set<Int>
    private var cleaned: [Int] = []

    init(failingNamespaces: Set<Int>) {
        self.failingNamespaces = failingNamespaces
    }

    func cleanup(_ namespace: Int) throws {
        cleaned.append(namespace)
        if failingNamespaces.contains(namespace) {
            throw Failure.simulated
        }
    }

    func allowAll() {
        failingNamespaces.removeAll()
    }

    func cleanedNamespaces() -> [Int] {
        cleaned
    }
}
