import Foundation
import Observation

struct DownloadsStorageSnapshot: Equatable, Sendable {
    let totalBytes: Int64
    let availableBytes: Int64?
    let readyBytes: Int64
    let readyFileCount: Int

    init(totalBytes: Int64, availableBytes: Int64?, readyBytes: Int64 = 0, readyFileCount: Int = 0) {
        self.totalBytes = max(0, totalBytes)
        self.availableBytes = availableBytes.flatMap { $0 >= 0 ? $0 : nil }
        self.readyBytes = max(0, readyBytes)
        self.readyFileCount = max(0, readyFileCount)
    }
}

struct DownloadStorageRequest: Equatable, Sendable {
    struct Copy: Hashable, Sendable {
        let path: String
        let expectedBytes: Int64?
    }

    let directory: URL
    let copies: Set<Copy>

    init(directory: URL, tasks: [DownloadTask]) {
        self.directory = directory
        self.copies = Set(tasks.compactMap { task in
            guard task.status == .completed, let path = task.destinationPath else { return nil }
            return Copy(path: path, expectedBytes: task.expectedPlaybackBytes.flatMap { $0 > 0 ? $0 : nil })
        })
    }
}

enum DownloadStorageProbe {
    enum Failure: Error { case directoryUnavailable }

    static func read(_ request: DownloadStorageRequest) async throws -> DownloadsStorageSnapshot {
        let worker = Task.detached(priority: .utility) { try measure(request) }
        return try await withTaskCancellationHandler {
            let value = try await worker.value
            try Task.checkCancellation()
            return value
        } onCancel: {
            worker.cancel()
        }
    }

    private static func measure(_ request: DownloadStorageRequest) throws -> DownloadsStorageSnapshot {
        try Task.checkCancellation()
        let directory = request.directory.standardizedFileURL
        guard directory.isFileURL,
              (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw Failure.directoryUnavailable
        }
        // Ask the destination's volume, not Documents. This reading does not
        // count purgeable storage as free space or infer zero from a failure.
        let volume = try? directory.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey])
        var countedPaths = Set<String>()
        var countedFiles = Set<NSObject>()
        var count = 0, bytes: Int64 = 0
        for copy in request.copies {
            try Task.checkCancellation()
            guard let file = DownloadPlaybackPolicy.managedDestination(fromStoredPath: copy.path, in: directory,
                    expectedBytes: copy.expectedBytes),
                  DownloadedMediaTypePolicy.allows(fileURL: file),
                  let v = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .fileResourceIdentifierKey]),
                  v.isRegularFile == true, v.isSymbolicLink != true, let size = v.fileSize, size > 0,
                  copy.expectedBytes.map({ $0 == Int64(size) }) ?? true,
                  countedPaths.insert(file.path).inserted else { continue }
            if let identity = v.fileResourceIdentifier as? NSObject,
               !countedFiles.insert(identity).inserted { continue }
            count += 1
            bytes = bytes > Int64.max - Int64(size) ? Int64.max : bytes + Int64(size)
        }
        return DownloadsStorageSnapshot(totalBytes: Int64(volume?.volumeTotalCapacity ?? 0),
            availableBytes: volume?.volumeAvailableCapacity.map(Int64.init), readyBytes: bytes, readyFileCount: count)
    }
}

@MainActor @Observable
final class DownloadStorageWorkspace {
    enum Phase: Equatable {
        case checking
        case ready(DownloadsStorageSnapshot)
        case unavailable
    }

    private(set) var phase = Phase.checking
    private(set) var request: DownloadStorageRequest?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private let read: @Sendable (DownloadStorageRequest) async throws -> DownloadsStorageSnapshot

    init(read: @escaping @Sendable (DownloadStorageRequest) async throws -> DownloadsStorageSnapshot = DownloadStorageProbe.read) {
        self.read = read
    }

    func refresh(_ request: DownloadStorageRequest) async {
        guard !Task.isCancelled else { return }
        generation &+= 1
        let owner = generation
        self.request = request
        phase = .checking
        do {
            let value = try await read(request)
            guard generation == owner, !Task.isCancelled else { return }
            phase = .ready(value)
        } catch {
            guard generation == owner, !Task.isCancelled else { return }
            phase = .unavailable
        }
    }

    func invalidate() {
        generation &+= 1
        request = nil
        phase = .checking
    }
}
