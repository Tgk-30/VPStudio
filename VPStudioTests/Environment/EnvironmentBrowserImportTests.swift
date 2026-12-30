#if os(visionOS) && targetEnvironment(simulator)
import Foundation
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import VPStudio

@Suite("Environment browser file import and room actions")
struct EnvironmentBrowserImportTests {
    @Test func roomExitAndResetAreDifferentActions() {
        #expect(EnvironmentBrowserRoomAction(isOpen: false, hasSelection: false) == nil)
        #expect(EnvironmentBrowserRoomAction(isOpen: true, hasSelection: false) == .exitRoom)
        #expect(EnvironmentBrowserRoomAction(isOpen: true, hasSelection: true) == .exitRoom)
        #expect(EnvironmentBrowserRoomAction(isOpen: false, hasSelection: true) == .useMovieWindow)
    }

    @Test func pickerOffersTheSupportedTypesAndCancellationKeepsTheCatalogUntouched() async throws {
        #expect(!EnvironmentBrowserFileImport.contentTypes.isEmpty)
        #expect(EnvironmentBrowserFileImport.contentTypes { _ in nil } == [.data])
        #expect(EnvironmentBrowserFileImport.contentTypes { $0 == "hdr" ? nil : .png } == [.data])
        #expect(EnvironmentBrowserFileImport.contentTypes { $0 == "png" ? .png : .jpeg } == [.jpeg, .png])
        let store = try await fixtureStore()
        defer { try? FileManager.default.removeItem(at: store.root) }
        #expect(try await EnvironmentBrowserFileImport.run(.success([]), using: store.catalog) == nil)
        let cancelled: Result<[URL], Error> = .failure(CocoaError(.userCancelled))
        #expect(try await EnvironmentBrowserFileImport.run(cancelled, using: store.catalog) == nil)
        #expect(try await store.catalog.fetchAssets().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.managed.path))
    }

