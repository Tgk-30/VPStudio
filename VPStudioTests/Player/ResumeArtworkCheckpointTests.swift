import Foundation
import Testing
@testable import VPStudio

@Suite("Continue Watching artwork follows the exact downloaded checkpoint")
struct ResumeArtworkCheckpointTests {
    private let mediaID = "tt8041201"
    private let initialDate = Date(timeIntervalSince1970: 1_795_000_000)
    private let priorFingerprint = String(repeating: "a", count: 64)

    @Test(arguments: [MediaType.movie, .series])
    func quickCloseKeepsThePriorPictureAndSavesTheNewPlayheadOnDisk(type: MediaType) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("vpstudio-resume-art-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("resume.sqlite").path
        let episode = type == .series ? "s02e03" : nil
        let movie = directory.appendingPathComponent("episode.mp4")
        let stream = downloaded(movie, fingerprint: priorFingerprint)
        let artworkID = "qa-cold-resume-\(UUID())"
        let jpeg = try #require(FrameCaptureService.encodeResumeJPEG(try ResumeFrameArtworkQualityTests.Sample.darkScene.image()))
        let imagePath = try #require(FrameCaptureService.store(jpegData: jpeg, mediaId: artworkID, episodeId: episode))
        defer { FrameCaptureService.removeFrame(mediaId: artworkID, episodeId: episode) }

        func writeFirstWatch() async throws {
            let original = try DatabaseManager(path: path)
            try await original.migrate()
            let first = try checkpoint(stream: stream, episode: episode, progress: 76.875, artwork: imagePath)
            try await original.saveWatchHistory(first)
        }
        try await writeFirstWatch()

        func writeQuickClose() async throws {
            let reopened = try DatabaseManager(path: path)
            try await reopened.migrate()
            let updated = try checkpoint(stream: stream, episode: episode, progress: 78.125, secondsAfterFirst: 10)
            #expect(updated.lastFrameImagePath == nil)
            let saved = try await reopened.saveWatchHistory(updated)
            #expect(saved.lastFrameImagePath == imagePath && saved.progress == 78.125)
        }
        try await writeQuickClose()

        let reopened = try DatabaseManager(path: path)
        try await reopened.migrate()
        let observed = try #require(try await reopened.fetchTitlePlaybackCheckpoint(mediaID: mediaID, type: type))
        #expect(observed.lastFrameImagePath == imagePath && observed.progress == 78.125)
        #expect(observed.matchesPlaybackCopy(stream) && observed.streamURL == nil)
        #expect(try Data(contentsOf: URL(fileURLWithPath: imagePath)) == jpeg)
        let reference = try #require(SavedFrameArtworkReference(history: observed))
        let picture = await Task.detached { LocalFrameArtworkCache.resolvedImage(for: reference) }.value
        #expect(picture != nil)
    }

    @Test(arguments: Control.allCases)
    func retainingArtworkDoesNotChangeCopyEpisodeOrTimeAuthority(control: Control) async throws {
        let database = try DatabaseManager(inMemoryNamed: "artwork-controls-\(UUID())")
        try await database.migrate()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("managed.mp4")
        let first = downloaded(file, fingerprint: control == .legacy ? nil : priorFingerprint)
        let priorPath = "\(file.deletingLastPathComponent().path)/initial.jpg"
        let replacedPath = "\(file.deletingLastPathComponent().path)/replacement.jpg"
        let episode = "s02e03"
        var prior = try checkpoint(stream: first, episode: episode, progress: 52.5, artwork: priorPath)
        if control == .foreignTitleCollision || control == .foreignEpisodeCollision {
            // The row ID alone must not authorize picking up a malformed
            // imported record's picture for a different title or episode.
            prior.id = "resume::\(mediaID)::\(episode)"
            if control == .foreignTitleCollision { prior.mediaId = "tt8185001" }
            else { prior.episodeId = "s02e08" }
        }
        try await database.saveWatchHistory(prior)
        let nextStream = switch control {
        case .differentCopy: downloaded(file, fingerprint: String(repeating: "b", count: 64))
        case .remote: Fixtures.stream()
        default: first
        }
        let nextEpisode = control == .differentEpisode ? "s02e04" : episode
        let playhead: Double = control == .completion ? 145 : 66.5
        let next = try checkpoint(stream: nextStream, episode: nextEpisode, progress: playhead,
            secondsAfterFirst: control == .stale ? -1 : 10, artwork: control == .replacement ? replacedPath : nil)
        let result = try await database.saveWatchHistory(next)
        switch control {
        case .stale:
            #expect(result.lastFrameImagePath == priorPath && result.progress == 52.5)
        case .replacement:
            #expect(result.lastFrameImagePath == replacedPath && result.progress == playhead)
        case .differentCopy, .remote, .differentEpisode, .legacy, .completion, .foreignTitleCollision, .foreignEpisodeCollision:
            #expect(result.lastFrameImagePath == nil && result.progress == playhead)
        }
        #expect(result.episodeId == nextEpisode && result.isCompleted == (control == .completion))
    }

    enum Control: String, CaseIterable, Sendable {
        case differentCopy, remote, differentEpisode, legacy, completion, replacement, stale
        case foreignTitleCollision, foreignEpisodeCollision
    }

    private func downloaded(_ file: URL, fingerprint: String?) -> StreamInfo {
        var stream = Fixtures.stream(url: file.absoluteString, fileName: file.lastPathComponent, debridService: "local")
        stream.downloadedCopyFingerprint = fingerprint
        return stream
    }

    private func checkpoint(stream: StreamInfo, episode: String?, progress: Double, secondsAfterFirst: TimeInterval = 0,
                            artwork: String? = nil) throws -> WatchHistory {
        try #require(PlayerWatchProgressPolicy.makeSnapshot(mediaId: mediaID, episodeId: episode, mediaTitle: "Quiet Harbour",
            stream: stream, currentTime: progress, duration: 160, lastFrameImagePath: artwork,
            watchedAt: initialDate.addingTimeInterval(secondsAfterFirst)))
    }
}
