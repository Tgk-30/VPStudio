import Foundation
import Testing
@testable import VPStudio

@Suite("Player Session Routing Concurrency")
struct PlayerSessionRoutingConcurrencyTests {
    @Test
    func playbackQueuePinsPrimaryAndSortsFallbacks() async {
        let primary = Fixtures.stream(
            url: "https://cdn.example.com/primary.mkv",
            quality: .hd1080p,
            codec: .h264,
            fileName: "primary.mkv",
            sizeBytes: 1_000
        )
        let fourK = Fixtures.stream(
            url: "https://cdn.example.com/4k.mkv",
            quality: .uhd4k,
            codec: .h265,
            hdr: .dolbyVision,
            fileName: "fourk.dv.mkv",
            sizeBytes: 1_500
        )
        let sevenTwenty = Fixtures.stream(
            url: "https://cdn.example.com/720.mkv",
            quality: .hd720p,
            codec: .h264,
            fileName: "seven-twenty.mkv",
            sizeBytes: 900
        )

        let queue = await PlayerSessionRouting.playbackQueue(
            primary: primary,
            available: [sevenTwenty, fourK]
        )

        #expect(queue.first?.id == primary.id)
        #expect(queue.dropFirst().first?.id == fourK.id)
    }

    @Test
    func sessionStreamsDeduplicateByIdentity() {
        let primary = Fixtures.stream(url: "https://cdn.example.com/primary.mkv", fileName: "primary.mkv")
        let duplicate = primary
        let alternate = Fixtures.stream(url: "https://cdn.example.com/alt.mkv", fileName: "alt.mkv")

        let routed = PlayerSessionRouting.sessionStreams(primary: primary, available: [duplicate, alternate, duplicate])

        #expect(routed.count == 2)
        #expect(routed.first?.id == primary.id)
    }
}

@Suite("Playback Sources live queue ownership")
@MainActor
struct PlayerSessionQueueOwnershipTests {
    typealias Snapshot = PlayerSessionRouting.QueueSnapshot

    @Test func returnToAnEpisodeRanksOnlyItsCurrentReadyCopies() async throws {
        let previous = Fixtures.stream(url: "https://8.8.8.8/old", fileName: "Show.S02E05.mkv")
        let episode = "S03E01"
        let selected = copy("disk-current", episode: episode, quality: .hd1080p)
        let low = copy("disk-small", episode: episode, quality: .hd720p)
        let high = copy("disk-bigger", episode: episode, quality: .uhd4k)
        let live = Snapshot(activeSource: selected, episodeID: episode, scope: .downloadsOnly,
                            streams: [selected, low, high])
        let ranked = try #require(await PlayerSessionRouting.rankOwnedQueue(live, live: { live }))
        #expect(ranked.map(\.id) == [selected.id, high.id, low.id])
        #expect(!ranked.contains(previous))
        #expect(ranked.allSatisfy(live.scope.admits))
    }

    @Test(arguments: ["episode", "new ready version", "scope", "selected source", "closed"])
    func oldRankingDoesNotReplaceNewerChoices(change: String) async {
        let initial = standard()
        var live: Snapshot? = initial
        let result = await PlayerSessionRouting.rankOwnedQueue(initial, live: { live }, rank: { rows in
            let ranked = await PlayerSessionRouting.rankFallbacks(rows)
            switch change {
            case "episode":
                let successor = copy("successor", episode: "S03E01", quality: .hd1080p)
                live = .init(activeSource: successor, episodeID: "S03E01", scope: .standard, streams: [successor])
            case "new ready version":
                let ready = copy("newly-resolved", episode: "S02E05", quality: .uhd4k)
                live = .init(activeSource: initial.activeSource, episodeID: initial.episodeID, scope: .standard,
                             streams: rows + [ready])
            case "scope":
                live = .init(activeSource: initial.activeSource, episodeID: initial.episodeID,
                             scope: .downloadsOnly, streams: rows)
            case "selected source":
                live = .init(activeSource: rows[1], episodeID: initial.episodeID, scope: .standard, streams: rows)
            default:
                live = nil
            }
            return ranked
        })
        #expect(result == nil)
    }

    @Test func sameRowIDsDoNotAuthorizeReplacingARenewedRequest() async {
        let initial = standard()
        var live = initial
        let result = await PlayerSessionRouting.rankOwnedQueue(initial, live: { live }, rank: { rows in
            let ranked = await PlayerSessionRouting.rankFallbacks(rows)
            var refreshed = rows
            refreshed[1] = refreshed[1].withRequestHeaders(["Referer": "https://fixture.invalid/current"])
            #expect(rows[1] == refreshed[1])
            #expect(rows[1].id == refreshed[1].id)
            #expect(!rows[1].matchesPlaybackRequest(refreshed[1]))
            live = .init(activeSource: initial.activeSource, episodeID: initial.episodeID,
                         scope: initial.scope, streams: refreshed)
            return ranked
        })
        #expect(result == nil)
        #expect(live.streams[1].requestHeaders?.values.first == "https://fixture.invalid/current")
    }

    @Test func aRankingOnlyPublishesLiveRowsAndNeverAuthorizesForeignRows() async throws {
        let initial = standard()
        let live = initial
        let ranked = try #require(await PlayerSessionRouting.rankOwnedQueue(initial, live: { live }, rank: { rows in
            var order = await PlayerSessionRouting.rankFallbacks(rows)
            order[1] = order[1].withRequestHeaders(["Referer": "https://fixture.invalid/old"])
            return order
        }))
        #expect(ranked[1].matchesPlaybackRequest(live.streams[2]))
        #expect(ranked[1].requestHeaders == nil)
        let outside = Snapshot(activeSource: live.activeSource, episodeID: live.episodeID,
                               scope: .downloadsOnly, streams: live.streams)
        #expect(await PlayerSessionRouting.rankOwnedQueue(outside, live: { outside }) == nil)
        let alreadyRanked = Snapshot(activeSource: live.activeSource, episodeID: live.episodeID,
                                     scope: live.scope, streams: ranked)
        #expect(await PlayerSessionRouting.rankOwnedQueue(alreadyRanked, live: { alreadyRanked }) == nil)
    }

    private func standard() -> Snapshot {
        let rows = [VideoQuality.hd1080p, .hd720p, .uhd4k].enumerated().map { index, quality in
            Fixtures.stream(url: "https://8.8.8.8/ready-\(index)", quality: quality, codec: .h264,
                            fileName: "Show.S02E05.\(index).mp4")
        }
        return .init(activeSource: rows[0], episodeID: "S02E05", scope: .standard, streams: rows)
    }

    private func copy(_ name: String, episode: String, quality: VideoQuality) -> StreamInfo {
        let filename = "Show.\(episode).\(name).mp4"
        return Fixtures.stream(url: "file:///QA/\(filename)", quality: quality, codec: .h264,
                               fileName: filename, debridService: "local")
    }
}
