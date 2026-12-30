import Foundation
import Darwin
import AVFoundation
import CoreGraphics
import CoreVideo
import ImageIO
import UniformTypeIdentifiers
import VideoToolbox

/// One optional artwork job, independent of the ordered history writer.
@MainActor
final class ResumeFrameCaptureSlot {
    private var task: Task<Void, Never>?
    private var id: UUID?

    @discardableResult
    func start(_ work: @escaping @MainActor (@MainActor () -> Bool) async -> Void) -> Bool {
        guard id == nil else { return false }
        let request = UUID()
        id = request
        task = Task(priority: .utility) { @MainActor [weak self] in
            defer {
                if self?.id == request {
                    self?.id = nil
                    self?.task = nil
                }
            }
            guard !Task.isCancelled, self?.id == request else { return }
            await work { [weak self] in !Task.isCancelled && self?.id == request }
        }
        return true
    }

    func retire() {
        id = nil
        task?.cancel()
        task = nil
    }
}

/// Captures and stores the "last frame" thumbnails shown on Continue Watching tiles.
///
/// Every capture is best-effort: callers MUST have a fallback (e.g. the metadata backdrop)
/// because the caches directory can be evicted by the OS, some streams can't be decoded
/// to a still, and stereo/3D frames are intentionally skipped (a raw side-by-side frame
/// would look squished as a thumbnail).
///
/// Frames are encoded to JPEG `Data` at the capture site so that no non-`Sendable`
/// `CGImage` ever crosses a concurrency boundary.
enum FrameCaptureService {
    private static let subdirectory = "VPStudio/frames"
    private static let maxPixelWidth = 960
    private static let jpegQuality = 0.7
    private static let maximumStoredFrameBytes = 12 * 1_024 * 1_024

    struct StoredFrame: Sendable {
        let url: URL
        let modificationDate: Date?
        fileprivate let byteCount: Int

