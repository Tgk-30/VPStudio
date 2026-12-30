import Foundation
import Testing
#if canImport(UIKit)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@Suite("Previous saved episode navigation") @MainActor
struct PlayerSavedEpisodeNavigationTests {
    @Test func verifiedInventoryRevealsAllPreviousVersionsWithoutOpeningOrChangingACheckpoint() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("previous-download-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let downloads = DownloadManager(database: database, downloadsDirectory: directory, resumePersistedDownloadsOnInit: false)
        let app = AppState(database: database, secretStore: TestSecretStore(), downloadManager: downloads)
        let mediaID = "previous-saved-series"
        try await database.saveMediaItem(.init(id: mediaID, type: .series, title: "Night Shift"))
        func saved(_ id: String, _ episode: String, media: String) async throws -> URL {
            let url = directory.appendingPathComponent("\(id).mp4")
            try Data(repeating: 2, count: 8).write(to: url)
            try await database.saveDownloadTask(.init(id: id, mediaId: media, episodeId: episode,
                fileName: url.lastPathComponent, status: .completed, bytesWritten: 8, totalBytes: 8,
                destinationPath: url.path, mediaTitle: "Night Shift", mediaType: "series"))
            return url
        }
        let broadcast = try await saved("broadcast", "s3e3", media: mediaID)
        let festival = try await saved("festival", "s3e3", media: mediaID)
        _ = try await saved("decoy-same-number", "s1e3", media: mediaID)
        _ = try await saved("not-consecutive", "s3e1", media: mediaID)
        _ = try await saved("unrelated", "s3e3", media: "unrelated-series")
        // The playing episode isn't in the downloaded inventory. The player
        // already owns its exact coordinate, e.g. from a verified stream.
        let playing = try #require(EpisodePlaybackCoordinate(season: 3, episode: 4))
        let initial = try await app.playerSavedEpisodes(mediaID: mediaID, includesProgress: false)
        let copy = try #require(initial.seasons.flatMap(\.files).first { $0.id == "festival" })
        let checkpoint = WatchHistory(id: "previous-bookmark", mediaId: mediaID, episodeId: copy.episode.id,
            title: "Night Shift", progress: 30, duration: 120,
            downloadedCopyFingerprint: try #require(copy.downloadedCopyFingerprint), watchedAt: .now, isCompleted: false)
        try await database.saveWatchHistory(checkpoint)
        let library = try await app.playerSavedEpisodes(mediaID: mediaID, includesProgress: true)
        let group = try #require(library.previousEpisode(from: playing))
        #expect(group.shortLabel == "S03E03" && group.fileIDs == ["broadcast", "festival"])
        #expect(library.previousEpisode(from: EpisodePlaybackCoordinate(season: 3, episode: 3)) == nil)
        #expect(library.previousEpisode(from: EpisodePlaybackCoordinate(season: 3, episode: 1)) == nil)
        #expect(library.previousEpisode(from: nil) == nil)
        let content = PlayerSavedEpisodesModel.Content(library: library, progress: .confirmed)
        let other = try #require(library.seasons.flatMap(\.files).first { $0.id == "broadcast" })
        #expect(content.resumableHistory(for: other, mediaID: mediaID) == nil)
        #expect(content.resumableHistory(for: copy, mediaID: mediaID)?.id == checkpoint.id)

        typealias Navigation = PlayerSavedEpisodeShelfNavigation
        var navigation = Navigation()
        let targets = Navigation.Targets(playing: nil, previous: group)
        navigation.reveal(.previous(group), in: targets)
        let old = try #require(navigation.command(in: targets))
        #expect(old.target.anchor == .previous(group.coordinate))
        #expect(app.activePlayerSession == nil)
        #expect(try await database.fetchWatchHistory().map(\.id) == [checkpoint.id])

        try FileManager.default.removeItem(at: festival)
        let reduced = try await app.playerSavedEpisodes(mediaID: mediaID, includesProgress: false)
        let remaining = try #require(reduced.previousEpisode(from: playing))
        #expect(remaining.fileIDs == ["broadcast"])
        let updated = Navigation.Targets(playing: nil, previous: remaining)
        navigation.retireUnavailable(in: updated)
        let acceptedStale = navigation.consume(old)
        #expect(!acceptedStale && navigation.command(in: targets) == nil && navigation.revealedPrevious == nil)
        try FileManager.default.removeItem(at: broadcast)
        let withoutNeighbor = try await app.playerSavedEpisodes(mediaID: mediaID, includesProgress: false)
        #expect(withoutNeighbor.previousEpisode(from: playing) == nil)
        #expect(try await database.fetchWatchHistory().first?.id == checkpoint.id)
        #expect(try await database.fetchDownloadTasks().count == 5)
    }

    @Test func savedGuideJumpIsSingleUseAndAnExplicitViewerScrollSupersedesIt() throws {
        typealias Navigation = PlayerSavedEpisodeShelfNavigation
        let group = PlayerSavedEpisodeLibrary.PreviousEpisodeGroup(
            coordinate: try #require(EpisodePlaybackCoordinate(season: 1, episode: 1)), fileIDs: ["cut"])
        let targets = Navigation.Targets(playing: "current", previous: group)
        var navigation = Navigation()
        navigation.reveal(.playing("current"), in: targets)
        let initial = try #require(navigation.command(in: targets))
        #expect(initial.target.anchor == .file("current"))
        navigation.reveal(.previous(group), in: targets)
        let previous = try #require(navigation.command(in: targets))
        let acceptedSuperseded = navigation.consume(initial)
        #expect(!acceptedSuperseded)
        let consumed = navigation.consume(previous)
        #expect(consumed && navigation.command(in: targets) == nil && navigation.revealedPrevious == group)
        navigation.reveal(.previous(group), in: targets)
        #expect(navigation.command(in: targets) != previous)
        navigation.cancel()
        #expect(navigation.command(in: targets) == nil && navigation.revealedPrevious == group)
    }

    #if !VPSTUDIO_NEXT_SAVED_GUIDE_BASELINE
    @Test func nextSavedEpisodeRequiresTheImmediateCoordinateAndRevealsEveryVersion() throws {
        func copy(_ id: String, _ episode: String) throws -> PlayerSavedEpisode {
            try #require(PlayerSavedEpisode(download: .init(id: id, mediaId: "series", episodeId: episode,
                fileName: "\(id).mp4", status: .completed, bytesWritten: 8, totalBytes: 8,
                mediaTitle: "Night Shift", mediaType: "series", episodeTitle: "First Light")))
        }
        let next = try copy("broadcast", "s3e5"), otherCut = try copy("restored", "s3e5")
        let farther = try copy("farther", "s3e7"), otherSeason = try copy("other", "s2e5")
        let playing = try #require(EpisodePlaybackCoordinate(season: 3, episode: 4))
        func library(_ files: [PlayerSavedEpisode]) -> PlayerSavedEpisodeLibrary { .init(files: files, history: [:]) }

