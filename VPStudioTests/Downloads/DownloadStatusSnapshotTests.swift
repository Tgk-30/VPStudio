import GRDB
import Testing
@testable import VPStudio

@Suite("Detail download status projection")
struct DownloadStatusSnapshotTests {
    @Test func readsOnlyRequestedIDsAndStatusAcrossBatches() throws {
        let queue = try DatabaseQueue()
        try queue.write { db in
            try db.execute(sql: "CREATE TABLE download_tasks (id TEXT PRIMARY KEY, status TEXT, destinationPath TEXT)")
            let count = 770
            for i in 0..<count {
                let status = DownloadStatus.allCases[i % DownloadStatus.allCases.count]
                try db.execute(sql: "INSERT INTO download_tasks VALUES (?, ?, ?)",
                               arguments: ["id-\(i)", status.rawValue, "/unused/\(i).mp4"])
            }
            let indices = stride(from: 1, to: count, by: 2)
            var expected = Dictionary(uniqueKeysWithValues: indices.map { i in
                ("id-\(i)", DownloadStatus.allCases[i % DownloadStatus.allCases.count])
            })
            try db.execute(sql: "INSERT INTO download_tasks VALUES ('legacy', 'unknown', NULL), ('empty', NULL, NULL)")
            expected["legacy"] = .queued
            expected["empty"] = .queued
            let requested = Set(expected.keys).union(["missing"])
            var reads: [String] = []
            db.trace { reads.append($0.description) }
            let snapshot = try DownloadStatusSnapshot.read(in: db, taskIDs: requested)
            db.trace()
            #expect(snapshot == expected)
            // GRDB may first read SQLite schema metadata. Count the
            // actual task-table reads, not those schema lookups.
            let taskReads = reads.filter { $0.contains(#"FROM "download_tasks""#) }
            #expect(taskReads.count == 2)
            let columnList = #"SELECT "id", "status" FROM "download_tasks""#
            #expect(taskReads.allSatisfy { $0.hasPrefix(columnList) && $0.contains("WHERE") })
        }
    }

    @Test func noRequestedRowsDoesNotTouchTheDatabaseAndReadFailureIsNotAnEmptySnapshot() throws {
        let queue = try DatabaseQueue()
        try queue.read { db in
            let empty = try DownloadStatusSnapshot.read(in: db, taskIDs: [])
            #expect(empty.isEmpty)
            #expect(throws: DatabaseError.self) {
                try DownloadStatusSnapshot.read(in: db, taskIDs: ["missing"])
            }
        }
    }
}
