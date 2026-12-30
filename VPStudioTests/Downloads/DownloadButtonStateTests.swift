import Foundation
import Testing
@testable import VPStudio

@Suite struct DetailDownloadButtonStateTrackingTests {

    // MARK: - Enum values

    @Test func allStatesAreDistinct() {
        let states: [DownloadButtonState] = [.idle, .resolving, .downloading, .paused, .completed, .failed]
        let unique = Set(states)
        #expect(unique.count == 6)
    }

    @Test func equatableConformance() {
        #expect(DownloadButtonState.idle == .idle)
        #expect(DownloadButtonState.resolving == .resolving)
        #expect(DownloadButtonState.downloading == .downloading)
        #expect(DownloadButtonState.completed == .completed)
        #expect(DownloadButtonState.failed == .failed)
        #expect(DownloadButtonState.idle != .downloading)
    }

    @Test func sendableConformance() async {
        let state: DownloadButtonState = .completed
        let result = await Task.detached { state }.value
        #expect(result == .completed)
    }

    // MARK: - DetailViewModel download state tracking

    @Test @MainActor
    func downloadStateDefaultsToIdle() {
        let appState = AppState()
        let vm = DetailViewModel(appState: appState)
        let torrent = Fixtures.torrent(hash: "abc123", title: "Movie.1080p")
        #expect(vm.downloadState(for: torrent) == .idle)
    }

    @Test func oneSeasonPackTracksEachEpisodeAndResolverIndependently() throws {
        var downloads = DetailSourceDownloads()
        let first = key(3), second = key(4), otherResolver = key(3, authority: .yawfStream)
        let firstStart = downloads.begin(for: first)
        let firstRequest = try #require(firstStart)
        #expect(downloads.state(for: first) == .resolving)
        #expect(downloads.begin(for: first) == nil)
        #expect(downloads.state(for: second) == .idle)
        #expect(downloads.state(for: otherResolver) == .idle)

        downloads.update(first, requestID: firstRequest, state: .downloading, taskID: "file-3")
        let secondStart = downloads.begin(for: second)
        let secondRequest = try #require(secondStart)
        downloads.update(second, requestID: secondRequest, state: .downloading, taskID: "file-4")
        downloads.refresh(["file-3": .completed, "file-4": .paused], for: downloads.taskIDs)
        #expect(downloads.state(for: first) == .completed)
        #expect(downloads.state(for: second) == .paused)
        #expect(downloads.state(for: otherResolver) == .idle)
    }

    @Test func aLateResolutionCannotClearOrReplaceARetriedCopy() throws {
        var downloads = DetailSourceDownloads()
        let selected = key(3)
        let start = downloads.begin(for: selected)
        let abandoned = try #require(start)
        downloads.update(selected, requestID: abandoned, state: .idle)
        let restart = downloads.begin(for: selected)
        let retry = try #require(restart)
        downloads.update(selected, requestID: abandoned, state: .idle)
        downloads.update(selected, requestID: abandoned, state: .downloading, taskID: "abandoned")
        #expect(downloads.state(for: selected) == .resolving)
        #expect(downloads.taskIDs.isEmpty)
        downloads.update(selected, requestID: retry, state: .downloading, taskID: "new-copy")
        #expect(downloads.taskIDs == [selected: "new-copy"])
    }

    @Test func refreshOfOldTaskCannotOverwriteNewTaskOrAnUntouchedRequest() throws {
        var downloads = DetailSourceDownloads()
        let selected = key(3), sibling = key(4)
        let firstStart = downloads.begin(for: selected)
        let old = try #require(firstStart)
        downloads.update(selected, requestID: old, state: .downloading, taskID: "old-copy")
        let pendingRefresh = downloads.taskIDs
        downloads.refresh(["old-copy": .failed], for: pendingRefresh)
        #expect(downloads.state(for: selected) == .failed)
        let restart = downloads.begin(for: selected)
        let new = try #require(restart)
        downloads.update(selected, requestID: new, state: .downloading, taskID: "new-copy")
        let siblingStart = downloads.begin(for: sibling)
        _ = try #require(siblingStart)

        downloads.refresh(["old-copy": .completed], for: pendingRefresh)
        #expect(downloads.state(for: selected) == .downloading)
        #expect(downloads.state(for: sibling) == .resolving)
        downloads.refresh([:], for: downloads.taskIDs)
        #expect(downloads.state(for: selected) == .idle)
        #expect(downloads.state(for: sibling) == .resolving)
    }

    @Test func progressPulsesDoNotPublishUnlessTheButtonActuallyChanges() throws {
        var downloads = DetailSourceDownloads()
        let selected = key(3)
        let start = downloads.begin(for: selected)
        let request = try #require(start)
        downloads.update(selected, requestID: request, state: .downloading, taskID: "current")
        let tracked = downloads.taskIDs
        for status: DownloadStatus in [.queued, .resolving, .downloading, .downloading] {
            let changed = downloads.refresh(["current": status], for: tracked)
            #expect(!changed)
        }
        let completed = downloads.refresh(["current": .completed], for: tracked)
        let stillCompleted = downloads.refresh(["current": .completed], for: tracked)
        #expect(completed && !stillCompleted)
        #expect(downloads.state(for: selected) == .completed)
        let removed = downloads.refresh([:], for: tracked)
        let stillRemoved = downloads.refresh([:], for: tracked)
        #expect(removed && !stillRemoved)
        #expect(downloads.state(for: selected) == .idle)
    }

    private func key(_ episode: Int, authority: StreamResolutionAuthority = .localDebrid) -> DetailSourceDownloadKey {
        DetailSourceDownloadKey(mediaID: "series-pack", mediaType: .series, episodeID: "episode-\(episode)",
            episode: .init(season: 2, episode: episode), infoHash: "same-pack-hash", authority: authority)
    }
}
