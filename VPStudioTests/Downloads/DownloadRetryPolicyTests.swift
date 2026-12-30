import Foundation
import Testing
@testable import VPStudio

/// Turn AB: Retry is offered only where it can help. A refused address (and
/// any failure retrying can't change) shows Delete and the reason again;
/// pressing Retry on one gives the same reason, never a different one.
@Suite("Download retry policy")
struct DownloadRetryPolicyTests {
    private static let table: [(String, Error, DownloadRetryPolicy.Outcome)] = [
        ("refused redirect", DownloadTransferError.blockedRedirect(nil), .chooseAnotherVersion),
        ("refused final address", DownloadTransferError.blockedFinalURL(nil), .chooseAnotherVersion),
        ("too large", DownloadTransferError.transferTooLarge(maximumBytes: 10, actualBytes: 20), .chooseAnotherVersion),
        ("too large, unknown", DownloadTransferError.transferTooLarge(maximumBytes: 10, actualBytes: nil), .chooseAnotherVersion),
        ("unsupported type", DownloadTransferError.unsupportedMediaType("Movie.iso"), .chooseAnotherVersion),
        ("no file for the episode", DebridError.noEpisodeFile(service: "Real-Debrid"), .chooseAnotherVersion),
        ("invalid version", DebridError.invalidHash("x"), .chooseAnotherVersion),
        ("withdrawn for legal reasons", DebridError.unavailableForLegalReasons("x"), .chooseAnotherVersion),
        ("file list mismatch", DebridError.fileUnmatched, .chooseAnotherVersion),
        ("saved source gone", DebridReadyTransferReference.unavailable, .chooseAnotherVersion),
        ("bad link", URLError(.badURL), .chooseAnotherVersion),
        ("HTTP 503", DownloadTransferError.badHTTPStatus(503), .retryHelps),
        ("HTTP 403 (expired link)", DownloadTransferError.badHTTPStatus(403), .retryHelps),
        ("no space", DownloadTransferError.insufficientDiskSpace(required: 100, available: 10), .retryHelps),
        ("space unknown", DownloadTransferError.diskSpaceUnavailable, .retryHelps),
        ("size mismatch", DownloadTransferError.unexpectedFileSize, .retryHelps),
        ("app reset", DownloadTransferError.managerShutDown, .retryHelps),
        ("not ready yet", DebridError.fileNotReady("Still adding"), .retryHelps),
        ("rate limited", DebridError.rateLimited, .retryHelps),
        ("provider timeout", DebridError.timeout, .retryHelps),
        ("offline", URLError(.notConnectedToInternet), .retryHelps),
        ("connection lost", URLError(.networkConnectionLost), .retryHelps),
    ]

    @Test func eachFailureSaysWhetherRetryCanHelpAndTheStoredReasonAgrees() {
        for (name, error, expected) in Self.table {
            #expect(DownloadRetryPolicy.outcome(for: error) == expected, "\(name)")
            let stored = DownloadManager.storedMessage(for: error)
            #expect(DownloadRetryPolicy.outcome(forStoredMessage: stored) == expected, "\(name): \(stored)")
        }
        #expect(DownloadRetryPolicy.outcome(forStoredMessage: nil) == .retryHelps)
    }

    private func failed(_ reason: String) -> DownloadTask {
        DownloadTask(id: "t-\(UUID())", mediaId: "movie-tmdb-1", streamURL: "https://cdn.example.com/a.mkv",
                     fileName: "Harbor.mkv", status: .failed, errorMessage: reason, mediaTitle: "Harbor", mediaType: "movie")
    }

    @Test func aRefusedAddressShowsDeleteAndTheReasonNotRetry() {
        let refused = DownloadTransferPresentation(task: failed(DownloadManager.storedMessage(
            for: DownloadTransferError.blockedRedirect(nil))), groupTitle: "Harbor")
        #expect(refused.primaryAction == nil)
        #expect(refused.secondaryActions == [.delete])
        #expect(refused.cannotRetryNote == DownloadRetryPolicy.cannotRetryNote)
        let busy = DownloadTransferPresentation(task: failed(DownloadManager.storedMessage(
            for: DownloadTransferError.badHTTPStatus(503))), groupTitle: "Harbor")
        #expect(busy.primaryAction == .retry && busy.cannotRetryNote == nil)
    }

    @Test func retryingARefusedAddressGivesTheSameReasonAndStartsNothing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("retry-refusal-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let reason = DownloadManager.storedMessage(for: DownloadTransferError.blockedRedirect(nil))
        let task = failed(reason)
        try await database.saveDownloadTask(task)
        let manager = DownloadManager(database: database, downloadsDirectory: root, performer: { _, _, _ in
            Issue.record("Retry must not start a transfer for a refused address")
            throw CancellationError()
        }, resumePersistedDownloadsOnInit: false)
        await #expect(throws: DownloadRetryRefusal(reason: reason)) {
            try await manager.retryDownload(id: task.id)
        }
        let after = try #require(try await database.fetchDownloadTask(id: task.id))
        #expect(after.status == .failed && after.errorMessage == reason)
    }
}
