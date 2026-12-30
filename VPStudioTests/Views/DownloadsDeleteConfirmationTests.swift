import SwiftUI
import Testing
@testable import VPStudio

#if os(visionOS)
/// Deleting a single download asks first. Until the viewer confirms, the copy
/// (its file and its record) stays; confirming removes that one download and
/// leaves the others, whatever their status.
@MainActor
@Suite("Downloads: deleting asks first", .serialized)
struct DownloadsDeleteConfirmationTests {
    @Test func deletingADownloadAsksBeforeRemovingIt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("download-delete-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try DatabaseManager(inMemoryNamed: "download-delete-\(UUID().uuidString)")
        try await database.migrate()
        // A finished copy with a real file on disk, beside a failed and a paused transfer.
        let file = root.appendingPathComponent("Kept Movie.mp4")
        let bytes = Data(repeating: 0x2A, count: 20)
        try bytes.write(to: file)
        let completed = DownloadTask(id: "completed-copy", mediaId: "movie-tmdb-711", fileName: "Kept Movie.mp4",
            status: .completed, progress: 1, bytesWritten: Int64(bytes.count), totalBytes: Int64(bytes.count),
            destinationPath: file.path, mediaTitle: "Kept Movie", mediaType: "movie")
        let failed = DownloadTask(id: "failed-copy", mediaId: "movie-tmdb-712", fileName: "Failed Copy.mp4",
            status: .failed, progress: 0.2, bytesWritten: 4, totalBytes: 20, destinationPath: nil,
            mediaTitle: "Failed Copy", mediaType: "movie")
        let paused = DownloadTask(id: "paused-copy", mediaId: "movie-tmdb-713", fileName: "Paused Copy.mp4",
            status: .paused, progress: 0.5, bytesWritten: 10, totalBytes: 20, destinationPath: nil,
            mediaTitle: "Paused Copy", mediaType: "movie")
        for task in [completed, failed, paused] { try await database.saveDownloadTask(task) }
        let manager = DownloadManager(database: database, downloadsDirectory: root, performer: { _, _, _ in
            Issue.record("Deleting must not start a transfer")
            throw CancellationError()
        }, resumePersistedDownloadsOnInit: false)
        let app = AppState(database: database, secretStore: TestSecretStore(), downloadManager: manager)
        let model = DownloadsViewModel(appState: app, downloadManager: manager)
        await model.load()
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            DownloadsView(viewModel: model, disablesAutomaticTasks: true)
        }.environment(app), width: 1_100, height: 1_600)
        defer { host.close() }

        func waitFor(_ timeout: Duration = .seconds(3), _ condition: () async throws -> Bool) async throws -> Bool {
            let deadline = ContinuousClock.now + timeout
            while try await !condition() {
                guard ContinuousClock.now < deadline else { return false }
                try await Task.sleep(for: .milliseconds(50))
            }
            return true
        }
        /// The Delete button that follows the row naming `title` (every row's button reads "Delete download").
        func deleteButton(after title: String) -> NSObject? {
            let elements = SwiftUIViewDiagnosticHost.elements(host.rootView)
            guard let row = elements.firstIndex(where: { ($0.accessibilityLabel ?? "").contains(title) }) else { return nil }
            return elements[row...].first { $0.accessibilityLabel == "Delete download" }
        }
        // Finished copies open in Watch; every download, whatever its status, is listed in Manage.
        #expect(try await waitFor { host.accessibleText().contains("Manage") }, "\(host.accessibleText())")
        #expect(host.activate("Manage"), "\(host.accessibleText())")
        #expect(try await waitFor {
            SwiftUIViewDiagnosticHost.elements(host.rootView).filter { $0.accessibilityLabel == "Delete download" }.count == 3
        }, "\(host.accessibleText())")
        #expect(deleteButton(after: "Kept Movie") != nil, "\(host.accessibleText())")
        let deletes = SwiftUIViewDiagnosticHost.elements(host.rootView).filter { $0.accessibilityLabel == "Delete download" }
        #expect(deletes.count == 3, "each download offers Delete: \(host.accessibleText())")

        #expect(deleteButton(after: "Kept Movie")?.accessibilityActivate() == true, "\(host.accessibleText())")
        #expect(try await waitFor { host.presentedText().contains { $0.contains("Delete Download?") } }, "\(host.presentedText())")
        // The dialog names the file it will remove, so the right row was asked about.
        try #require(host.presentedText().contains { $0.contains("This removes the download for Kept Movie.mp4.") },
                     "\(host.presentedText())")
        let beforeConfirming = try await database.fetchDownloadTask(id: completed.id)?.id
        #expect(beforeConfirming == completed.id, "removed before the viewer confirmed")
        #expect(FileManager.default.fileExists(atPath: file.path), "the file was deleted before the viewer confirmed")

        // The alert's text is readable before its buttons are reachable: retry until it activates.
        #expect(try await waitFor { host.activatePresented("Delete") }, "\(host.presentedText())")
        #expect(try await waitFor { try await database.fetchDownloadTask(id: completed.id) == nil },
                "the record stayed after confirming")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(!FileManager.default.fileExists(atPath: file.path), "the file stayed on disk")
        #expect(leftovers.isEmpty, "a staged copy was left behind: \(leftovers)")
        // Only the chosen download went.
        let failedStatus = try await database.fetchDownloadTask(id: failed.id)?.status
        let pausedStatus = try await database.fetchDownloadTask(id: paused.id)?.status
        #expect(failedStatus == .failed)
        #expect(pausedStatus == .paused)
    }
}
#endif
