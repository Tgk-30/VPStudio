import AVFoundation
import Foundation

/// A one-shot metadata asset, never a player asset or a second network client.
/// The caller transfers a validated/pinned reader. AVFoundation sees only an
/// opaque custom URL, with every byte supplied by that same reader. Pending
/// reads are cancelled and drained before a catalog read returns.
final class NativeISOAssetSource: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    enum Failure: Error, Equatable {
        case invalidConfiguration, alreadyStarted, stopped, invalidRequest
        case invalidLength, deliveryLimit, requestLimit, truncated
    }

    struct Snapshot: Sendable {
        var requests = 0
        var deliveredBytes = 0
        var activeRequests = 0
        var peakActiveRequests = 0
        var stopped = false
    }

    private struct Pending {
        let request: AVAssetResourceLoadingRequest
        var offset: Int64
        let end: Int64
    }

    private let reader: any NativeMediaByteReader
    private let asset: AVURLAsset
    private let queue = DispatchQueue(label: "VPStudio.NativeISOCatalog", qos: .userInitiated)
    private let lock = NSLock()
    private let maximumDeliveryBytes: Int
    private let expectedSourceLength: Int64?
    private var started = false
    private var cancelledByCaller = false
    private var firstFailure: Error?
    private var statistics = Snapshot()
    // Only the serial resource-loading queue accesses these values.
    private var length: Int64 = 0
    private var pending: [ObjectIdentifier: Pending] = [:]

    var snapshot: Snapshot { lock.withLock { statistics } }

    init(reader: any NativeMediaByteReader, maximumDeliveryBytes: Int = 32 * 1_024 * 1_024,
         expectedSourceLength: Int64? = nil) throws {
        guard maximumDeliveryBytes > 0, maximumDeliveryBytes <= 64 * 1_024 * 1_024 else { throw Failure.invalidConfiguration }
        self.reader = reader
        self.maximumDeliveryBytes = maximumDeliveryBytes
        self.expectedSourceLength = expectedSourceLength
        let url = URL(string: "vpstudio-iso://\(UUID().uuidString.lowercased())/source.mp4")!
        asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true,
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
        super.init()
        asset.resourceLoader.setDelegate(self, queue: queue)
    }

    deinit { stop() }

    @concurrent
    func readCatalog(maximumSamples: Int = 1_000_000,
                     localSubtitle: NativeLocalEmbeddedTextCopy.Selection? = nil,
                     requiresProgressiveCaptionTrack: Bool = false) async throws -> NativeISOSampleCatalog {
        guard maximumSamples > 0, maximumSamples <= 1_000_000 else { throw NativeISOSampleCatalog.Failure.limitExceeded }
        return try await readMetadata { asset, sourceLength in
            try await NativeISOSampleCatalog.read(asset: asset, sourceLength: sourceLength,
                maximumSamples: maximumSamples, localSubtitle: localSubtitle,
                requiresProgressiveCaptionTrack: requiresProgressiveCaptionTrack)
        }
    }

    @concurrent
    func hasAVCHigh10Video() async throws -> Bool {
        try await readMetadata { asset, _ in
            let tracks = try await asset.loadTracks(withMediaType: .video)
            guard tracks.count == 1, let track = tracks.first else { return false }
            let formats = try await track.load(.formatDescriptions)
            guard formats.count == 1, let format = formats.first else { return false }
            // Profile alone is not enough. Use the same avcC validation as
            // the complete authored index, without walking any samples.
            return NativeISOSampleCatalog.Format(description: format).avcHigh10Configuration != nil
        }
    }

    @concurrent
    private func readMetadata<Result: Sendable>(
        _ read: @Sendable (AVURLAsset, Int64) async throws -> Result
    ) async throws -> Result {
        try lock.withLock {
            guard !started else { throw Failure.alreadyStarted }
            guard !statistics.stopped else { throw Failure.stopped }
            started = true
        }
        return try await withTaskCancellationHandler {
            do {
                try Task.checkCancellation()
                let sourceLength = try await loadLength()
                let result = try await read(asset, sourceLength)
                try Task.checkCancellation()
                if let failure = readFailure { throw failure }
                stop()
                await drain()
                try Task.checkCancellation()
                if let failure = readFailure { throw failure }
                return result
            } catch {
                let failure: Error = Task.isCancelled ? CancellationError() : (readFailure ?? error)
                stop()
                await drain()
                throw failure
            }
        } onCancel: {
            self.cancel()
        }
    }

    func cancel() {
        lock.withLock { cancelledByCaller = true }
        stop()
    }

    private var readFailure: Error? {
        lock.withLock { firstFailure ?? (cancelledByCaller ? Failure.stopped : nil) }
    }

    private func stop() {
        let needsStop = lock.withLock {
            guard !statistics.stopped else { return false }
            statistics.stopped = true
            return true
        }
        guard needsStop else { return }
        reader.cancel()
        asset.cancelLoading()
    }

    private func loadLength() async throws -> Int64 {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    guard !self.snapshot.stopped else { throw Failure.stopped }
                    let length = try self.reader.size()
                    guard length > 0 else { throw Failure.invalidLength }
                    if let expected = self.expectedSourceLength, expected != length {
                        throw NativeStreamDeliveryIssue.fileChanged
                    }
                    self.length = length
                    continuation.resume(returning: length)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    private func drain() async {
        await withCheckedContinuation { continuation in
            queue.async {
                let requests = self.pending.values.map(\.request)
                self.pending.removeAll()
                self.updatePendingCount()
                for request in requests where !request.isCancelled && !request.isFinished {
                    request.finishLoading(with: CancellationError())
                }
                continuation.resume()
            }
        }
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        if snapshot.stopped {
            if !request.isCancelled && !request.isFinished { request.finishLoading(with: CancellationError()) }
            return true
        }
        do {
            guard request.request.url == asset.url, length > 0 else { throw Failure.invalidRequest }
            let count = lock.withLock { statistics.requests += 1; return statistics.requests }
            guard count <= 4_096, pending.count < 16 else { throw Failure.requestLimit }
            if let info = request.contentInformationRequest {
                info.contentType = AVFileType.mp4.rawValue
                info.contentLength = length
                info.isByteRangeAccessSupported = true
            }
            guard let data = request.dataRequest else { request.finishLoading(); return true }
            guard data.requestedOffset >= 0, data.requestedOffset <= length,
                  data.requestedLength >= 0 else { throw Failure.invalidRequest }
            let (requestedEnd, overflow) = data.requestedOffset.addingReportingOverflow(Int64(data.requestedLength))
            let end = data.requestsAllDataToEndOfResource ? length : requestedEnd
            guard (data.requestsAllDataToEndOfResource || !overflow), end >= data.requestedOffset,
                  end <= length else { throw Failure.invalidRequest }
            let offset = data.currentOffset == 0 ? data.requestedOffset : data.currentOffset
            guard offset >= data.requestedOffset, offset <= end else { throw Failure.invalidRequest }
            let key = ObjectIdentifier(request)
            guard pending[key] == nil else { throw Failure.invalidRequest }
            pending[key] = Pending(request: request, offset: offset, end: end)
            updatePendingCount()
            enqueue(key)
        } catch {
            if !request.isCancelled && !request.isFinished { request.finishLoading(with: error) }
            fail(error)
        }
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
        pending.removeValue(forKey: ObjectIdentifier(request))
        updatePendingCount()
    }

    private func updatePendingCount() {
        lock.withLock {
            statistics.activeRequests = pending.count
            statistics.peakActiveRequests = max(statistics.peakActiveRequests, pending.count)
        }
    }

    private func enqueue(_ key: ObjectIdentifier) {
        queue.async { [weak self] in self?.fulfill(key) }
    }

    private func fulfill(_ key: ObjectIdentifier) {
        guard var work = pending[key] else { return }
        if work.request.isCancelled || work.request.isFinished || snapshot.stopped {
            pending.removeValue(forKey: key)
            updatePendingCount()
            if !work.request.isCancelled && !work.request.isFinished { work.request.finishLoading(with: CancellationError()) }
            return
        }
        do {
            if work.offset == work.end {
                pending.removeValue(forKey: key)
                updatePendingCount()
                work.request.finishLoading()
                return
            }
            let budget = maximumDeliveryBytes - snapshot.deliveredBytes
            guard budget > 0 else { throw Failure.deliveryLimit }
            let amount = min(32 * 1_024, budget, Int(min(Int64(Int.max), work.end - work.offset)))
            guard try reader.seek(to: work.offset, relativeTo: SEEK_SET) == work.offset else { throw Failure.invalidRequest }
            var bytes = Data(count: amount)
            let read = try bytes.withUnsafeMutableBytes { buffer in
                try reader.read(into: buffer.baseAddress!.assumingMemoryBound(to: UInt8.self), count: amount)
            }
            guard read > 0, read <= amount else { throw Failure.truncated }
            guard !snapshot.stopped else { throw Failure.stopped }
            bytes.count = read
            guard let dataRequest = work.request.dataRequest else { throw Failure.invalidRequest }
            dataRequest.respond(with: bytes)
            lock.withLock { statistics.deliveredBytes += read }
            work.offset += Int64(read)
            pending[key] = work
            // Yield between chunks so cancellation and another requested range
            // are not held behind a whole-resource streaming loop.
            enqueue(key)
        } catch {
            pending.removeValue(forKey: key)
            updatePendingCount()
            if !work.request.isCancelled && !work.request.isFinished { work.request.finishLoading(with: error) }
            fail(error)
        }
    }

    private func fail(_ error: Error) {
        lock.withLock { if !statistics.stopped && firstFailure == nil { firstFailure = error } }
        stop()
    }
}
