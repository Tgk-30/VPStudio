#if os(visionOS)
import AVFoundation
import Foundation
import Observation

struct DownloadNative3DCopy: Hashable, Sendable {
    let id: String
    let url: URL
    let fileName: String
    let expectedBytes: Int64?

    init?(_ task: DownloadTask) {
        guard DownloadWatchCatalog.isReady(task), let url = task.destinationURL else { return nil }
        self.id = task.id
        self.url = url
        self.fileName = task.fileName
        self.expectedBytes = task.expectedPlaybackBytes
    }
}

/// A shelf label isn't launch authority. Bind the actual multiview check to
/// the managed file that was inspected, not just its path and byte count.
struct DownloadNative3DProof: Sendable {
    fileprivate let copy: DownloadNative3DCopy
    fileprivate let representation: NativeMediaFileReader.RepresentationPin

    func stillDescribes(_ stream: StreamInfo) -> Bool {
        stream.managedDownloadID == copy.id && stream.localCheckpointFingerprint != nil && stream.fileName == copy.fileName
            && stream.streamURL.standardizedFileURL == copy.url.standardizedFileURL
            && representation.stillDescribes(stream.streamURL)
    }

    func apply(to request: PlayerSessionRequest) throws -> PlayerSessionRequest {
        guard request.playbackScope == .downloadsOnly,
              let stream = request.stream.withVerifiedNative3D(self) else { throw DownloadWatchPlaybackError.copyChanged }
        var checked = request
        checked.availableStreams = request.availableStreams.map { candidate in
            candidate == request.stream && candidate.matchesPlaybackRequest(request.stream) ? stream : candidate
        }
        checked.stream = stream
        return checked
    }
}

enum DownloadNative3DProbe: Equatable, Sendable {
    case native3D
    case other
    case unavailable

    static func inspect(_ copy: DownloadNative3DCopy,
                        directory: URL = DownloadPlaybackPolicy.downloadsDirectory()) async -> Self {
        await inspectForPlayback(copy, directory: directory).format
    }

    @concurrent
    static func inspectForPlayback(_ copy: DownloadNative3DCopy,
                                   directory: URL = DownloadPlaybackPolicy.downloadsDirectory()) async
        -> (format: Self, proof: DownloadNative3DProof?) {
        // Use only existing managed movie files. Never resolve a link, inspect
        // an indexer result, or follow references inside a QuickTime movie.
        guard !Task.isCancelled,
              let local = DownloadPlaybackPolicy.managedDestination(fromStoredPath: copy.url.path,
                  in: directory, expectedBytes: copy.expectedBytes),
              local == copy.url.standardizedFileURL,
              DownloadPlaybackPolicy.isAvailable(local, expectedBytes: copy.expectedBytes) else { return (.unavailable, nil) }
        guard ["mov", "mp4", "m4v"].contains(local.pathExtension.lowercased()) else { return (.other, nil) }
        guard let reader = try? NativeMediaFileReader(url: local), let size = try? reader.size(), size > 0,
              copy.expectedBytes.map({ $0 == size }) ?? true else { return (.unavailable, nil) }
        let representation = reader.representationPin
        let asset = AVURLAsset(url: local, options: [
            AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue)
        ])
        do {
            let format = try await SpatialVideoTitleDetector.loadAssetFormat(from: asset)
            guard !Task.isCancelled, representation.stillDescribes(local) else { return (.unavailable, nil) }
            guard format == .multiviewHEVC else { return (.other, nil) }
            guard try await asset.load(.isPlayable), !Task.isCancelled,
                  representation.stillDescribes(local) else { return (.unavailable, nil) }
            return (.native3D, .init(copy: copy, representation: representation))
        } catch {
            return (.unavailable, nil)
        }
    }
}

@MainActor @Observable
final class DownloadNative3DCollection {
    private typealias Result = (DownloadNative3DCopy, DownloadNative3DProbe)
    private struct Batch {
        let id = UUID()
        let task: Task<[Result], Never>
    }

    struct Snapshot: Equatable {
        var matches: Set<DownloadNative3DCopy> = []
        var checked = 0
        var total = 0
        var unavailable = 0

        var isChecking: Bool { checked < total }
    }

    private(set) var snapshot = Snapshot()
    private(set) var refreshRevision: UInt64 = 0
    @ObservationIgnored private var evidence: [DownloadNative3DCopy: DownloadNative3DProbe] = [:]
    @ObservationIgnored private var scanID = UUID()
    @ObservationIgnored private var batch: Batch?

    func invalidate() {
        scanID = UUID()
        batch?.task.cancel()
        evidence.removeAll()
        snapshot = .init()
        refreshRevision &+= 1
    }

    func scan(_ copies: [DownloadNative3DCopy], inspect: @escaping @Sendable (DownloadNative3DCopy) async -> DownloadNative3DProbe) async {
        guard !Task.isCancelled else { return }
        let id = UUID()
        scanID = id
        let current = Set(copies)
        evidence = evidence.filter { current.contains($0.key) && $0.value != .unavailable }
        var next = Snapshot(matches: Set(evidence.compactMap { $0.value == .native3D ? $0.key : nil }),
                            checked: evidence.count, total: current.count)
        publish(next)
        if let previous = batch {
            previous.task.cancel()
            // Even an asset parser that is slow to acknowledge cancellation
            // must finish before the replacement scan opens more files.
            _ = await previous.task.value
            if batch?.id == previous.id { batch = nil }
        }
        // Process visible-order candidates with at most two metadata reads
        // in flight. Batch publication to avoid rebuilding a lazy shelf
        // once per file when a drive returns many results at once.
        var queued = Set<DownloadNative3DCopy>()
        let pending = copies.filter { evidence[$0] == nil && queued.insert($0).inserted }
        for offset in stride(from: 0, to: pending.count, by: 2) {
            guard !Task.isCancelled, scanID == id else { return }
            let pair = Array(pending[offset ..< min(offset + 2, pending.count)])
            let worker = Task {
                await withTaskGroup(of: Result.self) { group in
                    for copy in pair { group.addTask { (copy, await inspect(copy)) } }
                    var values: [Result] = []
                    for await value in group { values.append(value) }
                    return values
                }
            }
            let currentBatch = Batch(task: worker)
            batch = currentBatch
            let results = await withTaskCancellationHandler {
                await worker.value
            } onCancel: { worker.cancel() }
            if batch?.id == currentBatch.id { batch = nil }
            guard !Task.isCancelled, scanID == id else { return }
            for (copy, result) in results {
                evidence[copy] = result
                next.checked += 1
                if result == .native3D { next.matches.insert(copy) }
                if result == .unavailable { next.unavailable += 1 }
            }
            if next.checked == next.total || (offset + 2).isMultiple(of: 8) { publish(next) }
        }
    }

    private func publish(_ next: Snapshot) {
        if snapshot != next { snapshot = next }
    }
}
#endif