        let all = library([otherSeason, farther, otherCut, next])
        let group = try #require(all.nextEpisode(from: playing, playingID: "s3e4", verifiedNext: nil))
        #expect(group.shortLabel == "S03E05" && group.title == "First Light" && group.fileIDs == ["broadcast", "restored"])
        #expect(library([otherSeason, farther]).nextEpisode(from: playing, playingID: "s3e4", verifiedNext: nil) == nil)
        #expect(all.nextEpisode(from: nil, playingID: nil, verifiedNext: nil) == nil)

        typealias Navigation = PlayerSavedEpisodeShelfNavigation
        var nav = Navigation()
        let targets = Navigation.Targets(playing: nil, previous: nil, next: group)
        nav.reveal(.next(group), in: targets)
        let first = try #require(nav.command(in: targets))
        #expect(first.target.anchor == .next(group.coordinate) && nav.revealedNext == group)
        #expect(nav.consume(first) && !nav.consume(first))
        nav.reveal(.next(group), in: targets)
        let stale = try #require(nav.command(in: targets))
        let reduced = library([next]).nextEpisode(from: playing, playingID: "s3e4", verifiedNext: nil)
        let current = Navigation.Targets(playing: nil, previous: nil, next: reduced)
        nav.retireUnavailable(in: current)
        #expect(!nav.consume(stale) && nav.command(in: current) == nil && nav.revealedNext == nil)
    }
    #endif

    #if os(visionOS)
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func savedPreviousToolsAndVersionGroupRenderAtBothTextSizes(textSize: DynamicTypeSize) throws {
        let group = PlayerSavedEpisodeLibrary.PreviousEpisodeGroup(
            coordinate: try #require(EpisodePlaybackCoordinate(season: 3, episode: 3)), fileIDs: ["cut-a", "cut-b"])
        let width: CGFloat = textSize.isAccessibilitySize ? 390 : 680
        var actions = 0
        let component = VStack(alignment: .leading, spacing: 16) {
            PlayerSavedEpisodeShelfTools(choosingVersion: false, hasEpisodes: true, matchCount: nil,
                isOpening: false, refresh: {}, goToPlaying: {}, goToPrevious: { actions += 1 },
                showsFinder: .constant(false), findText: .constant(""))
            PlayerSavedPreviousEpisodeSummary(group: group)
        }
        .padding(16).frame(width: width, alignment: .leading).background(VPColor.abyss)
        .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, textSize)
        let image = try #require(ImageRenderer(content: component).uiImage)
        #expect(image.size.width == width && actions == 0)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SAVED_EPISODE_NAV_OUTPUT"] {
            let size = textSize.isAccessibilitySize ? "largest" : "standard"
            try #require(image.pngData()).write(to: URL(fileURLWithPath: output)
                .appending(path: "previous-saved-\(size).png"))
        }
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func matchedDownloadsGuideShowsTheNextActionWithoutStartingMedia(textSize: DynamicTypeSize) throws {
        let width: CGFloat = textSize.isAccessibilitySize ? 390 : 680
        let size = textSize.isAccessibilitySize ? "largest" : "standard"
        var activations = 0
        #if VPSTUDIO_NEXT_SAVED_GUIDE_BASELINE
        let tools = PlayerSavedEpisodeShelfTools(choosingVersion: false, hasEpisodes: true, matchCount: nil,
            isOpening: false, refresh: {}, goToPlaying: {}, goToPrevious: {},
            showsFinder: .constant(false), findText: .constant(""))
        #else
        let group = PlayerSavedEpisodeLibrary.NextEpisodeGroup(
            coordinate: try #require(EpisodePlaybackCoordinate(season: 3, episode: 5)),
            title: "The Light Beyond the Harbor", fileIDs: ["broadcast", "restored"])
        let tools = PlayerSavedEpisodeShelfTools(choosingVersion: false, hasEpisodes: true, matchCount: nil,
            isOpening: false, refresh: {}, goToPlaying: {}, goToPrevious: {},
            nextEpisode: group, goToNext: { _ in activations += 1 },
            showsFinder: .constant(false), findText: .constant(""))
        try capture(PlayerSavedNextEpisodeSummary(group: group), name: "next-versions-\(size)")
        #endif
        try capture(tools, name: "next-guide-\(size)")
        #expect(activations == 0)

        func capture<Content: View>(_ view: Content, name: String) throws {
            let renderer = ImageRenderer(content: view.padding(16).frame(width: width, alignment: .leading)
                .background(VPColor.abyss)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, textSize))
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            #expect(image.size.width == width && image.size.height > 0)
            if let path = ProcessInfo.processInfo.environment["VPSTUDIO_NEXT_SAVED_GUIDE_RENDER"] {
                try #require(image.pngData()).write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
            }
        }
    }
    #endif
}
