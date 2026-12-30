import Foundation
import Testing
@testable import VPStudio

@Suite("Environment catalog reset lifecycle")
struct EnvironmentCatalogResetLifecycleTests {
    @Test("an import validated after reset cannot recreate managed state")
    func staleImportIsRejectedBeforeManagedCommit() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let environmentsDirectory = root.appendingPathComponent("Environments", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let database = try DatabaseManager(inMemoryNamed: "environment-reset-\(UUID().uuidString)")
        try await database.migrate()
        let mutationGate = DataMutationGate()
        let validationGate = EnvironmentResetValidationGate()
        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: environmentsDirectory,
            assetValidator: { url in
                await validationGate.validate(url: url)
            },
            mutationGate: mutationGate,
            mutationGeneration: 0
        )

        let source = root.appendingPathComponent("pending.hdr")
        try Data("validated-environment".utf8).write(to: source)
        let importTask = Task {
            try await manager.importEnvironment(from: source)
        }

        await validationGate.waitForValidationStart()
        await mutationGate.beginReset(nextGeneration: 1)
        await mutationGate.finishReset()
        await validationGate.allowValidationToContinue()

        await #expect(throws: DataMutationGateError.staleGeneration) {
            _ = try await importTask.value
        }
        #expect(try await database.fetchEnvironmentAssets().isEmpty)
        if FileManager.default.fileExists(atPath: environmentsDirectory.path) {
            #expect(try FileManager.default.contentsOfDirectory(atPath: environmentsDirectory.path).isEmpty)
        }
    }

    @Test("a failed database save rolls back the copied managed file")
    func failedDatabaseCommitRollsBackManagedFile() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let environmentsDirectory = root.appendingPathComponent("Environments", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("rollback.hdr")
        try Data("validated-environment".utf8).write(to: source)
        let manager = EnvironmentCatalogManager(
            database: DatabaseManager.unavailable(message: "simulated environment save failure"),
            environmentsDirectory: environmentsDirectory,
            assetValidator: { _ in true }
        )

        await #expect(throws: Error.self) {
            _ = try await manager.importEnvironment(from: source)
        }
        if FileManager.default.fileExists(atPath: environmentsDirectory.path) {
            #expect(try FileManager.default.contentsOfDirectory(atPath: environmentsDirectory.path).isEmpty)
        }
    }

    @Test("cancellation during validation cannot commit an environment")
    func cancelledValidationCannotCommit() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let environmentsDirectory = root.appendingPathComponent("Environments", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let database = try DatabaseManager(inMemoryNamed: "environment-cancel-\(UUID().uuidString)")
        try await database.migrate()
        let validationGate = EnvironmentResetValidationGate()
        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: environmentsDirectory,
            assetValidator: { url in
                await validationGate.validate(url: url)
            }
        )
        let source = root.appendingPathComponent("cancelled.hdr")
        try Data("validated-environment".utf8).write(to: source)

        let importTask = Task {
            try await manager.importEnvironment(from: source)
        }
        await validationGate.waitForValidationStart()
        importTask.cancel()
        await validationGate.allowValidationToContinue()

        await #expect(throws: CancellationError.self) {
            _ = try await importTask.value
        }
        #expect(try await database.fetchEnvironmentAssets().isEmpty)
        if FileManager.default.fileExists(atPath: environmentsDirectory.path) {
            #expect(try FileManager.default.contentsOfDirectory(atPath: environmentsDirectory.path).isEmpty)
        }
    }
}

private actor EnvironmentResetValidationGate {
    private var didStart = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var validationContinuation: CheckedContinuation<Bool, Never>?

    func validate(url _: URL) async -> Bool {
        didStart = true
        let waiters = startWaiters
        startWaiters.removeAll(keepingCapacity: false)
        for waiter in waiters { waiter.resume() }
        return await withCheckedContinuation { continuation in
            validationContinuation = continuation
        }
    }

    func waitForValidationStart() async {
        guard !didStart else { return }
        await withCheckedContinuation { continuation in
            startWaiters.append(continuation)
        }
    }

    func allowValidationToContinue() {
        validationContinuation?.resume(returning: true)
        validationContinuation = nil
    }
}