    @Test func invalidFileRefusesWithoutAFileOrARow() async throws {
        let store = try await fixtureStore()
        defer { try? FileManager.default.removeItem(at: store.root) }
        let unreadable = store.root.appending(path: "Not a Panorama.hdr")
        try Data("not an image".utf8).write(to: unreadable)
        await #expect(throws: EnvironmentCatalogError.self) {
            try await EnvironmentBrowserFileImport.run(.success([unreadable]), using: store.catalog)
        }
        #expect(FileManager.default.fileExists(atPath: unreadable.path))
        #expect(try await store.catalog.fetchAssets().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.managed.path))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VPSTUDIO_ENV_BROWSER_FIXTURE"] != nil))
    func realPanoramaIsSavedWithoutActivatingOrReplacingThePreferredRoom() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["VPSTUDIO_ENV_BROWSER_FIXTURE"])
        let chosen = URL(fileURLWithPath: path)
        let store = try await fixtureStore()
        defer { try? FileManager.default.removeItem(at: store.root) }
        let kept = try await store.catalog.importEnvironment(from: chosen)
        try #require(try await store.catalog.activateAsset(id: kept.id))
        let picked = try await EnvironmentBrowserFileImport.run(.success([chosen]), using: store.catalog)
        let added = try #require(picked)
        #expect(added.id != kept.id && added.sourceType == .imported && !added.isActive)
        #expect(try await store.catalog.activeAsset()?.id == kept.id)
        #expect(Set(try await store.catalog.fetchAssets().map(\.id)) == Set([kept.id, added.id]))
        let managed = URL(fileURLWithPath: added.assetPath)
        #expect(managed.deletingLastPathComponent().standardizedFileURL.path == store.managed.standardizedFileURL.path)
        #expect(FileManager.default.contentsEqual(atPath: chosen.path, andPath: managed.path))
    }

    @MainActor @Test func cancellationReleasesThePickerAndCannotTouchTheReplacementOrChosenFiles() async throws {
        let firstGate = HeldImport(), secondGate = HeldImport()
        defer { Task { await firstGate.release(); await secondGate.release() } }
        let store = try await fixtureStore { url in
            await (url.lastPathComponent == "First.hdr" ? firstGate : secondGate).wait()
            return true
        }
        defer { try? FileManager.default.removeItem(at: store.root) }
        let first = store.root.appending(path: "First.hdr")
        let second = store.root.appending(path: "Second.hdr")
        let firstBytes = Data("first picked file".utf8), secondBytes = Data("second picked file".utf8)
        try firstBytes.write(to: first)
        try secondBytes.write(to: second)
        let browser = EnvironmentBrowserImport()
        var accepted: [String] = []
        func start(_ file: URL) -> Task<Void, Never>? {
            browser.start(importAsset: { check in
                try await EnvironmentBrowserFileImport.run(.success([file]), using: store.catalog, beforeCommit: check)
            }, onImported: { accepted.append($0.name) }, onFailure: { Issue.record($0) })
        }
        let retired = try #require(start(first))
        let oldID = try #require(browser.state.cancellableID)
        try await awaitArrival(firstGate)
        browser.cancel(id: oldID)
        #expect(browser.state == .idle)
        let replacement = try #require(start(second))
        let newID = try #require(browser.state.cancellableID)
        try await awaitArrival(secondGate)
        browser.cancel(id: oldID)
        await firstGate.release()
        await retired.value
        #expect(browser.state == .preparing(newID) && accepted.isEmpty)
        #expect(try await store.catalog.fetchAssets().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.managed.path))
        await secondGate.release()
        await replacement.value
        let saved = try #require(try await store.catalog.fetchAssets().first)
        #expect(browser.state == .idle && accepted == ["Second"])
        #expect(try Data(contentsOf: URL(fileURLWithPath: saved.assetPath)) == secondBytes)
        #expect(try Data(contentsOf: first) == firstBytes && Data(contentsOf: second) == secondBytes)
    }

    @MainActor @Test func theFinalCatalogWriteRetiresTheCancelButtonAndKeepsItsOwnedCopy() async throws {
        let committing = HeldImport()
        defer { Task { await committing.release() } }
        let store = try await fixtureStore { _ in true }
        defer { try? FileManager.default.removeItem(at: store.root) }
        let file = store.root.appending(path: "Room.hdr")
        let bytes = Data("fixture room".utf8)
        try bytes.write(to: file)
        let browser = EnvironmentBrowserImport()
        var accepted: EnvironmentAsset?
        let task = try #require(browser.start(importAsset: { check in
            try await EnvironmentBrowserFileImport.run(.success([file]), using: store.catalog, beforeCommit: {
                try await check()
                await committing.wait()
            })
        }, onImported: { accepted = $0 }, onFailure: { Issue.record($0) }))
        let id = try #require(browser.state.cancellableID)
        try await awaitArrival(committing)
        #expect(browser.state == .adding(id) && browser.state.cancellableID == nil)
        browser.cancel(id: id)
        #expect(browser.state == .adding(id) && accepted == nil)
        await committing.release()
        await task.value
        let asset = try #require(accepted)
        #expect(browser.state == .idle)
        #expect(try await store.catalog.fetchAssets().map(\.id) == [asset.id])
        #expect(try Data(contentsOf: URL(fileURLWithPath: asset.assetPath)) == bytes)
    }

    @Test func rejectingTheLastCommitCheckRollsBackOnlyItsStagedCopy() async throws {
        let store = try await fixtureStore { _ in true }
        defer { try? FileManager.default.removeItem(at: store.root) }
        let keep = store.root.appending(path: "Keep.hdr"), picked = store.root.appending(path: "Do Not Add.hdr")
        try Data("keep selected room".utf8).write(to: keep)
        let data = Data("this source belongs to the viewer".utf8)
        try data.write(to: picked)
        let room = try await store.catalog.importEnvironment(from: keep)
        try #require(try await store.catalog.activateAsset(id: room.id))
        let originalNames = try FileManager.default.contentsOfDirectory(atPath: store.managed.path)
        await #expect(throws: CancellationError.self) {
            try await EnvironmentBrowserFileImport.run(.success([picked]), using: store.catalog, beforeCommit: {
                #expect(try FileManager.default.contentsOfDirectory(atPath: store.managed.path).count == originalNames.count + 1)
                throw CancellationError()
            })
        }
        #expect(try await store.catalog.fetchAssets().map(\.id) == [room.id])
        #expect(try await store.catalog.activeAsset()?.id == room.id)
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.managed.path) == originalNames)
        #expect(try Data(contentsOf: picked) == data)
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["VPSTUDIO_ENV_IMPORT_RENDER"] != nil))
    func theActualHeaderRendersBothImportPhasesAtStandardAndLargestText() throws {
        let path = try #require(ProcessInfo.processInfo.environment["VPSTUDIO_ENV_IMPORT_RENDER"])
        let folder = URL(fileURLWithPath: path)
        let id = UUID()
        for (name, state) in [("idle", EnvironmentBrowserImport.State.idle), ("prepare", .preparing(id)), ("add", .adding(id))] {
            for (size, type, width) in [("std", DynamicTypeSize.large, 820.0), ("ax5", .accessibility5, 420.0)] {
                let preview = EnvironmentBrowserHeader(importState: state, canImport: true,
                    onCancelImport: { _ in Issue.record("Detached previews must not perform a cancellation") },
                    onImport: { Issue.record("Detached previews must not import") })
                    .padding(18)
                    .frame(width: width)
                    .background(Color(red: 0.08, green: 0.09, blue: 0.11))
                    .environment(\.dynamicTypeSize, type)
                    .environment(\.colorScheme, .dark)
                let renderer = ImageRenderer(content: preview)
                renderer.scale = 2
                let image = try #require(renderer.uiImage)
                #expect(image.size.width == width && image.size.height > 60)
                try #require(image.pngData()).write(to: folder.appending(path: "\(name)-\(size).png"))
            }
        }
    }

    private func awaitArrival(_ gate: HeldImport) async throws {
        let end = ContinuousClock.now + .seconds(3)
        while !(await gate.entered) && ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(await gate.entered)
    }

    private func fixtureStore(validator: (@Sendable (URL) async -> Bool)? = nil)
        async throws -> (root: URL, managed: URL, catalog: EnvironmentCatalogManager) {
        let root = FileManager.default.temporaryDirectory.appending(path: "EnvironmentBrowserTests-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let managed = root.appending(path: "Managed", directoryHint: .isDirectory)
        let catalog = if let validator {
            EnvironmentCatalogManager(database: database, environmentsDirectory: managed, assetValidator: validator)
        } else {
            EnvironmentCatalogManager(database: database, environmentsDirectory: managed)
        }
        return (root, managed, catalog)
    }
}

private actor HeldImport {
    private(set) var entered = false
    private var released = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        entered = true
        guard !released else { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}
#endif