        /// The thumbnail loader calls this off the main actor. Keep the read
        /// bounded even if the cache entry changed after its metadata was read.
        func jpegData() -> Data? {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: byteCount + 1),
                  data.count == byteCount, data.starts(with: [0xFF, 0xD8]),
                  data.suffix(2).elementsEqual([0xFF, 0xD9]) else { return nil }
            return data
        }
    }

    // MARK: - Paths

    static func framesDirectory() -> URL? {
        guard let dir = framesDirectoryLocation(fileManager: .default) else { return nil }
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private static func framesDirectoryLocation(fileManager: FileManager) -> URL? {
        fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent(subdirectory, isDirectory: true)
    }

    static func fileName(mediaId: String, episodeId: String?) -> String {
        let base = episodeId.map { "\(mediaId)-\($0)" } ?? mediaId
        let allowed = CharacterSet.alphanumerics
        let sanitized = String(String.UnicodeScalarView(base.unicodeScalars.map { scalar in
            allowed.contains(scalar) || scalar == "-" || scalar == "_" ? scalar : "_"
        }))
        return sanitized + ".jpg"
    }

    static func fileURL(mediaId: String, episodeId: String?) -> URL? {
        framesDirectory()?.appendingPathComponent(fileName(mediaId: mediaId, episodeId: episodeId))
    }

    /// Resolves only a regular, bounded file inside the managed cache.
    /// This performs filesystem I/O; use it from the artwork loading task.
    static func storedFrame(from path: String?, fileManager: FileManager = .default) -> StoredFrame? {
        guard let path = path?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty,
              let directory = framesDirectoryLocation(fileManager: fileManager)?.resolvingSymlinksInPath()
        else { return nil }
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let directoryPath = directory.path.hasSuffix("/") ? directory.path : directory.path + "/"
        guard url.path.hasPrefix(directoryPath),
              let attributes = try? fileManager.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let fileSize = (attributes[.size] as? NSNumber)?.intValue,
              (4...maximumStoredFrameBytes).contains(fileSize)
        else { return nil }
        return StoredFrame(url: url, modificationDate: attributes[.modificationDate] as? Date, byteCount: fileSize)
    }

    // MARK: - Capture

    /// Generates a still (as JPEG data) from a raw `AVPlayer`'s asset at the given time.
    /// Uses `AVAssetImageGenerator`, which works for the standard `AVPlayer` engine.
    /// Encoding happens inside the completion handler so only `Data` crosses back.
    static func captureAVPlayerFrameJPEG(asset: AVAsset, at time: CMTime,
                                         authorizesDecodedTime: @escaping @Sendable (TimeInterval) -> Bool = { _ in true }) async -> Data? {
        // AVAssetImageGenerator creates its own asset reader. For remote/debrid
        // URLs that means a second HTTP range connection competing with live
        // playback (and can consume a single-connection token). Continue
        // Watching falls back to metadata artwork for remote streams; only local
        // files are eligible for generator-based capture.
        guard shouldUseImageGenerator(for: asset) else { return nil }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
        generator.maximumSize = CGSize(width: maxPixelWidth, height: maxPixelWidth)
        let cancellation = ImageGeneratorCancellationBox(generator: generator)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
                let didStart = cancellation.start(times: [NSValue(time: time)]) { _, image, actualTime, _, _ in
                    // The image generator's tolerance can cross a chapter boundary.
                    let jpeg = authorizesDecodedTime(actualTime.seconds) ? image.flatMap(encodeResumeJPEG) : nil
                    continuation.resume(returning: jpeg)
                }
                if !didStart {
                    continuation.resume(returning: nil)
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    static func shouldUseImageGenerator(for asset: AVAsset) -> Bool {
        guard let urlAsset = asset as? AVURLAsset else { return false }
        return urlAsset.url.isFileURL
    }

    /// The active output can still carry a frame from before a seek or
    /// chapter change. Neither the requested clock nor the mount proves its PTS.
    static func acceptsRenderedResumeTime(
        _ displayed: TimeInterval, requested: TimeInterval, bounds: PlayerEpisodeChapterBounds?
    ) -> Bool {
        displayed.isFinite && displayed >= 0 && requested.isFinite && requested >= 0
            && abs(displayed - requested) <= 0.5
            && bounds?.contains(requested) != false && bounds?.contains(displayed) != false
    }

    /// Convert the read-only decoded picture off the UI actor. VideoToolbox
    /// does not need a secondary decoder or a Core Image rendering context.
    nonisolated static func encodeRenderedResumeJPEG(_ sample: CVReadOnlyPixelBuffer) -> Data? {
        guard !Task.isCancelled else { return nil }
        return sample.withUnsafeBuffer { buffer in
            var image: CGImage?
            guard VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image) == noErr,
                  let image, !Task.isCancelled else { return nil }
            return encodeResumeJPEG(image)
        }
    }

    /// This is an artwork policy, not a decode-readiness check. A scrubber
    /// must still show black frames at their real time.
    nonisolated static func encodeResumeJPEG(_ image: CGImage) -> Data? {
        guard isUsableResumeArtwork(image) else { return nil }
        return encodeJPEG(image)
    }

    /// Reject obvious fades, solid frames, and nearly empty black slates.
    /// Use a tiny color sample and retain dark frames with visible structure.
    nonisolated static func isUsableResumeArtwork(_ image: CGImage) -> Bool {
        let width = 32, height = 18, stride = width * 4
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: stride, space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self)
        else { return false }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(rect)
        context.interpolationQuality = .medium
        context.draw(image, in: rect)
        var minimum = (255, 255, 255), maximum = (0, 0, 0), nonBlack = 0
        // Ignore one sample at the edge to avoid counting decoder border
        // artifacts as visible picture detail.
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let offset = y * stride + 4 * x
                let red = Int(bytes[offset]), green = Int(bytes[offset + 1]), blue = Int(bytes[offset + 2])
                minimum = (min(minimum.0, red), min(minimum.1, green), min(minimum.2, blue))
                maximum = (max(maximum.0, red), max(maximum.1, green), max(maximum.2, blue))
                if max(red, green, blue) > 12 { nonBlack += 1 }
            }
        }
        let count = (width - 2) * (height - 2)
        return nonBlack * 100 > count * 2
            && max(maximum.0 - minimum.0, maximum.1 - minimum.1, maximum.2 - minimum.2) >= 8
    }

    /// Encodes a CGImage to downscaled JPEG `Data`. Safe to call from any isolation domain.
    static func encodeJPEG(_ image: CGImage) -> Data? {
        let scaled = downscaled(image) ?? image
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, scaled, [
            kCGImageDestinationLossyCompressionQuality: jpegQuality
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    // MARK: - Storage

    struct StagedFrame: Sendable {
        fileprivate let temporaryURL: URL
        fileprivate let destinationURL: URL

        /// Same-directory rename only. The JPEG bytes have already been
        /// written. Call after rechecking frame ownership and privacy.
        func publish() -> String? {
            let moved = temporaryURL.withUnsafeFileSystemRepresentation { source in
                destinationURL.withUnsafeFileSystemRepresentation { destination in
                    guard let source, let destination else { return false }
                    return Darwin.rename(source, destination) == 0
                }
            }
            return moved ? destinationURL.path : nil
        }

        func discard() {
            try? FileManager.default.removeItem(at: temporaryURL)
        }
    }

    /// Write off the UI actor, without altering the JPEG used by an existing
    /// history row. Cancellation or loss of ownership discards this file.
    static func stage(jpegData: Data, mediaId: String, episodeId: String?,
                      fileManager: FileManager = .default) -> StagedFrame? {
        guard !Task.isCancelled, (4...maximumStoredFrameBytes).contains(jpegData.count),
              let directory = framesDirectoryLocation(fileManager: fileManager) else { return nil }
        let temporary = directory.appendingPathComponent(".frame-\(UUID().uuidString).pending")
        let destination = directory.appendingPathComponent(fileName(mediaId: mediaId, episodeId: episodeId))
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try jpegData.write(to: temporary, options: .withoutOverwriting)
            return .init(temporaryURL: temporary, destinationURL: destination)
        } catch {
            try? fileManager.removeItem(at: temporary)
            return nil
        }
    }

    /// Writes JPEG data to disk keyed by media/episode. Returns the file path on success.
    @discardableResult
    static func store(jpegData: Data, mediaId: String, episodeId: String?) -> String? {
        guard let url = fileURL(mediaId: mediaId, episodeId: episodeId) else { return nil }
        do {
            try jpegData.write(to: url, options: .atomic)
            return url.path
        } catch {
            return nil
        }
    }

    static func removeFrame(mediaId: String, episodeId: String?) {
        guard let url = fileURL(mediaId: mediaId, episodeId: episodeId) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - Helpers

    private static func downscaled(_ image: CGImage) -> CGImage? {
        let width = image.width
        let height = image.height
        let longestSide = max(width, height)
        guard longestSide > maxPixelWidth, width > 0, height > 0 else { return nil }
        let scale = Double(maxPixelWidth) / Double(longestSide)
        let newWidth = Int(Double(width) * scale)
        let newHeight = Int(Double(height) * scale)
        guard newWidth > 0, newHeight > 0,
              let context = CGContext(
                data: nil,
                width: newWidth,
                height: newHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: newWidth, height: newHeight))
        return context.makeImage()
    }
}

private final class ImageGeneratorCancellationBox: @unchecked Sendable {
    private let lock = NSLock()
    private let generator: AVAssetImageGenerator
    private var isCancelled = false

    init(generator: AVAssetImageGenerator) {
        self.generator = generator
    }

    func start(
        times: [NSValue],
        completion: @escaping AVAssetImageGeneratorCompletionHandler
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isCancelled else { return false }
        generator.generateCGImagesAsynchronously(
            forTimes: times,
            completionHandler: completion
        )
        return true
    }

    func cancel() {
        lock.lock()
        isCancelled = true
        generator.cancelAllCGImageGeneration()
        lock.unlock()
    }
}
