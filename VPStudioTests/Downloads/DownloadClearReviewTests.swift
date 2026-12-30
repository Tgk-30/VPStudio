import Foundation
import SwiftUI
import Testing
@testable import VPStudio

#if os(visionOS)
import UIKit
#endif

@MainActor
@Suite("Reviewing completed downloads freezes deletion authority", .serialized)
struct DownloadClearReviewTests {
    @Test func aCompletionThatArrivesDuringReviewIsNotDeleted() async throws {
        let fixture = try await Fixture()
        defer { fixture.close() }
        let reviewed = try await fixture.store("reviewed", byte: 1)
        let late = try await fixture.store("late", byte: 2, status: .downloading, writesFile: false)
        await fixture.model.load()
        let review = try #require(fixture.model.reviewCompletedDownloads())
        #expect(review.items.map(\.id) == [reviewed.id])
        #expect(review.deleteTitle == "Delete 1 Download")

        _ = try await fixture.store(late.id, byte: 2)
        await fixture.model.load()
        #expect(fixture.model.completedTaskCount == 2)
        #expect(review.items.map(\.id) == [reviewed.id] && review.deleteTitle == "Delete 1 Download")
        await fixture.model.clearCompleted(review)

        #expect(try await fixture.database.fetchDownloadTask(id: reviewed.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.file(reviewed.id).path))
        #expect(try await fixture.database.fetchDownloadTask(id: late.id) != nil)
        #expect(try Data(contentsOf: fixture.file(late.id)) == Data([2]))
        #expect(fixture.model.tasks.map(\.id) == [late.id] && fixture.model.rootError == nil)
    }

    @Test func replacementOfTheSameIDIsKeptEvenWithoutRefreshingTheView() async throws {
        let fixture = try await Fixture()
        defer { fixture.close() }
        let original = try await fixture.store("version", byte: 1)
        let other = try await fixture.store("other", byte: 2)
        await fixture.model.load()
        let review = try #require(fixture.model.reviewCompletedDownloads())

        // Reuse the ID, path and byte count with a different completed row.
        var replacement = original
        replacement.updatedAt = original.updatedAt.addingTimeInterval(3)
        try Data([9]).write(to: fixture.file(original.id))
        try await fixture.database.saveDownloadTask(replacement)
        await fixture.model.clearCompleted(review)

        let stored = try await fixture.database.fetchDownloadTask(id: original.id)
        #expect(stored?.updatedAt == replacement.updatedAt)
        #expect(try Data(contentsOf: fixture.file(original.id)) == Data([9]))
        #expect(try await fixture.database.fetchDownloadTask(id: other.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.file(other.id).path))
        #expect(fixture.model.rootError != nil)
    }

    @Test func aReviewedMissingFileThatReappearsIsNotDeleted() async throws {
        let fixture = try await Fixture()
        defer { fixture.close() }
        let missing = try await fixture.store("missing", byte: 3, writesFile: false)
        await fixture.model.load()
        let review = try #require(fixture.model.reviewCompletedDownloads())
        #expect(review.items.first?.hasFile == false)
        try Data([3]).write(to: fixture.file(missing.id))
        await fixture.model.clearCompleted(review)
        #expect(try await fixture.database.fetchDownloadTask(id: missing.id) != nil)
        #expect(try Data(contentsOf: fixture.file(missing.id)) == Data([3]))
        #expect(fixture.model.rootError != nil)
    }

    #if os(visionOS)
    @Test(arguments: [false, true])
    func realReviewContentAndFooterRenderWithoutTouchingFiles(largeText: Bool) throws {
        let complete = DownloadTask(id: "selected", mediaId: "series", fileName: "The Last Broadcast.mkv",
            status: .completed, bytesWritten: 956_300_000, destinationPath: "/fixture/The Last Broadcast.mkv",
            mediaTitle: "Northern Lights", mediaType: "series", seasonNumber: 3, episodeNumber: 7,
            episodeTitle: "The Last Broadcast")
        let missing = DownloadTask(id: "missing", mediaId: "movie", fileName: "Window of Light.mp4",
            status: .completed, mediaTitle: "Window of Light")
        let active = DownloadTask(id: "late", mediaId: "late", fileName: "Later Arrival.mkv",
            status: .downloading, mediaTitle: "Later Arrival")
        let review = try #require(CompletedDownloadsReview(tasks: [complete, missing, active]))
        var actions = 0
        let surface = VStack(spacing: 16) {
            CompletedDownloadsReviewContent(review: review)
            Divider()
            CompletedDownloadsReviewActions(review: review, cancel: { actions += 1 }, confirm: { actions += 1 })
        }
        .padding(24)
        .frame(width: 520)
        .background(Color(white: 0.06))
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .environment(\.dynamicTypeSize, largeText ? .accessibility5 : .large)
        let renderer = ImageRenderer(content: surface)
        renderer.scale = 2
        let rendered = try #require(renderer.uiImage)
        #expect(rendered.size.width == 520 && rendered.size.height > 200 && actions == 0)
        #expect(review.items.map(\.id) == ["selected", "missing"])
        if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
            let png = try #require(rendered.pngData())
            try png.write(to: URL(fileURLWithPath: folder)
                .appendingPathComponent(largeText ? "review-largest.png" : "review-standard.png"))
        }
    }
    #endif

    @MainActor
    private struct Fixture {
        let folder: URL
        let database: DatabaseManager
        let model: DownloadsViewModel

        init() async throws {
            folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
            try await database.migrate()
            let manager = DownloadManager(database: database, downloadsDirectory: folder, resumePersistedDownloadsOnInit: false)
            model = DownloadsViewModel(appState: IsolatedAppState.make(testHooks: .init()), downloadManager: manager)
        }

        func file(_ name: String) -> URL { folder.appendingPathComponent(name + ".mkv") }

        func store(_ id: String, byte: UInt8, status: DownloadStatus = .completed,
                   writesFile: Bool = true) async throws -> DownloadTask {
            let path = file(id)
            if writesFile { try Data([byte]).write(to: path) }
            let item = DownloadTask(id: id, mediaId: id, fileName: path.lastPathComponent, status: status,
                bytesWritten: 1, destinationPath: path.path, mediaTitle: id,
                createdAt: Date(timeIntervalSince1970: 1_788_000_000))
            try await database.saveDownloadTask(item)
            return item
        }

        func close() { try? FileManager.default.removeItem(at: folder) }
    }
}
