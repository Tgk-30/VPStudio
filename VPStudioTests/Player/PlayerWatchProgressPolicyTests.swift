import Foundation
import Testing
@testable import VPStudio

@Suite("Player Watch Progress Policy")
struct PlayerWatchProgressPolicyTests {
    @Test func openingAShortFinalEpisodeCannotMarkItWatched() throws {
        let stream = Self.stream(fileName: "Fixture.S02E01E04.mkv")
        func snapshot(_ at: TimeInterval, start: TimeInterval?, following: TimeInterval? = nil) throws -> WatchHistory {
            try #require(PlayerWatchProgressPolicy.makeSnapshot(mediaId: "series", episodeId: "e4", mediaTitle: nil,
                stream: stream, currentTime: at, duration: 1_000, authoredEpisodeStart: start,
                followingEpisodeStart: following))
        }
        let opened = try snapshot(950, start: 950)
        #expect(opened.progress == 950 && opened.duration == 1_000 && !opened.isCompleted)
        #expect(try snapshot(994, start: 950).isCompleted == false)
        #expect(try snapshot(995, start: 950).isCompleted)
        #expect(try snapshot(179, start: 0, following: 200).isCompleted == false)
        #expect(try snapshot(180, start: 0, following: 200).isCompleted)
        #expect(try snapshot(950, start: nil).isCompleted)
    }

    @Test func makeSnapshotReturnsNilWithoutMediaOrDuration() {
        let stream = Self.stream()

        #expect(
            PlayerWatchProgressPolicy.makeSnapshot(
                mediaId: nil,
                episodeId: nil,
                mediaTitle: "Movie",
                stream: stream,
                currentTime: 10,
                duration: 100
            ) == nil
        )
        #expect(
            PlayerWatchProgressPolicy.makeSnapshot(
                mediaId: "tt123",
                episodeId: nil,
                mediaTitle: "Movie",
                stream: stream,
                currentTime: 10,
                duration: 0
            ) == nil
        )
        #expect(
            PlayerWatchProgressPolicy.makeSnapshot(
                mediaId: "tt123",
                episodeId: nil,
                mediaTitle: "Movie",
                stream: stream,
                currentTime: 10,
                duration: .nan
            ) == nil
        )
        #expect(
            PlayerWatchProgressPolicy.makeSnapshot(
                mediaId: "tt123",
                episodeId: nil,
                mediaTitle: "Movie",
                stream: stream,
                currentTime: 10,
                duration: .infinity
            ) == nil
        )
        #expect(
            PlayerWatchProgressPolicy.makeSnapshot(
                mediaId: "tt123",
                episodeId: nil,
                mediaTitle: "Movie",
                stream: stream,
                currentTime: 10,
                duration: -1
            ) == nil
        )
    }

    @Test func earlierPictureCannotReplaceSavedProgressForTheSelectedCombinedEpisode() async throws {
        let fixture = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/NativeMediaCombinedEpisodeChapters.mkv")
        let chapters = try await Task.detached {
            let input = try NativeMediaInput(reader: NativeMediaFileReader(url: fixture))
            return try input.authoredChapters(duration: 12).map { VPPlayerEngine.ChapterInfo(
                id: $0.id, title: $0.title, startTime: $0.startTime, endTime: $0.endTime) }
        }.value
        let mediaID = "series-tmdb-4442"
        let episodeID = "\(mediaID)-s2e4"
        let stream = Self.stream(fileName: "Fixture.S02E01E04.mkv")
        let coordinate = try #require(EpisodePlaybackCoordinate(episodeID: episodeID))
        let start = try #require(PlayerEpisodeChapterShortcut.resolve(episodeID: episodeID,
            coordinate: coordinate, fileName: stream.fileName, chapters: chapters, duration: 12)).chapter.startTime
        let db = try DatabaseManager(inMemoryNamed: "combined-episode-progress-\(UUID().uuidString)")
        try await db.migrate()
        try await db.saveMediaItem(.init(id: mediaID, type: .series, title: "Fixture", tmdbId: 4442))
        func snapshot(_ position: TimeInterval, at date: TimeInterval,
                      knownStart: TimeInterval? = nil) -> WatchHistory? {
            PlayerWatchProgressPolicy.makeSnapshot(mediaId: mediaID, episodeId: episodeID, mediaTitle: "Fixture",
                stream: stream, currentTime: position, duration: 12, authoredEpisodeStart: knownStart,
                watchedAt: Date(timeIntervalSince1970: date))
        }
        // 7.25 is more than one second into the selected 6.125s chapter.
        let saved = try #require(snapshot(7.25, at: 100, knownStart: start))
        try await db.saveWatchHistory(saved)
        let initial = try #require(try await db.fetchWatchHistory(mediaId: mediaID, episodeId: episodeID))
        #expect(initial.progress == 7.25 && WatchProgressResumePolicy.resumeTime(for: initial) == 7.25)

        // No filename-only inference: lack of chapter proof retains the old
        // eligibility. A real earlier picture must not write once proven.
        #expect(snapshot(2, at: 110)?.progress == 2)
        for position in [0, 2, 6.083, .nan] {
            let earlier = snapshot(position, at: 110, knownStart: start)
            #expect(earlier == nil)
            if let earlier { try await db.saveWatchHistory(earlier) }
        }
        let retained = try #require(try await db.fetchWatchHistory(mediaId: mediaID, episodeId: episodeID))
        #expect(retained == initial)

        let valid = try #require(snapshot(7.5, at: 120, knownStart: start))
        try await db.saveWatchHistory(valid)
        let updated = try #require(try await db.fetchWatchHistory(mediaId: mediaID, episodeId: episodeID))
        #expect(updated.progress == 7.5 && updated.episodeId == episodeID)
        #expect(!updated.isCompleted)
    }

    @Test func followingEpisodeCannotReplaceTheSelectedEpisodesCheckpoint() async throws {
        let mediaID = "series-tmdb-4442"
        let episodeID = "\(mediaID)-s2e4"
        let stream = Self.stream(fileName: "Fixture.S02E01E04E06.H264.mkv")
        let coordinate = try #require(EpisodePlaybackCoordinate(episodeID: episodeID))
        let bounds = try #require(PlayerEpisodeChapterBounds.resolve(coordinate: coordinate,
            fileName: stream.fileName, chapters: Self.threeChapters, duration: 1_800))
        #expect(bounds.start == 600 && bounds.followingStart == 1_200)
        let database = try DatabaseManager(inMemoryNamed: "owned-episode-progress-\(UUID().uuidString)")
        try await database.migrate()
        try await database.saveMediaItem(.init(id: mediaID, type: .series, title: "Fixture", tmdbId: 4442))

        func snapshot(_ position: TimeInterval, at time: TimeInterval) -> WatchHistory? {
            PlayerWatchProgressPolicy.makeSnapshot(mediaId: mediaID, episodeId: episodeID, mediaTitle: "Fixture",
                stream: stream, currentTime: position, duration: 1_800, authoredEpisodeStart: bounds.start,
                followingEpisodeStart: bounds.followingStart, watchedAt: Date(timeIntervalSince1970: time))
        }
        try await database.saveWatchHistory(try #require(snapshot(912, at: 100)))
        for position in [599.999, 1_200, 1_202, 1_799] {
            #expect(!bounds.contains(position))
            let incorrect = snapshot(position, at: 110)
            #expect(incorrect == nil)
            if let incorrect { try await database.saveWatchHistory(incorrect) }
        }
        let saved = try #require(try await database.fetchWatchHistory(mediaId: mediaID, episodeId: episodeID))
        #expect(saved.episodeId == episodeID && WatchProgressResumePolicy.resumeTime(for: saved) == 912)
        #expect(bounds.contains(600) && bounds.contains(1_199.999))
        try await database.saveWatchHistory(try #require(snapshot(988.25, at: 120)))
        let updated = try #require(try await database.fetchWatchHistory(mediaId: mediaID, episodeId: episodeID))
        #expect(updated.episodeId == episodeID && WatchProgressResumePolicy.resumeTime(for: updated) == 988.25)
    }

    @Test func episodeEndRequiresTheNextNamedEpisodeAndAnUnambiguousStart() throws {
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        let chapter = Self.threeChapters
        func bounds(_ items: [VPPlayerEngine.ChapterInfo], file: String = "Fixture.S02E01E04E06.mkv")
            -> PlayerEpisodeChapterBounds? {
            PlayerEpisodeChapterBounds.resolve(coordinate: coordinate, fileName: file, chapters: items, duration: 1_800)
        }
        #expect(bounds(chapter)?.followingStart == 1_200)
        #expect(bounds(chapter, file: "Fixture.S02E01-E06.mkv")?.followingStart == nil)
        #expect(bounds(chapter, file: "Folder.S02E01E04E06/Only.S02E04.mkv") == nil)
        #expect(bounds(chapter, file: "Fixture.S02E01E03E06.mkv") == nil)
        for title in ["Ep 6", "Intro to Episode 6", "S03E06", "Episode 5"] {
            let other = VPPlayerEngine.ChapterInfo(id: 4, title: title, startTime: 1_200, endTime: 1_800)
            let unknown = try #require(bounds(Array(chapter.prefix(2)) + [other]))
            #expect(unknown.followingStart == nil && unknown.contains(1_202))
        }
        let duplicate = VPPlayerEngine.ChapterInfo(id: 4, title: "Episode 6", startTime: 1_400, endTime: 1_600)
        let overlap = VPPlayerEngine.ChapterInfo(id: 5, title: "Episode 6", startTime: 1_180, endTime: 1_800)
        #expect(bounds(chapter + [duplicate])?.followingStart == nil)
        #expect(bounds(Array(chapter.prefix(2)) + [overlap])?.followingStart == nil)
    }

    @MainActor @Test func realFileChaptersProtectTheFirstEpisodeInBothDecoderPaths() async throws {
        let fixture = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/NativeMediaCombinedEpisodeChapters.mkv")
        let native = try await Task.detached {
            let input = try NativeMediaInput(reader: NativeMediaFileReader(url: fixture))
            return try input.authoredChapters(duration: 12).map { VPPlayerEngine.ChapterInfo(
                id: $0.id, title: $0.title, startTime: $0.startTime, endTime: $0.endTime) }
        }.value
        // VPStudio Player's session reads the same chapters the episode rules use.
        let session = VPPlaybackSession(muted: true)
        defer { session.shutdown() }
        session.prepare(.init(stream: .nativeLocal(fixture)))
        let deadline = ContinuousClock.now + .seconds(8)
        while !session.isReadyToPlay, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try #require(session.isReadyToPlay && session.audioTracks.isEmpty)
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 1))
        for chapters in [native, KSPlayerEngine.authoredChapters(session.chapters)] {
            let bounds = try #require(PlayerEpisodeChapterBounds.resolve(coordinate: coordinate,
                fileName: "Fixture.S02E01E04.mkv", chapters: chapters, duration: 12))
            #expect(bounds.start == nil && bounds.followingStart == 6.125)
            #expect(bounds.contains(0) && bounds.contains(6.083) && !bounds.contains(6.125))
        }
    }

    private static let threeChapters: [VPPlayerEngine.ChapterInfo] = [
        .init(id: 1, title: "Episode 1", startTime: 0, endTime: 600),
        .init(id: 2, title: "S02E04", startTime: 600, endTime: 1_200),
        .init(id: 3, title: "S02E06", startTime: 1_200, endTime: 1_800)
    ]

    @Test func serverProgressAndResumeArtworkShareTheEarlierEpisodeGuard() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"),
                                encoding: .utf8)
        let serverStart = try #require(source.range(of: "private func serverProgressSample("))
        let serverEnd = try #require(source.range(of: "private var canMutateSharedPlayerState:", range: serverStart.upperBound..<source.endIndex))
        #expect(source[serverStart.lowerBound..<serverEnd.lowerBound].contains(
            "currentEpisodeChapterBounds?.contains(position) != false"))
        let pictureStart = try #require(source.range(of: "private func captureLastFrameIfDue("))
        let pictureEnd = try #require(source.range(of: "private func stopProgressPersistence()", range: pictureStart.upperBound..<source.endIndex))
        let picture = source[pictureStart.lowerBound..<pictureEnd.lowerBound]
        #expect(picture.contains("currentEpisodeChapterBounds == bounds"))
        #expect(picture.contains("bounds?.contains(stablePlaybackCheckpointTime) != false"))
        #expect(picture.contains("authorizesDecodedTime: { bounds?.contains($0) != false }"))
        #expect(picture.contains("let time = decoder.renderedVideoFrameTime, bounds.contains(time)"))
        let start = try #require(source.range(of: "private func configureKSCallbacks("))
        let end = try #require(source.range(of: "coordinator.onFinish =", range: start.upperBound..<source.endIndex))
        let ks = source[start.lowerBound..<end.lowerBound]
        #expect(ks.contains("guard self.isCurrentPlaybackSession(coordinator) else { return }"))
        #expect(ks.contains("KSPlayerEngine.authoredChapters(playerLayer.chapters)"))
        #expect(source.contains("followingEpisodeStart: bounds?.followingStart"))
        #expect(source.contains("lastFrameArtwork.flatMap { $0.bounds == bounds ? $0.path : nil }"))
        #expect(!PlayerWatchProgressPolicy.canSaveEpisodePosition(6.083, authoredStart: 6.125))
        #expect(PlayerWatchProgressPolicy.canSaveEpisodePosition(6.125, authoredStart: 6.125))
        #expect(!PlayerWatchProgressPolicy.canSaveEpisodePosition(10, authoredStart: .nan))
    }

    @Test func makeSnapshotBuildsMovieProgressFromStreamMetadata() throws {
        let watchedAt = Date(timeIntervalSince1970: 1_771_000_000)
        let stream = Self.stream(fileName: "Movie.File.mkv", quality: .uhd4k, debridService: "realdebrid")

        let snapshot = try #require(PlayerWatchProgressPolicy.makeSnapshot(
            mediaId: "tt1234567",
            episodeId: nil,
            mediaTitle: nil,
            stream: stream,
            currentTime: 899,
            duration: 1_000,
            watchedAt: watchedAt
        ))

        #expect(snapshot.id == "tt1234567-progress")
        #expect(snapshot.mediaId == "tt1234567")
        #expect(snapshot.episodeId == nil)
        #expect(snapshot.title == "Movie.File.mkv")
        #expect(snapshot.progress == 899)
        #expect(snapshot.duration == 1_000)
        #expect(snapshot.quality == VideoQuality.uhd4k.rawValue)
        #expect(snapshot.debridService == "realdebrid")
        #expect(snapshot.streamURL == "https://example.com/movie.mkv")
        #expect(snapshot.watchedAt == watchedAt)
        #expect(snapshot.isCompleted == false)
    }

    @Test func makeSnapshotBuildsEpisodeProgressAndCompletionThreshold() throws {
        let stream = Self.stream(fileName: "Show.S01E02.mkv")

        let almostComplete = try #require(PlayerWatchProgressPolicy.makeSnapshot(
            mediaId: "tt7654321",
            episodeId: "s1e2",
            mediaTitle: "Episode 2",
            stream: stream,
            currentTime: 900,
            duration: 1_000
        ))
        let complete = try #require(PlayerWatchProgressPolicy.makeSnapshot(
            mediaId: "tt7654321",
            episodeId: "s1e2",
            mediaTitle: "Episode 2",
            stream: stream,
            currentTime: 901,
            duration: 1_000
        ))

        #expect(almostComplete.id == "tt7654321-s1e2-progress")
        #expect(almostComplete.episodeId == "s1e2")
        #expect(almostComplete.title == "Episode 2")
        #expect(almostComplete.isCompleted == true)
        #expect(complete.isCompleted == true)
    }

    @Test func makeSnapshotUsesActualDurationForCompletionForShortClips() throws {
        let stream = Self.stream(fileName: "Short.mkv")

        let justBelowThreshold = try #require(
            PlayerWatchProgressPolicy.makeSnapshot(
                mediaId: "short",
                episodeId: nil,
                mediaTitle: "Short clip",
                stream: stream,
                currentTime: 0.44,
                duration: 0.5
            )
        )
        let threshold = try #require(
            PlayerWatchProgressPolicy.makeSnapshot(
                mediaId: "short",
                episodeId: nil,
                mediaTitle: "Short clip",
                stream: stream,
                currentTime: 0.45,
                duration: 0.5
            )
        )
        let completed = try #require(
            PlayerWatchProgressPolicy.makeSnapshot(
                mediaId: "short",
                episodeId: nil,
                mediaTitle: "Short clip",
                stream: stream,
                currentTime: 10,
                duration: 0.5
            )
        )

        #expect(justBelowThreshold.isCompleted == false)
        #expect(threshold.isCompleted == true)
        #expect(completed.isCompleted == true)
        #expect(justBelowThreshold.progress == 0.44)
        #expect(justBelowThreshold.duration == 0.5)
        #expect(completed.progress == 0.5)
        #expect(completed.duration == 0.5)
    }

    @Test func makeSnapshotClampsNegativeCurrentTimeToZeroWithoutDroppingRecord() {
        let stream = Self.stream(fileName: "Short.mkv")

        let snapshot = PlayerWatchProgressPolicy.makeSnapshot(
            mediaId: "short",
            episodeId: nil,
            mediaTitle: "Short clip",
            stream: stream,
            currentTime: -12,
            duration: 100
        )

        #expect(snapshot?.progress == 0)
    }

    @Test func makeSnapshotClampsNonFiniteCurrentTimeToZero() {
        let stream = Self.stream(fileName: "Short.mkv")

        let snapshots = [
            PlayerWatchProgressPolicy.makeSnapshot(
                mediaId: "short",
                episodeId: nil,
                mediaTitle: "Short clip",
                stream: stream,
                currentTime: .nan,
                duration: 100
            ),
            PlayerWatchProgressPolicy.makeSnapshot(
                mediaId: "short",
                episodeId: nil,
                mediaTitle: "Short clip",
                stream: stream,
                currentTime: .infinity,
                duration: 100
            ),
            PlayerWatchProgressPolicy.makeSnapshot(
                mediaId: "short",
                episodeId: nil,
                mediaTitle: "Short clip",
                stream: stream,
                currentTime: -.infinity,
                duration: 100
            ),
        ]

        for snapshot in snapshots {
            #expect(snapshot?.progress == 0)
            #expect(snapshot?.isCompleted == false)
        }
    }

    @Test func makeSnapshotClampsOverDurationCurrentTimeToDuration() {
        let stream = Self.stream(fileName: "clip.mkv")

        let snapshot = PlayerWatchProgressPolicy.makeSnapshot(
            mediaId: "short",
            episodeId: nil,
            mediaTitle: "Short clip",
            stream: stream,
            currentTime: 250,
            duration: 100
        )

        #expect(snapshot?.progress == 100)
        #expect(snapshot?.isCompleted == true)
    }

    private static func stream(
        fileName: String = "movie.mkv",
        quality: VideoQuality = .hd1080p,
        debridService: String = "premiumize"
    ) -> StreamInfo {
        StreamInfo(
            streamURL: URL(string: "https://example.com/movie.mkv")!,
            quality: quality,
            codec: .h264,
            audio: .aac,
            source: .webDL,
            hdr: .sdr,
            fileName: fileName,
            sizeBytes: 100,
            debridService: debridService
        )
    }
}
