import Foundation
import CoreGraphics
import Synchronization
import Testing
@testable import VPStudio

/// Records every call and returns a caller-supplied fixed result, so tests can
/// assert both whether generation was attempted and what bytes were produced.
private final class StubModelThumbnailProvider: EnvironmentModelThumbnailProviding {
    private let result: Data?
    private let callCount = Mutex(0)

    init(result: Data?) {
        self.result = result
    }

    var invocationCount: Int { callCount.withLock { $0 } }

    func pngThumbnailData(for url: URL, maximumDimension: CGFloat) async -> Data? {
        callCount.withLock { $0 += 1 }
        return result
    }
}

@Suite("Environment Model Thumbnail Import Tests", .serialized)
struct EnvironmentModelThumbnailImportTests {

    private func makeDatabase(named fileName: String) async throws -> (DatabaseManager, URL) {
        let rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        let database = try DatabaseManager(inMemoryNamed: "\(fileName)-\(UUID().uuidString)")
        try await database.migrate()
        return (database, rootDir)
    }

    @Test
    func aThumbnailRequestThatNeverCallsBackIsAbandonedAtTheTimeout() async {
        let probe = ThumbnailRequestProbe()
        let clock = ContinuousClock()
        let began = clock.now
        let data = await TimedThumbnailRequest(start: { _ in probe.started() }, cancel: { probe.cancelled() })
            .generate(timeout: .milliseconds(150))
        let elapsed = clock.now - began
        #expect(data == nil)
        #expect(probe.startCount == 1 && probe.cancelCount == 1)
        #expect(elapsed >= .milliseconds(140) && elapsed < .seconds(3), "\(elapsed)")
    }

    @Test
    func aDeliveredThumbnailWinsAndALateTimeoutDoesNothing() async throws {
        let probe = ThumbnailRequestProbe()
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        let data = await TimedThumbnailRequest(start: { deliver in probe.started(); deliver(png) },
                                               cancel: { probe.cancelled() })
            .generate(timeout: .milliseconds(100))
        #expect(data == png)
        try await Task.sleep(for: .milliseconds(200))
        #expect(probe.cancelCount == 0)
    }

    @Test
    func aCallbackAfterTheTimeoutIsIgnored() async throws {
        let probe = ThumbnailRequestProbe()
        let data = await TimedThumbnailRequest(start: { deliver in
            probe.started()
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { deliver(Data([1, 2, 3])) }
        }, cancel: { probe.cancelled() }).generate(timeout: .milliseconds(80))
        #expect(data == nil)
        try await Task.sleep(for: .milliseconds(400))
        #expect(probe.cancelCount == 1)
    }

    @Test
    func cancellingTheImportAbandonsAHungRequestImmediately() async {
        let probe = ThumbnailRequestProbe()
        let clock = ContinuousClock()
        let began = clock.now
        let task = Task {
            await TimedThumbnailRequest(start: { _ in probe.started() }, cancel: { probe.cancelled() })
                .generate(timeout: .seconds(30))
        }
        try? await Task.sleep(for: .milliseconds(50))
        task.cancel()
        let data = await task.value
        #expect(data == nil)
        #expect(probe.cancelCount == 1)
        #expect(clock.now - began < .seconds(5))
    }


    @Test
    func noopEnvironmentThumbnailProviderReturnsNilForEveryRequest() async {
        let provider = NoopEnvironmentModelThumbnailProvider()
        let temporaryURL = FileManager.default.temporaryDirectory.appendingPathComponent("noop-model.usdz")

        let thumbnail = await provider.pngThumbnailData(for: temporaryURL, maximumDimension: 640)
        #expect(thumbnail == nil)
    }

    // (a) Model import with a stub that returns known PNG bytes populates
    // thumbnailPath, the file exists on disk, and its bytes match the stub.
    @Test
    func modelImportWritesThumbnailFromProvider() async throws {
        let (database, rootDir) = try await makeDatabase(named: "thumb-model-success.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let expectedBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x11, 0x22])
        let stub = StubModelThumbnailProvider(result: expectedBytes)
        let envDir = rootDir.appendingPathComponent("env", isDirectory: true)
        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: envDir,
            assetValidator: { _ in true },
            modelThumbnailProvider: stub
        )

        let source = rootDir.appendingPathComponent("scene.usdz")
        try Data("usdz bytes".utf8).write(to: source)

        let imported = try await manager.importEnvironment(from: source)

        #expect(stub.invocationCount == 1)
        let thumbnailPath = try #require(imported.thumbnailPath)
        #expect(FileManager.default.fileExists(atPath: thumbnailPath))
        let onDisk = try Data(contentsOf: URL(fileURLWithPath: thumbnailPath))
        #expect(onDisk == expectedBytes)
        // Thumbnail lives beside the copied model in the managed directory.
        #expect(URL(fileURLWithPath: thumbnailPath).deletingLastPathComponent().path == envDir.path)
        #expect(FileManager.default.fileExists(atPath: imported.assetPath))
    }

