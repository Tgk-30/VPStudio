import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#if canImport(QuickLookThumbnailing)
import QuickLookThumbnailing
#endif

/// Seam for producing a PNG preview thumbnail from an imported model environment
/// (`.usdz` / `.reality`). Kept behind a protocol so imports can be tested without
/// a real QuickLook representation, and so platforms without QuickLook thumbnailing
/// still compile.
///
/// Implementations must never throw and must return `nil` on any failure so that a
/// missing thumbnail degrades gracefully to the generic placeholder instead of
/// failing the import.
protocol EnvironmentModelThumbnailProviding: Sendable {
    /// Renders `url` to PNG data whose largest side is at most `maximumDimension`
    /// points. Returns `nil` if a thumbnail could not be produced.
    func pngThumbnailData(for url: URL, maximumDimension: CGFloat) async -> Data?
}

#if canImport(QuickLookThumbnailing)
/// Real provider backed by `QLThumbnailGenerator`. Requests the system's best
/// thumbnail representation for the model file and encodes it to PNG. Any failure
/// (unsupported file, generator error, encode failure) resolves to `nil`.
struct QuickLookModelThumbnailProvider: EnvironmentModelThumbnailProviding {
    /// Upper bound on how long a single untrusted-model thumbnail may take before
    /// it is abandoned. A pathological imported model can't stall the import
    /// indefinitely; on timeout the request is cancelled and the import falls back
    /// to the generic placeholder.
    static let generationTimeout: Duration = .seconds(12)

    func pngThumbnailData(for url: URL, maximumDimension: CGFloat) async -> Data? {
        let dimension = max(1, maximumDimension)
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: dimension, height: dimension),
            scale: 1,
            representationTypes: .thumbnail
        )

        // The timed request resumes the caller directly on timeout. A task-group race
        // is insufficient: leaving the group still waits for the generation child, so
        // a QuickLook request that never invokes its callback could hang the import.
        let box = QuickLookRequestBox(request)
        return await TimedThumbnailRequest(
            start: { deliver in
                QLThumbnailGenerator.shared.generateBestRepresentation(for: box.request) { representation, _ in
                    // Encode inside the completion handler so a non-Sendable
                    // `CGImage` never crosses the continuation boundary.
                    deliver(representation.flatMap { QuickLookModelThumbnailProvider.encodePNG($0.cgImage) })
                }
            },
            cancel: { QLThumbnailGenerator.shared.cancel(box.request) }
        ).generate(timeout: Self.generationTimeout)
    }

    /// The QuickLook request is not Sendable; it is only read, never mutated, after creation.
    private final class QuickLookRequestBox: @unchecked Sendable {
        let request: QLThumbnailGenerator.Request
        init(_ request: QLThumbnailGenerator.Request) { self.request = request }
    }

    /// Encodes a `CGImage` to PNG `Data`. Mirrors the `CGImageDestination` pattern in
    /// `FrameCaptureService`. Returns `nil` on any failure.
    private static func encodePNG(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
#endif

/// Coordinates a thumbnail callback, a timeout and caller cancellation as a single
/// resumed-once operation. On timeout or cancellation the underlying request is
/// cancelled and the caller resumes immediately with `nil`, even if the generator
/// never calls back. A late callback is ignored. All mutable state is serialized;
/// only immutable PNG `Data` crosses the continuation boundary.
final class TimedThumbnailRequest: @unchecked Sendable {
    typealias Start = @Sendable (_ deliver: @escaping @Sendable (Data?) -> Void) -> Void

    private let lock = NSLock()
    private let start: Start
    private let cancelRequest: @Sendable () -> Void
    private var continuation: CheckedContinuation<Data?, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var isFinished = false

    init(start: @escaping Start, cancel: @escaping @Sendable () -> Void) {
        self.start = start
        self.cancelRequest = cancel
    }

    func generate(timeout: Duration) async -> Data? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
                guard install(continuation) else {
                    continuation.resume(returning: nil)
                    return
                }

                let timeoutTask = Task { [self] in
                    do {
                        try await Task.sleep(for: timeout)
                    } catch {
                        return
                    }
                    finish(returning: nil, cancelRequest: true)
                }
                install(timeoutTask: timeoutTask)
                guard isActive else { return }

                start { [self] data in finish(returning: data, cancelRequest: false) }
            }
        } onCancel: { [self] in
            finish(returning: nil, cancelRequest: true)
        }
    }

    private var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !isFinished
    }

    private func install(_ continuation: CheckedContinuation<Data?, Never>) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isFinished else { return false }
        self.continuation = continuation
        return true
    }

    private func install(timeoutTask: Task<Void, Never>) {
        lock.lock()
        let shouldCancel = isFinished
        if !shouldCancel {
            self.timeoutTask = timeoutTask
        }
        lock.unlock()
        if shouldCancel {
            timeoutTask.cancel()
        }
    }

    private func finish(returning data: Data?, cancelRequest shouldCancel: Bool) {
        lock.lock()
        guard !isFinished else {
            lock.unlock()
            return
        }
        isFinished = true
        let continuation = continuation
        self.continuation = nil
        let timeoutTask = timeoutTask
        self.timeoutTask = nil
        lock.unlock()

        if shouldCancel {
            cancelRequest()
        }
        timeoutTask?.cancel()
        continuation?.resume(returning: data)
    }
}

/// No-op provider used where QuickLook thumbnailing is unavailable (e.g. a host
/// tooling build). Always returns `nil`, so model imports fall back to the generic
/// placeholder without failing.
struct NoopEnvironmentModelThumbnailProvider: EnvironmentModelThumbnailProviding {
    func pngThumbnailData(for url: URL, maximumDimension: CGFloat) async -> Data? { nil }
}
