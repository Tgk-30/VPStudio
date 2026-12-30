import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import VPStudio

@Suite("Managed download storage")
struct DownloadsStorageInspectorTests {
    @Test func readsOnlyValidManagedFilesAndDoesNotDoubleCountReferences() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let managed = root.appendingPathComponent("Media", isDirectory: true)
        let original = managed.appendingPathComponent("movie.mkv")
        let mirror = managed.appendingPathComponent("mirror.mkv")
        let legacy = managed.appendingPathComponent("legacy.mp4")
        let missing = managed.appendingPathComponent("missing.mkv")
        let partial = managed.appendingPathComponent("partial.mkv")
        let external = root.appendingPathComponent("external.mkv")
        let link = managed.appendingPathComponent("outside-link.mkv")
        try FileManager.default.createDirectory(at: managed, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(repeating: 7, count: 4_096).write(to: original)
        try FileManager.default.linkItem(at: original, to: mirror)
        try Data(repeating: 6, count: 2_048).write(to: legacy)
        try Data(repeating: 8, count: 256).write(to: partial)
        try Data(repeating: 9, count: 1_024).write(to: external)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: external)

        let snapshot = try await DownloadStorageProbe.read(.init(directory: managed, tasks: [
            task(original, bytes: 4_096), task(original, bytes: 4_096), task(mirror, bytes: 4_096),
            task(legacy, bytes: 0), task(partial, bytes: 4_096), task(missing, bytes: 7_024),
            task(external, bytes: 1_024), task(link, bytes: 1_024), task(partial, bytes: 256, status: .paused)
        ]))
        let actual = try managed.resourceValues(forKeys: [.volumeTotalCapacityKey])
        #expect(snapshot.totalBytes == Int64(try #require(actual.volumeTotalCapacity)))
        #expect(snapshot.readyBytes == 6_144)
        #expect(snapshot.readyFileCount == 2)
        #expect(try Data(contentsOf: external) == Data(repeating: 9, count: 1_024))
        #expect(try Data(contentsOf: partial).count == 256)
        await #expect(throws: DownloadStorageProbe.Failure.directoryUnavailable) {
            try await DownloadStorageProbe.read(.init(directory: missing, tasks: []))
        }
    }

    @Test func onlyFinishedCopyIdentityOrTheDestinationChangesTheProbeKey() {
        let path = URL(fileURLWithPath: "/fixtures")
        let saved = task(path.appendingPathComponent("saved.mp4"), bytes: 2_000)
        let original = task(path.appendingPathComponent("active.mp4"), bytes: 100, status: .downloading)
        var progressed = original
        progressed.bytesWritten = 202
        progressed.progress = 0.9
        let first = DownloadStorageRequest(directory: path, tasks: [saved, original])
        #expect(first == DownloadStorageRequest(directory: path, tasks: [progressed, saved]))
        progressed.status = .completed
        #expect(first != DownloadStorageRequest(directory: path, tasks: [progressed, saved]))
        #expect(first != DownloadStorageRequest(directory: path.appendingPathComponent("other"), tasks: [saved]))
    }

    @MainActor @Test func aSupersededStorageReadCannotReplaceTheCurrentVolumeOrAnInvalidatedCard() async {
        let old = DownloadStorageRequest(directory: URL(fileURLWithPath: "/fixture/old"), tasks: [])
        let new = DownloadStorageRequest(directory: URL(fileURLWithPath: "/fixture/new"), tasks: [])
        let gate = Hold()
        let newer = DownloadsStorageSnapshot(totalBytes: 2_000, availableBytes: 0, readyBytes: 400, readyFileCount: 2)
        let workspace = DownloadStorageWorkspace { request in
            if request == old { return await gate.wait() }
            return newer
        }
        let pending = Task { await workspace.refresh(old) }
        await gate.waitUntilHeld()
        await workspace.refresh(new)
        await gate.finish(.init(totalBytes: 100, availableBytes: 99))
        await pending.value
        #expect(workspace.request == new && workspace.phase == .ready(newer))
        let removing = Task { await workspace.refresh(old) }
        await gate.waitUntilHeld()
        workspace.invalidate()
        await gate.finish(.init(totalBytes: 100, availableBytes: 99))
        await removing.value
        #expect(workspace.request == nil && workspace.phase == .checking)
    }

    @MainActor @Test func theProductionCardRendersFullAndUnavailableStorageSeparately() throws {
        guard let path = ProcessInfo.processInfo.environment["VPSTUDIO_QA_STORAGE_RENDERS"] else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        for (name, phase, accessibility) in [
            ("01-full-drive", DownloadStorageWorkspace.Phase.ready(.init(totalBytes: 2_000_000_000,
                availableBytes: 0, readyBytes: 1_300_000_000, readyFileCount: 3)), false),
            ("02-unknown-free", .ready(.init(totalBytes: 2_000_000_000, availableBytes: nil,
                readyBytes: 1_300_000_000, readyFileCount: 3)), false),
            ("03-unavailable", .unavailable, false),
            ("04-largest", .ready(.init(totalBytes: 2_000_000_000, availableBytes: 0,
                readyBytes: 1_300_000_000, readyFileCount: 3)), true)
        ] {
            let view = DownloadsStorageCard(phase: phase, refresh: {})
                .frame(width: accessibility ? 480 : 600)
                .padding(24).background(.black)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, accessibility ? .accessibility5 : .large)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            let url = folder.appendingPathComponent(name + ".png")
            let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, nil)
            #expect(CGImageDestinationFinalize(destination))
        }
    }

    private func task(_ path: URL, bytes: Int64, status: DownloadStatus = .completed) -> DownloadTask {
        DownloadTask(mediaId: "fixture", fileName: path.lastPathComponent, status: status, bytesWritten: bytes,
                     totalBytes: bytes, destinationPath: path.path, mediaTitle: "Fixture", mediaType: "movie")
    }

    private actor Hold {
        var waiting: CheckedContinuation<DownloadsStorageSnapshot, Never>?
        var observers: [CheckedContinuation<Void, Never>] = []

        func wait() async -> DownloadsStorageSnapshot {
            await withCheckedContinuation {
                waiting = $0
                observers.forEach { $0.resume() }
                observers.removeAll()
            }
        }

        func waitUntilHeld() async {
            if waiting == nil { await withCheckedContinuation { observers.append($0) } }
        }

        func finish(_ result: DownloadsStorageSnapshot) {
            waiting?.resume(returning: result)
            waiting = nil
        }
    }
}