    // (b) Model import with a stub that returns nil still succeeds; thumbnailPath is
    // nil and no orphan thumbnail file is written.
    @Test
    func modelImportSucceedsWhenProviderReturnsNil() async throws {
        let (database, rootDir) = try await makeDatabase(named: "thumb-model-nil.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let stub = StubModelThumbnailProvider(result: nil)
        let envDir = rootDir.appendingPathComponent("env", isDirectory: true)
        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: envDir,
            assetValidator: { _ in true },
            modelThumbnailProvider: stub
        )

        let source = rootDir.appendingPathComponent("scene.usdz")
        try Data("usdz bytes".utf8).write(to: source)

        let imported = try await manager.importEnvironment(from: source)

        #expect(stub.invocationCount == 1)
        #expect(imported.thumbnailPath == nil)
        // The model still imported and its file was copied.
        #expect(FileManager.default.fileExists(atPath: imported.assetPath))
        let persisted = try await database.fetchEnvironmentAssets()
        #expect(persisted.contains { $0.id == imported.id })
        // No orphan thumbnail beside the model.
        let orphan = envDir.appendingPathComponent("\(imported.id).thumb.png")
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
    }

    // (c) HDRI/panorama import never invokes the provider and leaves thumbnailPath nil.
    @Test
    func panoramaImportNeverInvokesProvider() async throws {
        let (database, rootDir) = try await makeDatabase(named: "thumb-panorama.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let stub = StubModelThumbnailProvider(result: Data([0x01, 0x02, 0x03]))
        let envDir = rootDir.appendingPathComponent("env", isDirectory: true)
        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: envDir,
            // Bypass image-content validation so any bytes import as an .hdr.
            assetValidator: { _ in true },
            modelThumbnailProvider: stub
        )

        let source = rootDir.appendingPathComponent("panorama.hdr")
        try Data("hdr bytes".utf8).write(to: source)

        let imported = try await manager.importEnvironment(from: source)

        #expect(stub.invocationCount == 0)
        #expect(imported.thumbnailPath == nil)
        #expect(imported.assetPath.hasSuffix(".hdr"))
    }

    // (d) A failed import (DB save throws) leaves no orphan thumbnail file behind.
    // An unavailable DatabaseManager makes saveEnvironmentAsset throw *after* the
    // model copy and thumbnail write, exercising the rollback path.
    @Test
    func failedModelImportLeavesNoOrphanThumbnail() async throws {
        let rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let database = DatabaseManager.unavailable(message: "forced-test-failure")
        let expectedBytes = Data([0x89, 0x50, 0x4E, 0x47, 0xAA, 0xBB])
        let stub = StubModelThumbnailProvider(result: expectedBytes)
        let envDir = rootDir.appendingPathComponent("env", isDirectory: true)
        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: envDir,
            assetValidator: { _ in true },
            modelThumbnailProvider: stub
        )

        let source = rootDir.appendingPathComponent("scene.usdz")
        try Data("usdz bytes".utf8).write(to: source)

        await #expect(throws: (any Error).self) {
            _ = try await manager.importEnvironment(from: source)
        }

        #expect(stub.invocationCount == 1)
        // No thumbnail and no model file should survive a rolled-back import.
        let survivors = (try? FileManager.default.contentsOfDirectory(atPath: envDir.path)) ?? []
        #expect(survivors.allSatisfy { !$0.hasSuffix(".thumb.png") })
        #expect(survivors.allSatisfy { !$0.hasSuffix(".usdz") })
    }
}

private final class ThumbnailRequestProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var starts = 0
    private var cancels = 0
    var startCount: Int { lock.withLock { starts } }
    var cancelCount: Int { lock.withLock { cancels } }
    func started() { lock.withLock { starts += 1 } }
    func cancelled() { lock.withLock { cancels += 1 } }
}
