import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Combined-file Resume and Replay choices")
@MainActor
struct PlayerEpisodeResumePromptTests {
    private let media = "series-tmdb-4442"
    private let episode = "series-tmdb-4442-s2e4"
    private let lateEpisode = 3_300.0..<3_600.0

    @Test func resumeDialogShowsEpisodeTimeButCommitsTheExactFilePosition() throws {
        let prompt = try #require(PlayerResumePromptPolicy.prompt(decisionKey: episode,
            resumeTarget: 3_360, duration: 3_600, episodeInterval: lateEpisode))
        #expect(prompt.elapsedTime == 60 && prompt.remainingTime == 240 && prompt.fraction == 0.2)
        #expect(PlayerResumePromptPolicy.resolvedTarget(prompt: prompt, choice: .resume) == 3_360)
        #expect(PlayerResumePromptPolicy.resolvedTarget(prompt: prompt, choice: .startOver) == nil)
        var choices: [PlayerResumeChoice] = []
        let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"]
        for (label, size) in [("standard", DynamicTypeSize.large), ("largest", .accessibility5)] {
            let view = PlayerResumeChoiceView(prompt: prompt, title: "Evening Train", compactTitle: "S02E04 · Evening Train",
                onClose: { Issue.record("Rendering must not close the player") }, onChoose: { choices.append($0) })
                .frame(width: 520, height: 400)
                .clipped()
                .background(.black)
                .environment(\.dynamicTypeSize, size)
                .environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            #expect(image.size.width == 520 && image.size.height == 400)
            if let output {
                try #require(image.pngData()).write(to: URL(fileURLWithPath: output)
                    .appendingPathComponent("episode-resume-prompt-\(label).png"))
            }
        }
        #expect(choices.isEmpty)
    }

    @Test func resumePromptThresholdsUseBothEndsOfTheSelectedEpisode() throws {
        let middle = 1_200.0..<1_800.0
        let prompt = try #require(PlayerResumePromptPolicy.prompt(decisionKey: episode,
            resumeTarget: 1_500, duration: 3_600, episodeInterval: middle))
        #expect(prompt.elapsedTime == 300 && prompt.remainingTime == 300 && prompt.fraction == 0.5)
        #expect(PlayerResumePromptPolicy.prompt(decisionKey: episode,
            resumeTarget: 1_229, duration: 3_600, episodeInterval: middle) == nil)
        #expect(PlayerResumePromptPolicy.prompt(decisionKey: episode,
            resumeTarget: 1_771, duration: 3_600, episodeInterval: middle) == nil)
        #expect(PlayerResumePromptPolicy.prompt(decisionKey: episode,
            resumeTarget: 1_230, duration: 3_600, episodeInterval: middle) != nil)
        let legacy = try #require(PlayerResumePromptPolicy.prompt(decisionKey: episode, resumeTarget: 1_500, duration: 3_600))
        #expect(legacy.elapsedTime == 1_500 && legacy.remainingTime == 2_100)
    }

    @Test func finishedReplayAndAVEngineAdoptionUseTheSameAuthoredEpisodeStart() throws {
        let coordinate = try #require(EpisodePlaybackCoordinate(episodeID: episode))
        let chapters: [VPPlayerEngine.ChapterInfo] = [
            .init(id: 1, title: "S02E01", startTime: 0, endTime: 6.125),
            .init(id: 2, title: "S02E04", startTime: 6.125, endTime: 12)
        ]
        let bounds = try #require(PlayerEpisodeChapterBounds.resolve(coordinate: coordinate,
            fileName: stream().fileName, chapters: chapters, duration: 12))
        #expect(bounds.start == 6.125)
        #expect(PlayerEpisodeChapterBounds.resolve(coordinate: coordinate,
            fileName: stream().fileName, chapters: Array(chapters.suffix(1)), duration: 12) == nil)

        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"),
                                encoding: .utf8)
        #expect(source.contains("private var replayStart: TimeInterval { currentEpisodeChapterBounds?.start ?? 0 }"))
        let replay = try #require(source.range(of: "private func replayLoadedVideo()"))
        let play = try #require(source.range(of: "private func playLoadedVideo()", range: replay.upperBound..<source.endIndex))
        let body = source[replay.upperBound..<play.lowerBound]
        #expect(body.contains("seek(to: replayStart)") && !body.contains("seek(to: 0)"))
        #expect(source.contains("await applySavedAVPlayerMode(resumeTarget: action == .replay ? replayStart : nil,"))
    }

    @Test func downloadingPlayPreservesTheIntervalOnlyForItsVerifiedCopy() throws {
        let file = stream()
        let history = WatchHistory(id: "owned-episode", mediaId: media, episodeId: episode, title: "Evening Train",
            progress: 3_360, duration: 3_600, watchedAt: Date(), isCompleted: false, episodeInterval: lateEpisode)
        let task = DownloadTask(mediaId: media, episodeId: episode, fileName: file.fileName, status: .completed,
            destinationPath: file.streamURL.path, mediaType: "series", seasonNumber: 2, episodeNumber: 4)
        let resume = DownloadWatchResume(task: task, title: "Evening Train", episode: nil, time: 3_360,
            duration: 3_600, savedFrame: nil, checkpoint: history)
        var request = PlayerSessionRequest(stream: file, mediaTitle: history.title, mediaId: media, episodeId: episode)
        request.initialDownloadedStart = resume.offeredStart
        #expect(request.downloadedStart(for: file, episodeID: episode)
            == .offerResume(time: 3_360, duration: 3_600, episodeInterval: lateEpisode))
        #expect(request.downloadedStart(for: file, episodeID: "s2e1") == nil)
        let other = file.withStreamURL(file.streamURL.deletingLastPathComponent().appendingPathComponent("Another.mkv"))
        #expect(request.downloadedStart(for: other, episodeID: episode) == nil)
    }

    @Test func startingOverAndClosingAtTheOffsetDoesNotReplaceAUsableBookmark() async throws {
        let db = try DatabaseManager(inMemoryNamed: "episode-start-over-\(UUID().uuidString)")
        try await db.migrate()
        try await db.saveMediaItem(.init(id: media, type: .series, title: "Evening Train", tmdbId: 4442))
        let file = stream()
        var request = PlayerSessionRequest(stream: file, mediaTitle: "Evening Train",
            mediaId: media, episodeId: episode, resumeOnOpen: true)
        request.initialContinueWatchingRestart = true
        func snapshot(_ time: TimeInterval, date: TimeInterval) -> WatchHistory? {
            PlayerWatchProgressPolicy.makeSnapshot(mediaId: media, episodeId: episode, mediaTitle: request.mediaTitle,
                stream: file, currentTime: time, duration: 3_600, authoredEpisodeStart: lateEpisode.lowerBound,
                watchedAt: Date(timeIntervalSince1970: date))
        }
        let saved = try #require(snapshot(3_360, date: 100))
        try await db.saveWatchHistory(saved)
        let baseline = try #require(try await db.fetchWatchHistory(mediaId: media, episodeId: episode))
        for time in [3_300.0, 3_300.9] {
            let permits = request.permitsCheckpointDuringContinueWatchingRestart(episodeID: episode, position: time,
                hasPlayed: true, authoredEpisodeStart: lateEpisode.lowerBound)
            #expect(!permits)
            if permits, let record = snapshot(time, date: 200) { try await db.saveWatchHistory(record) }
        }
        #expect(try await db.fetchWatchHistory(mediaId: media, episodeId: episode) == baseline)
        #expect(WatchProgressResumePolicy.resumeTime(for: baseline) == 3_360)
        let permits = request.permitsCheckpointDuringContinueWatchingRestart(episodeID: episode, position: 3_301,
            hasPlayed: true, authoredEpisodeStart: lateEpisode.lowerBound)
        #expect(permits)
        if permits, let record = snapshot(3_301, date: 300) { try await db.saveWatchHistory(record) }
        let after = try #require(try await db.fetchWatchHistory(mediaId: media, episodeId: episode))
        #expect(WatchProgressResumePolicy.resumeTime(for: after) == 3_301)
    }

    private func stream() -> StreamInfo {
        .init(streamURL: URL(fileURLWithPath: "/fixture/Fixture.S02E01E04.H264.mkv"), quality: .hd1080p,
            codec: .h264, audio: .aac, source: .webDL, hdr: .sdr, fileName: "Fixture.S02E01E04.H264.mkv",
            sizeBytes: nil, debridService: "local")
    }
}
