import Foundation
import os
import Testing
@testable import VPStudio

@Suite("Catalog lookup for a selected release", .serialized)
struct CatalogSourceLookupTests {
    private struct Response {
        let paths: [String]
        let rows: [TorrentResult]
        let batches: [String]
    }

    private func lookup(_ query: PlaybackSourceQuery, catalogTitle: String, metas: String,
                        streams: String, primary: String = "[]") async throws -> Response {
        let paths = OSAllocatedUnfairLock(initialState: [String]())
        let batches = OSAllocatedUnfairLock(initialState: [String]())
        let kind = query.type == .movie ? "movie" : "series"
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            let path = url.path(percentEncoded: false)
            paths.withLock { $0.append(path) }
            let body: String
            switch path {
            case "/manifest.json":
                body = #"{"catalogs":[{"id":"list","type":"\#(kind)","extra":[{"name":"search"}]}]}"#
            case "/catalog/\(kind)/list/search=\(catalogTitle).json":
                body = #"{"metas":\#(metas)}"#
            case let path where path.hasPrefix("/catalog/"):
                body = #"{"metas":[]}"#
            case let path where path.hasPrefix("/stream/\(kind)/tt"):
                body = #"{"streams":\#(primary)}"#
            case let path where path.hasPrefix("/stream/\(kind)/selected"):
                body = #"{"streams":\#(streams)}"#
            default:
                body = #"{"streams":[]}"#
            }
            return (try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)),
                    Data(body.utf8))
        }
        defer { session.invalidateAndCancel() }
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let manager = IndexerManager(database: db, secretStore: TestSecretStore(), indexers: [
            StremioIndexer(name: "Catalog", baseURL: "https://8.8.8.8", session: session)
        ], hasInitialized: true)
        let rows = try await manager.searchSources(query) { results in
            batches.withLock { $0.append(contentsOf: results.map(\.title)) }
        }
        return Response(paths: paths.withLock { $0 }, rows: rows, batches: batches.withLock { $0 })
    }

    @Test(arguments: [6, 1001, 10000])
    func titleOnlyCatalogReceivesTheSeriesNameAndTheStreamReceivesTheWholeEpisode(_ number: Int) async throws {
        let query = PlaybackSourceQuery(imdbID: "tt1234567", type: .series, season: 2, episode: number,
                                        title: "Orbit", year: 2020)
        let label = "Orbit.S02E\(number).1080p.mp4"
        let result = try await lookup(query, catalogTitle: "Orbit", metas: """
            [{"id":"spinoff","name":"Orbit Beyond","releaseInfo":"2020"},
             {"id":"remake","name":"Orbit","releaseInfo":"1984"},
             {"id":"unrelated","name":"Sun","releaseInfo":"2020"},
             {"id":"selected","name":"Orbit","releaseInfo":"2020–2025"}]
            """, streams: #"[{"title":"\#(label)","url":"https://8.8.4.4/direct"}]"#)
        #expect(result.paths == ["/stream/series/tt1234567:2:\(number).json", "/manifest.json",
                                 "/catalog/series/list/search=Orbit.json", "/stream/series/selected:2:\(number).json"])
        #expect(result.rows.map(\.title) == [label])
        #expect(result.batches == [label])
    }

    @Test(arguments: ["1917", "2001: A Space Odyssey", "Orbit"])
    func aMovieNameCanContainAYearAndRemakesDoNotShareStreams(_ name: String) async throws {
        let query = PlaybackSourceQuery(imdbID: nil, type: .movie, season: nil, episode: nil, title: name, year: 2019)
        let result = try await lookup(query, catalogTitle: name, metas: """
            [{"id":"remake","name":"\(name)","releaseInfo":"2024"},
             {"id":"other","name":"Nova","releaseInfo":"2019"},
             {"id":"selected","name":"\(name)","releaseInfo":"2019"}]
            """, streams: #"[{"title":"\#(name) 2019 1080p","url":"https://8.8.4.4/video"}]"#)
        #expect(result.paths == ["/manifest.json", "/catalog/movie/list/search=\(name).json", "/stream/movie/selected.json"])
        #expect(result.rows.count == 1)
    }

    @Test func aNamedDirectFileCanIdentifyTheReleaseButAnOpaqueBadgeCannot() async throws {
        let query = PlaybackSourceQuery(imdbID: nil, type: .series, season: 2, episode: 6, title: "Orbit", year: nil)
        let result = try await lookup(query, catalogTitle: "Orbit", metas: #"[{"id":"selected","name":"Orbit"}]"#,
            streams: """
            [{"name":"Instant","url":"https://8.8.4.4/first","behaviorHints":{"filename":"Orbit.S02E06.1080p.mp4"}},
             {"name":"Instant","url":"https://8.8.4.4/second","behaviorHints":{"filename":"Orbit.Beyond.S02E06.mp4"}},
             {"name":"Orbit","url":"https://8.8.4.4/third"},
             {"title":"Orbit.S02E06","url":"https://8.8.4.4/Orbit.S02E07.mp4"},
             {"title":"Orbit.S02E07","url":"https://8.8.4.4/Orbit.S02E06.mp4"}]
            """)
        #expect(result.rows.map(\.directStreamFileName) == ["Orbit.S02E06.1080p.mp4"])
        #expect(result.rows.first?.isInstantPlaybackCandidate == true)
        #expect(result.batches.count == 1)
    }

    @Test func neitherACatalogNameNorAnEpisodeNumberMakesASpinoffTheCorrectRelease() async throws {
        let query = PlaybackSourceQuery(imdbID: nil, type: .series, season: 2, episode: 6, title: "Orbit", year: 2020)
        let result = try await lookup(query, catalogTitle: "Orbit", metas: #"[{"id":"selected","name":"Orbit"}]"#,
            streams: """
            [{"title":"Orbit.S02E06","url":"https://8.8.4.4/Orbit.Beyond.S02E06.mp4"},
             {"title":"Orbit.1984.S02E06","url":"https://8.8.4.4/Orbit.S02E06.mp4"},
             {"title":"Orbit.S02E06","url":"https://8.8.4.4/Orbit.1984.S02E06.mp4"},
             {"title":"Orbit.S02E06","url":"https://8.8.4.4/video.mp4"}]
            """)
        #expect(result.rows.map(\.explicitDirectVideoFileName) == ["video.mp4"])
        #expect(result.batches == ["Orbit.S02E06"])
    }

    @Test func aVerifiedFilenameGivesThePickerAnEpisodeNotJustAProviderBadge() async throws {
        let query = PlaybackSourceQuery(imdbID: nil, type: .series, season: 2, episode: 6, title: "Orbit", year: nil)
        let result = try await lookup(query, catalogTitle: "Orbit", metas: #"[{"id":"selected","name":"Orbit"}]"#,
            streams: """
            [{"name":"Instant","url":"https://8.8.4.4/opaque","behaviorHints":{"filename":"Orbit.S02E06.1080p.mp4"}},
             {"name":"Dual Audio","url":"https://8.8.4.4/Orbit.S02E06.720p.private-path.mp4"}]
            """)
        #expect(Set(result.batches) == ["Orbit · S2 E6", "Orbit · S2 E6 · Dual Audio"])
        #expect(Set(result.rows.map(\.title)) == Set(result.batches))
        #expect(!result.rows.contains { SourceRowPolicy.accessibilityDescription(for: $0).contains("private-path") })
    }

    @Test func mislabelledDirectFilesCannotWinAnExactIDLookup() async throws {
        let query = PlaybackSourceQuery(imdbID: "tt1234567", type: .series, season: 2, episode: 6,
                                        title: "Orbit", year: 2020)
        let result = try await lookup(query, catalogTitle: "Orbit", metas: "[]", streams: "[]", primary: """
            [{"title":"Orbit.S02E06","url":"https://8.8.4.4/Orbit.S02E07.mp4"},
             {"title":"Unlabelled","url":"https://8.8.4.4/wrong","behaviorHints":{"filename":"Orbit.S02E60.mp4"}},
             {"title":"Primary","url":"https://8.8.4.4/right"}]
            """)
        #expect(result.paths == ["/stream/series/tt1234567:2:6.json"])
        #expect(result.rows.map(\.title) == ["Primary"])
        #expect(result.batches == ["Primary"])
    }

    @Test func aConflictingIDResultCannotSuppressTheCorrectTitleFallback() async throws {
        let query = PlaybackSourceQuery(imdbID: "tt1234567", type: .series, season: 2, episode: 6,
                                        title: "Orbit", year: 2020, catalogOriginalTitle: "Orbite")
        let result = try await lookup(query, catalogTitle: "Orbite", metas: #"[{"id":"selected","name":"Orbite"}]"#,
            streams: #"[{"title":"Orbite.S02E06","url":"https://8.8.4.4/selected.mp4"}]"#,
            primary: #"[{"title":"Orbit.S02E06","url":"https://8.8.4.4/Orbit.S02E05.mp4"}]"#)
        #expect(result.paths == ["/stream/series/tt1234567:2:6.json", "/manifest.json",
                                 "/catalog/series/list/search=Orbit.json", "/catalog/series/list/search=Orbite.json",
                                 "/stream/series/selected:2:6.json"])
        #expect(result.rows.map(\.title) == ["Orbite.S02E06"])
        #expect(result.batches == ["Orbite.S02E06"])
    }

    @Test(arguments: [3, 4])
    func aVerifiedAlternateShowTitleKeepsTheSelectedEpisodeAndOneManifest(_ episode: Int) async throws {
        let title = "Bleach: Thousand-Year Blood War"
        let alias = "Bleach Sennen Kessen-hen"
        let query = PlaybackSourceQuery(imdbID: "tt14986406", type: .series, season: 2, episode: episode,
                                        title: title, year: 2022)
        let file = "Bleach.Sennen.Kessen-hen.S02E0\(episode).1080p.mp4"
        let result = try await lookup(query, catalogTitle: alias, metas: #"[{"id":"selected","name":"\#(alias)"}]"#,
            streams: """
            [{"name":"Instant","url":"https://8.8.4.4/file","behaviorHints":{"filename":"\(file)"}},
             {"title":"Bleach.2004.S02E0\(episode)","url":"https://8.8.4.4/other.mp4"}]
            """)
        #expect(result.paths == ["/stream/series/tt14986406:2:\(episode).json", "/manifest.json",
                                 "/catalog/series/list/search=\(title).json", "/catalog/series/list/search=\(alias).json",
                                 "/stream/series/selected:2:\(episode).json"])
        #expect(result.rows.map(\.explicitDirectVideoFileName) == [file])
        #expect(result.batches == ["\(title) · S2 E\(episode)"])
    }

    @Test func theSelectedCutCannotBorrowTheYearOfADifferentFilm() async throws {
        let query = PlaybackSourceQuery(imdbID: nil, type: .movie, season: nil, episode: nil, title: "Orbit", year: 2019)
        let result = try await lookup(query, catalogTitle: "Orbit", metas: #"[{"id":"selected","name":"Orbit"}]"#,
            streams: """
            [{"name":"Direct","url":"https://8.8.4.4/Orbit.1080p.mp4"},
             {"title":"Orbit.2019","url":"https://8.8.4.4/Orbit.1984.mp4"},
             {"title":"Orbit.1984","url":"https://8.8.4.4/Orbit.2019.mp4"},
             {"name":"Extended","url":"https://8.8.4.4/Orbit.2019.Extended.1080p.mp4"}]
            """)
        #expect(result.batches == ["Orbit · 2019 · Extended"])
        #expect(result.rows.map(\.explicitDirectVideoFileName) == ["Orbit.2019.Extended.1080p.mp4"])
    }

    @Test func noMatchingTitleNeverRequestsStreamsForAnUnrelatedSameYearResult() async throws {
        let query = PlaybackSourceQuery(imdbID: nil, type: .movie, season: nil, episode: nil, title: "Orb", year: 2018)
        let result = try await lookup(query, catalogTitle: "Orb", metas: """
            [{"id":"different","name":"Wave","releaseInfo":"2018"},
             {"id":"prefix","name":"Orbit","releaseInfo":"2018"}]
            """, streams: "[]")
        #expect(result.paths == ["/manifest.json", "/catalog/movie/list/search=Orb.json"])
        #expect(result.rows.isEmpty && result.batches.isEmpty)
    }
}
