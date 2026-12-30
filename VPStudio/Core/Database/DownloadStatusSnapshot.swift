import GRDB

/// The source buttons need queue status, never transport state or file paths.
/// Read all batches in the caller's single database snapshot.
enum DownloadStatusSnapshot {
    private struct StatusRow: FetchableRecord {
        let id: String
        let status: DownloadStatus

        init(row: Row) {
            id = row[DownloadTask.Columns.id]
            let rawStatus = (row[DownloadTask.Columns.status] as String?) ?? DownloadStatus.queued.rawValue
            status = DownloadStatus(rawValue: rawStatus) ?? .queued
        }
    }

    static func read(in db: Database, taskIDs: Set<String>) throws -> [String: DownloadStatus] {
        guard !taskIDs.isEmpty else { return [:] }
        let ids = taskIDs.sorted()
        var result: [String: DownloadStatus] = [:]
        result.reserveCapacity(ids.count)
        for offset in stride(from: 0, to: ids.count, by: 256) {
            let batch = Array(ids[offset..<min(offset + 256, ids.count)])
            let rows = try DownloadTask
                .filter(batch.contains(DownloadTask.Columns.id))
                .select(DownloadTask.Columns.id, DownloadTask.Columns.status)
                .asRequest(of: StatusRow.self)
                .fetchAll(db)
            for row in rows { result[row.id] = row.status }
        }
        return result
    }

    private struct FailureRow: FetchableRecord {
        let id: String
        let message: String?

        init(row: Row) {
            id = row[DownloadTask.Columns.id]
            message = row[DownloadTask.Columns.errorMessage]
        }
    }

    /// Failed downloads whose stored reason Retry can't change
    /// (`DownloadRetryPolicy`), with that reason: the source row then offers
    /// no Retry, as the Downloads page doesn't.
    static func retryRefusals(in db: Database, taskIDs: Set<String>) throws -> [String: String] {
        guard !taskIDs.isEmpty else { return [:] }
        let ids = taskIDs.sorted()
        var result: [String: String] = [:]
        for offset in stride(from: 0, to: ids.count, by: 256) {
            let batch = Array(ids[offset..<min(offset + 256, ids.count)])
            let rows = try DownloadTask
                .filter(batch.contains(DownloadTask.Columns.id))
                .filter(DownloadTask.Columns.status == DownloadStatus.failed.rawValue)
                .select(DownloadTask.Columns.id, DownloadTask.Columns.errorMessage)
                .asRequest(of: FailureRow.self)
                .fetchAll(db)
            for row in rows {
                guard let message = row.message,
                      DownloadRetryPolicy.outcome(forStoredMessage: message) == .chooseAnotherVersion else { continue }
                result[row.id] = message
            }
        }
        return result
    }
}
