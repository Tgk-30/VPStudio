import CoreGraphics
import Foundation
import Testing
@testable import VPStudio

@Suite("Saved Continue Watching artwork")
struct SavedFrameArtworkTests {
    @Test func referenceConstructionIsPureAndAChangedCheckpointInvalidatesTheSamePath() throws {
        var history = WatchHistory(id: "history", mediaId: "media", title: "Movie",
                                   progress: 60, duration: 120, watchedAt: .now, isCompleted: false)
        #expect(SavedFrameArtworkReference(history: history) == nil)
        history.lastFrameImagePath = "/a-path-that-does-not-exist/frame.jpg"
        let before = try #require(SavedFrameArtworkReference(history: history))
        #expect(before.path == history.lastFrameImagePath)
        history.watchedAt = history.watchedAt.addingTimeInterval(1)
        let after = try #require(SavedFrameArtworkReference(history: history))
        #expect(before.path == after.path)
        #expect(before != after)
    }

    @Test func managedFrameUsesRealJPEGWithoutReadingTheWholeImageDuringLookup() throws {
        let (root, manager) = try fixtureRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let managed = root.appendingPathComponent("VPStudio/frames", isDirectory: true)
        let url = managed.appendingPathComponent("valid.jpg")
        #expect(FrameCaptureService.storedFrame(from: url.path, fileManager: manager) == nil)
        #expect(!manager.fileExists(atPath: managed.path))
        try manager.createDirectory(at: managed, withIntermediateDirectories: true)

        let context = try #require(CGContext(data: nil, width: 32, height: 18, bitsPerComponent: 8,
                                           bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.2, green: 0.7, blue: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 18))
        let image = try #require(context.makeImage())
        let data = try #require(FrameCaptureService.encodeJPEG(image))
        try data.write(to: url)
        let frame = try #require(FrameCaptureService.storedFrame(from: url.path, fileManager: manager))
        let encoded = try #require(frame.jpegData())
        let decoded = try #require(SecureArtworkImagePolicy.decodedThumbnail(from: encoded, maximumPixelSize: 768))
        #expect(decoded.width == 32)
        #expect(decoded.height == 18)

        // A different file after inspection must not overrun the admitted size.
        try (data + Data([0, 1])).write(to: url, options: .atomic)
        #expect(frame.jpegData() == nil)
    }

    @Test func rejectsSymlinkEscapesOversizedFilesAndCorruptBytes() throws {
        let (root, manager) = try fixtureRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let managed = root.appendingPathComponent("VPStudio/frames", isDirectory: true)
        try manager.createDirectory(at: managed, withIntermediateDirectories: true)
        let outside = root.appendingPathComponent("outside.jpg")
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: outside)
        let link = managed.appendingPathComponent("link.jpg")
        try manager.createSymbolicLink(at: link, withDestinationURL: outside)
        #expect(FrameCaptureService.storedFrame(from: link.path, fileManager: manager) == nil)

        let broken = managed.appendingPathComponent("broken.jpg")
        try Data([0xFF, 0xD8, 0, 0]).write(to: broken)
        let candidate = try #require(FrameCaptureService.storedFrame(from: broken.path, fileManager: manager))
        #expect(candidate.jpegData() == nil)

        let handle = try FileHandle(forWritingTo: broken)
        try handle.truncate(atOffset: 13 * 1_024 * 1_024)
        try handle.close()
        #expect(FrameCaptureService.storedFrame(from: broken.path, fileManager: manager) == nil)
    }

    private func fixtureRoot() throws -> (URL, ArtworkFixtureFileManager) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("managed-frame-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (root, ArtworkFixtureFileManager(root: root))
    }
}

private final class ArtworkFixtureFileManager: FileManager, @unchecked Sendable {
    private let root: URL

    init(root: URL) { self.root = root }

    override func urls(for directory: FileManager.SearchPathDirectory,
                       in domainMask: FileManager.SearchPathDomainMask) -> [URL] {
        directory == .cachesDirectory && domainMask == .userDomainMask
            ? [root] : super.urls(for: directory, in: domainMask)
    }
}
