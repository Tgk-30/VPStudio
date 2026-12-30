#if os(visionOS)
import AVFoundation
import Foundation
import GroupActivities
import Testing
@testable import VPStudio

@Suite("Native Watch Together")
@MainActor
struct NativeWatchTogetherTests {
    @Test func releasesMatchAcrossIndependentLinksWithoutSharingTransport() throws {
        let title = try #require(WatchTogetherTitle(imdbID: "series-omdb-tt1234567", type: .series,
            episode: .init(season: 2, episode: 3)))
        let one = try #require(WatchTogetherLocalProof.resolvedRelease(
            stream(path: "https://cdn.example.com/title?token=first", file: "release-secret.mkv"), title: title, duration: 1200))
        let two = try #require(WatchTogetherLocalProof.resolvedRelease(
            stream(path: "https://mirror.example.org/second?token=second", file: "release-secret.mkv"), title: title, duration: 1200))
        #expect(one.edition == two.edition)
        let invitation = VPStudioWatchTogetherActivity(edition: one.edition)
        let data = try JSONEncoder().encode(invitation)
        let json = String(decoding: data, as: UTF8.self)
        #expect(!json.contains("token") && !json.contains("release-secret") && !json.contains("example"))
        #expect(!json.contains(String(repeating: "a", count: 40)) && !json.contains("transfer-secret"))
        #expect(try JSONDecoder().decode(VPStudioWatchTogetherActivity.self, from: data).edition == one.edition)
    }

    @Test func mismatchedEpisodeCutAndUnprovenReleaseDoNotMatch() throws {
        let title = try #require(WatchTogetherTitle(imdbID: "tt1234567", type: .series,
            episode: .init(season: 2, episode: 3)))
        let other = try #require(WatchTogetherTitle(imdbID: "tt1234567", type: .series,
            episode: .init(season: 1, episode: 3)))
        let original = stream(path: "https://cdn.example.com/a", file: "A.mkv")
        let replacement = stream(path: "https://cdn.example.com/b", file: "B.mkv")
        let one = try #require(WatchTogetherLocalProof.resolvedRelease(original, title: title, duration: 100))
        let two = try #require(WatchTogetherLocalProof.resolvedRelease(replacement, title: title, duration: 100))
        #expect(one.edition != two.edition)
        #expect(WatchTogetherLocalProof.resolvedRelease(original, title: other, duration: 100) == nil)
        #expect(WatchTogetherLocalProof.resolvedRelease(original, title: title, duration: .infinity) == nil)
        var unproven = original
        unproven.sizeBytes = nil
        #expect(WatchTogetherLocalProof.resolvedRelease(unproven, title: title, duration: 100) == nil)
        unproven = original
        unproven.recoveryContext?.resolvedFileName = "not-the-open-file.mkv"
        #expect(WatchTogetherLocalProof.resolvedRelease(unproven, title: title, duration: 100) == nil)
        #expect(WatchTogetherTitle(imdbID: "https://example.com/a?token=private", type: .movie) == nil)
    }

    @Test func invitationsRejectUnknownProtocolAndUnboundedEpisode() throws {
        let edition = "{\"title\":{\"imdbID\":\"tt1234567\",\"type\":\"series\",\"episode\":{\"season\":1000,\"episode\":1}},\"digest\":\""
            + String(repeating: "1", count: 64) + "\",\"durationMilliseconds\":9000,\"protocolVersion\":1}"
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(WatchTogetherEdition.self, from: Data(edition.utf8))
        }
        let badVersion = edition.replacingOccurrences(of: "\"season\":1000", with: "\"season\":2")
            .replacingOccurrences(of: "\"protocolVersion\":1", with: "\"protocolVersion\":2")
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(WatchTogetherEdition.self, from: Data(badVersion.utf8))
        }
    }

    @Test func downloadedProofIsContentBasedAndRejectsSymbolicLinks() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = directory.appendingPathComponent("a.mp4")
        let b = directory.appendingPathComponent("b.mp4")
        let link = directory.appendingPathComponent("link.mp4")
        try Data([3, 2, 1]).write(to: a)
        try Data([3, 2, 1]).write(to: b)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: a)
        let title = try #require(WatchTogetherTitle(imdbID: "tt1234567", type: .movie))
        let one = try await WatchTogetherLocalProof.verifiedDownload(a, title: title, duration: 100)
        let copy = try await WatchTogetherLocalProof.verifiedDownload(b, title: title, duration: 100)
        #expect(one.edition == copy.edition)
        try Data([3, 2, 2]).write(to: b)
        let modified = try await WatchTogetherLocalProof.verifiedDownload(b, title: title, duration: 100)
        #expect(one.edition != modified.edition)
        await #expect(throws: WatchTogetherLinkError.unavailableEdition) {
            try await WatchTogetherLocalProof.verifiedDownload(link, title: title, duration: 100)
        }
    }

    @Test func realAVPlayersShareSeekAndPauseButKeepLocalVolumeAndDetachOnReplacement() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = try #require(Bundle(for: WatchTogetherMediaMarker.self)
            .url(forResource: "WatchTogetherSilent", withExtension: "mp4"))
        let one = directory.appendingPathComponent("one.mp4")
        let two = directory.appendingPathComponent("two.mp4")
        try FileManager.default.copyItem(at: fixture, to: one)
        try FileManager.default.copyItem(at: fixture, to: two)
        let leader = AVPlayer()
        let follower = AVPlayer()
        let firstItem = AVPlayerItem(url: one)
        let secondItem = AVPlayerItem(url: two)
        defer { leader.pause(); follower.pause() }
        leader.volume = 0.2
        follower.volume = 0.8
        leader.appliesMediaSelectionCriteriaAutomatically = false
        follower.appliesMediaSelectionCriteriaAutomatically = false
        let seconds = try await firstItem.asset.load(.duration).seconds
        let title = try #require(WatchTogetherTitle(imdbID: "tt1234567", type: .movie))
        let a = try await WatchTogetherLocalProof.verifiedDownload(one, title: title, duration: seconds)
        let b = try await WatchTogetherLocalProof.verifiedDownload(two, title: title, duration: seconds)
        await #expect(throws: WatchTogetherLinkError.staleItem) {
            try await WatchTogetherPlaybackBinding(player: follower, item: secondItem, proof: a, invitation: a.edition)
        }
        let leaderLink = try await WatchTogetherPlaybackBinding(player: leader, item: firstItem, proof: a, invitation: a.edition)
        let followerLink = try await WatchTogetherPlaybackBinding(player: follower, item: secondItem, proof: b, invitation: a.edition)
        defer { leaderLink.detach(); followerLink.detach() }
        let medium = AVPlaybackCoordinationMedium()
        try leaderLink.connect(to: medium)
        try followerLink.connect(to: medium)
        #expect(medium.connectedPlaybackCoordinators.count == 2)
        try leaderLink.enqueueVerifiedItem()
        try followerLink.enqueueVerifiedItem()
        try await waitForPlayers("ready") {
            firstItem.status == .readyToPlay && secondItem.status == .readyToPlay
        }
        let firstCaptions = try #require(try await firstItem.asset.loadMediaSelectionGroup(for: .legible))
        let secondCaptions = try #require(try await secondItem.asset.loadMediaSelectionGroup(for: .legible))
        let english = try #require(firstCaptions.options.first { $0.extendedLanguageTag?.hasPrefix("en") == true })
        let french = try #require(secondCaptions.options.first { $0.extendedLanguageTag?.hasPrefix("fr") == true })
        firstItem.select(english, in: firstCaptions)
        secondItem.select(french, in: secondCaptions)
        leader.play()
        try await waitForPlayers("coordinated play") {
            leader.currentTime().seconds > 0.3 && follower.currentTime().seconds > 0.3
        }
        await leader.seek(to: CMTime(seconds: 5, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        try await waitForPlayers("coordinated seek") {
            follower.currentTime().seconds >= 4.95 &&
                abs(leader.currentTime().seconds - follower.currentTime().seconds) < 0.25
        }
        let beforePause = leader.currentTime().seconds
        let peerAfterSeek = follower.currentTime().seconds
        follower.pause()
        try await waitForPlayers("coordinated pause") { leader.rate == 0 && follower.rate == 0 }
        let leaderAfterPause = leader.currentTime().seconds
        let pauseAt = follower.currentTime().seconds
        #expect(leaderAfterPause < beforePause + 0.65)
        #expect(abs(leaderAfterPause - pauseAt) < 0.25)
        #expect(firstItem.currentMediaSelection.selectedMediaOption(in: firstCaptions) == english)
        #expect(secondItem.currentMediaSelection.selectedMediaOption(in: secondCaptions) == french)
        #expect(leader.volume == 0.2 && follower.volume == 0.8)
        followerLink.detach()
        #expect(!followerLink.isCurrent && medium.connectedPlaybackCoordinators.count == 1)
        leader.play()
        try await waitForPlayers("separate play after detach") { leader.currentTime().seconds > pauseAt + 0.45 }
        #expect(abs(follower.currentTime().seconds - pauseAt) < 0.075)
        print("Native coordination: peer seek \(peerAfterSeek), leader held \(leaderAfterPause), peer detached at \(pauseAt), leader continued \(leader.currentTime().seconds), captions en/fr")
        leader.replaceCurrentItem(with: AVPlayerItem(url: one))
        #expect(!leaderLink.isCurrent)
        #expect(throws: WatchTogetherLinkError.staleItem) { try leaderLink.connect(to: medium) }
        leaderLink.detach()
        #expect(medium.connectedPlaybackCoordinators.isEmpty)
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("WatchTogether-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func waitForPlayers(_ phase: String, until predicate: () -> Bool) async throws {
        for _ in 0..<150 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("AVPlayer did not reach \(phase)")
        throw WatchTogetherLinkError.staleItem
    }

    private func stream(path: String, file: String) -> StreamInfo {
        let context = StreamRecoveryContext(infoHash: String(repeating: "a", count: 40), seasonNumber: 2,
            episodeNumber: 3, mediaID: "series-omdb-tt1234567", mediaType: .series, torrentId: "transfer-secret",
            resolvedFileName: file, resolvedFileSizeBytes: 1234)
        return StreamInfo(streamURL: URL(string: path)!, quality: .hd1080p, codec: .h264, audio: .unknown,
            source: .unknown, hdr: .sdr, fileName: file, sizeBytes: 1234, debridService: "Fixture", recoveryContext: context)
    }
}

private final class WatchTogetherMediaMarker: NSObject {}
#endif
