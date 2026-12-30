import GRDB
import SwiftUI
import Testing
@testable import VPStudio

/// Turn AD (0c): after a download fails in a way Retry can't change (a
/// refused redirect), the Downloads page offers no Retry, and neither does
/// the same version's row in Sources. Both read `DownloadRetryPolicy`.
@Suite("Source row download retry")
struct SourceRowRetryPolicyTests {
    private static let refused = DownloadManager.storedMessage(for: DownloadTransferError.blockedRedirect(nil))
    private static let retryable = DownloadManager.storedMessage(for: DownloadTransferError.badHTTPStatus(503))

    @Test func theStoredReasonDecidesForFailedTasksOnly() throws {
        let queue = try DatabaseQueue()
        try queue.write { db in
            try db.execute(sql: "CREATE TABLE download_tasks (id TEXT PRIMARY KEY, status TEXT, errorMessage TEXT)")
            for (id, status, message) in [("refused", "failed", Self.refused), ("retryable", "failed", Self.retryable),
                                          ("unexplained", "failed", nil), ("done", "completed", Self.refused),
                                          ("other", "failed", Self.refused)] as [(String, String, String?)] {
                try db.execute(sql: "INSERT INTO download_tasks VALUES (?, ?, ?)", arguments: [id, status, message])
            }
            let refusals = try DownloadStatusSnapshot.retryRefusals(
                in: db, taskIDs: ["refused", "retryable", "unexplained", "done", "missing"])
            #expect(refusals == ["refused": Self.refused], "only the requested failed task Retry can't help")
            #expect(try DownloadStatusSnapshot.retryRefusals(in: db, taskIDs: []).isEmpty)
        }
    }

    private func key() -> DetailSourceDownloadKey {
        DetailSourceDownloadKey(mediaID: "film", mediaType: .movie, episodeID: nil, episode: nil,
                                infoHash: "refused-version", authority: .localDebrid)
    }

    @Test func aRefusedFailureCannotBeRetriedFromTheRowButARetryableOneCan() throws {
        var downloads = DetailSourceDownloads()
        let key = key()
        let started = downloads.begin(for: key)
        let request = try #require(started)
        downloads.update(key, requestID: request, state: .downloading, taskID: "task")

        downloads.refresh(["task": .failed], for: downloads.taskIDs, retryRefusals: ["task": Self.refused])
        #expect(downloads.state(for: key) == .failed)
        #expect(downloads.retryRefusal(for: key) == Self.refused)
        #expect(downloads.begin(for: key) == nil, "no new attempt for a refused version")

        // The same task read again without a refusal (an older stored row) is retryable.
        downloads.refresh(["task": .failed], for: downloads.taskIDs, retryRefusals: [:])
        #expect(downloads.retryRefusal(for: key) == nil)
        #expect(downloads.begin(for: key) != nil)
    }

    @Test func aFailureBeforeAnyTaskFollowsThePolicyToo() throws {
        var downloads = DetailSourceDownloads()
        let key = key()
        let started = downloads.begin(for: key)
        let request = try #require(started)
        downloads.update(key, requestID: request, state: .failed, retryRefusal: "No file in this version.")
        #expect(downloads.begin(for: key) == nil)
        let again = DetailSourceDownloads()
        #expect(again.retryRefusal(for: key) == nil)
    }

    #if os(visionOS)
    @MainActor @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func theRowShowsTheReasonInsteadOfRetry(size: DynamicTypeSize) async throws {
        let torrent = Fixtures.torrent(hash: String(format: "%040x", 77), title: "Harbor Lights 1080p",
                                       quality: .hd1080p, cached: true, indexerName: "Fixture", sizeBytes: 2_147_483_648)
        func row(_ refusal: String?) -> some View {
            ScrollView {
                TorrentResultRow(torrent: torrent, isPlayerOpening: .constant(false), playerOpeningError: .constant(nil),
                                 onPlay: { _ in Issue.record("Rendering must not play") },
                                 onDownload: { Issue.record("Rendering must not download") },
                                 downloadState: .failed, downloadRetryRefusal: refusal)
            }
            .environment(\.dynamicTypeSize, size)
        }
        let refused = SwiftUIViewDiagnosticHost.LiveHost(row(Self.refused), width: 640, height: 1_200)
        defer { refused.close() }
        let shown = await SwiftUIViewDiagnosticHost.waitUntil { refused.accessibleText().contains { $0.contains("Download failed") } }
        try #require(shown, "\(refused.accessibleText())")
        let text = refused.accessibleText()
        #expect(!text.contains { $0.contains("Retry Download") }, "\(text)")
        #expect(text.contains { $0.contains(Self.refused) && $0.contains(DownloadRetryPolicy.cannotRetryVersionNote) }, "\(text)")

        // Control: a failure Retry can help still offers it.
        let retryable = SwiftUIViewDiagnosticHost.LiveHost(row(nil), width: 640, height: 1_200)
        defer { retryable.close() }
        let offered = await SwiftUIViewDiagnosticHost.waitUntil { retryable.accessibleText().contains { $0.contains("Retry Download") } }
        #expect(offered, "\(retryable.accessibleText())")
    }
    #endif
}
