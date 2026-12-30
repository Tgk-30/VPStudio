import CryptoKit
import Foundation
import Testing
@testable import VPStudio

/// An airing season's OMDb reply gets old: the whole season read, not only
/// the reply store. Every answer is made here; nothing reaches OMDb.
@Suite("An airing season is read again")
struct SeasonRereadTests {
    private static let series = "tt7000001"
    private static let today = ReleaseCalendarDay.today().rawValue

    private static func season(_ numbers: [Int]) -> Data {
        let rows = numbers.map {
            #"{"Title":"Part \#($0)","Released":"\#(today)","Episode":"\#($0)","imdbRating":"N/A","imdbID":"tt900000\#($0)"}"#
        }
        return Data(#"{"Title":"Tide House","Season":"1","totalSeasons":"1","Episodes":[\#(rows.joined(separator: ","))],"Response":"True"}"#.utf8)
    }

    /// A stored reply an hour old is asked for again. The test network guard
    /// refuses that request, so the list in hand must stay.
    @Test func anOldReplyIsAskedForAgainAndStaysWhenTheReadFails() async throws {
        try #require(TestNetworkGuard.isArmed)
        let key = "fixture-\(UUID().uuidString)"
        let caches = try #require(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first)
        let directory = caches.appending(path: "VPStudio/OMDbMetadata-v2", directoryHint: .isDirectory)
        func hex(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }
        let request = OMDbRequestIdentityPolicy.cacheKey(for: ["i": Self.series, "Season": "1"])
        let stored = "\(hex(SHA256.hash(data: Data(key.utf8))).prefix(32))|\(request)"
        let file = directory.appending(path: "\(hex(SHA256.hash(data: Data(stored.utf8)))).json")
        struct Entry: Codable { let fetchedAt: Date, data: Data }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(Entry(fetchedAt: Date(timeIntervalSinceNow: -3600), data: Self.season([1]))).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let refusedBefore = TestNetworkGuard.refusedHosts.count
        let rows = try await OMDbService(apiKey: key).getEpisodes(id: Self.series, type: .series, season: 1)
        #expect(rows.map(\.episodeNumber) == [1])
        #expect(TestNetworkGuard.refusedHosts.dropFirst(refusedBefore).contains("www.omdbapi.com"))
    }

    /// The same read through every cache the title page uses, with the real 15
    /// minutes passing. Set VP_ELAPSED_REREAD=1 to run it.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VP_ELAPSED_REREAD"] == "1"))
    func aNewEpisodeAppearsOnceTheListIsFifteenMinutesOld() async throws {
        let served = Served()
        let session = URLProtocolHarness.makeSession { request in
            let numbers = served.next() == 1 ? [1] : [1, 2]
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Self.season(numbers))
        }
        defer { session.invalidateAndCancel() }
        let configuration = MetadataProviderConfiguration(omdbApiKey: "fixture")
        let cache = MetadataResponseCache()
        let nested = CachingMetadataProvider(wrapping: OMDbService(apiKey: "fixture", session: session),
            configuration: configuration, namespace: .authoritativeOMDb, cache: cache)
        let provider = CachingDetailMetadataProvider(
            wrapping: CompositeMetadataProvider(omdbProvider: nested, tmdbProvider: nil),
            configuration: configuration, cache: cache)
        func read() async throws -> [Int] {
            try await provider.getEpisodes(id: Self.series, type: .series, season: 1).map(\.episodeNumber)
        }
        #expect(try await read() == [1])
        #expect(try await read() == [1])
        #expect(served.count == 1)
        try await Task.sleep(for: .seconds(EpisodeListFreshness.airingLifetime + 5))
        #expect(try await read() == [1, 2])
        #expect(try await read() == [1, 2])
        #expect(served.count == 2)
    }

    private final class Served: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func next() -> Int { lock.withLock { value += 1; return value } }
    }
}
