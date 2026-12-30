import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("YAWF canonical episode guides")
struct YAWFCanonicalGuideTests {
    private func payload(tmdb: Int = 30984, imdb: String = "tt0434665", season: Int = 17,
                         source: String = "tt14986406", fileSeason: Int = 1) -> [String: String] {
        let seasons = (1...max(season, 1)).map { number -> String in
            let name = number == 17 ? "Bleach: Thousand-Year Blood War · Season 17" : "Season \(number)"
            return #"{"id":\#(number),"seasonNumber":\#(number),"name":"\#(name)","episodeCount":4}"#
        }.joined(separator: ",")
        let episodes = (1...4).map {
            #"{"id":"\#(source):\#(fileSeason):\#($0)","mediaId":"\#(source)","seasonNumber":\#(season),"episodeNumber":\#($0),"title":"Chapter \#($0)","airDate":"2022-10-31","runtime":24}"#
        }.joined(separator: ",")
        let row = #"{"mediaId":"series-tmdb-30984","episodeId":"30984-s17e4","progressSeconds":480,"durationSeconds":1440,"completed":false,"lastWatched":"2026-11-20T10:42:12.150Z","preview":{"id":"series-tmdb-30984","title":"Bleach","type":"series","year":2004}}"#
        let versions = ["01", "17", "02"].enumerated().map { index, number -> String in
            let hash = String(repeating: String(index + 1), count: 40)
            return #"{"cacheStatus":"cached","readyOn":"torbox","result":{"infoHash":"\#(hash)","title":"Bleach S\#(number)E04 1080p AVC"}}"#
        }.joined(separator: ",")
        return [
            "/server/api/media/detail": #"{"item":{"id":"\#(imdb)","type":"series","title":"Bleach","tmdbId":\#(tmdb)},"related":[]}"#,
            "/server/api/media/seasons": #"{"numbering":"cinemeta","guideVersion":"2","seasons":[\#(seasons)]}"#,
            "/server/api/media/episodes": #"{"numbering":"cinemeta","guideVersion":"2","episodes":[\#(episodes)]}"#,
            "/server/api/auth/session": #"{"session":{"username":"viewer","displayName":"Fixture","role":"member","userId":"viewer","sessionId":"one","profileId":"fixture-profile","isKid":false}}"#,
            "/server/api/history": #"{"items":[\#(row)]}"#,
            "/server/api/history/series-tmdb-30984/conditional-progress": #"{"item":\#(row),"revision":"\#(String(repeating: "a", count: 64))"}"#,
            "/server/api/streams/tt14986406": #"{"readyPlaybackProviders":["torbox"],"rows":[\#(versions)]}"#,
            "/server/api/streams/tt0434665": #"{"readyPlaybackProviders":["torbox"],"rows":[\#(versions)]}"#,
            "/server/api/streams/resolve-ready": #"{"stream":{"streamURL":"/server/api/stream/fixture","fileName":"Bleach S01E04.mp4","debridService":"torbox","playbackAuthorization":"Bearer \#(String(repeating: "g", count: 40))"}}"#
        ]
    }

    @Test func regularSeriesUsesSeparateVerifiedDetailWithoutASecondRoundTrip() async throws {
        let server = CatalogServer(guide: payload(tmdb: 42, imdb: "tt9912345", season: 2, source: "tt9912345", fileSeason: 2))
        let (client, _) = try await server.client()
        let provider = YAWFCatalogProvider(access: try await client.catalogAccess())
        _ = try await provider.getDetail(id: "tmdb-42", type: .series)
        let rows = try await provider.getEpisodes(tmdbId: 42, season: 2)
        #expect(rows.map(\.id) == ["42-s2e1", "42-s2e2", "42-s2e3", "42-s2e4"])
        #expect(rows.last?.mediaId == "tmdb-42")
        #expect(rows.last?.airDate == "2022-10-31" && rows.last?.runtime == 24)
        #expect(server.catalogParameters("/media/detail").count == 1)
        #expect(server.catalogParameters("/media/seasons").isEmpty)
    }

    @Test func appendedGuideKeepsParentEpisodeAndDescriptiveMetadata() async throws {
        let server = CatalogServer(guide: payload())
        let (client, _) = try await server.client()
        let provider = YAWFCatalogProvider(access: try await client.catalogAccess())
        let episodes = try await provider.getEpisodes(tmdbId: 30984, season: 17)
        let row = try #require(episodes.last)
        #expect(row.id == "30984-s17e4" && row.mediaId == "tmdb-30984")
        #expect(row.displayTitle == "S17E04 - Chapter 4")
        #expect(server.catalogParameters("/media/detail") == [["type": "series", "id": "tmdb-30984"]])
        #expect(server.catalogParameters("/media/seasons") == [["tmdbId": "30984"]])
        #expect(server.catalogParameters("/media/episodes") == [["season": "17", "tmdbId": "30984"]])
    }

    @Test func mismatchedOrUnprovenGuideDoesNotReachSourceDiscovery() async throws {
        let episodes = "/server/api/media/episodes"
        let seasons = "/server/api/media/seasons"
        for (path, original, modified) in [
            (episodes, "tt14986406:1:4", "tt14986406:17:4"),
            (episodes, "tt14986406:1:4", "tt14986406:1:1"),
            (episodes, "tt14986406", "tt0434665"),
            (episodes, "cinemeta", "other"),
            (episodes, #""guideVersion":"2""#, #""guideVersion":"3""#),
            (seasons, #""seasonNumber":6"#, #""seasonNumber":5"#),
            (seasons, #""episodeCount":4"#, #""episodeCount":5"#),
            ("/server/api/media/detail", "tt0434665", "tt14986406")
        ] {
            var responses = payload()
            let before = try #require(responses[path])
            responses[path] = before.replacingOccurrences(of: original, with: modified)
            #expect(responses[path] != before)
            let server = CatalogServer(guide: responses)
            let (client, _) = try await server.client()
            let provider = YAWFCatalogProvider(access: try await client.catalogAccess())
            await #expect(throws: YAWFStreamError.invalidResponse) {
                try await provider.getEpisodes(tmdbId: 30984, season: 17)
            }
            #expect(!server.requests.contains { $0.url?.path.contains("/streams/") == true })
        }
    }

    @Test(arguments: [false, true])
    func searchNextCrossesFromTheOriginalOrAdvancesWithinTheSequel(crossesSeason: Bool) async throws {
        var routes = payload()
        if crossesSeason {
            routes["/server/api/media/episodes?season=16"] = payload(season: 16, source: "tt0434665", fileSeason: 16)["/server/api/media/episodes"]
        }
        routes["/server/api/history/tmdb-30984/entries"] = #"{"items":[]}"#
        routes["/server/api/history/series-tmdb-30984/entries"] = routes["/server/api/history"]?
            .replacingOccurrences(of: "30984-s17e4", with: crossesSeason ? "30984-s16e4" : "30984-s17e3")
            .replacingOccurrences(of: "480", with: "1440")
            .replacingOccurrences(of: "false", with: "true")
        let server = CatalogServer(guide: routes)
        let (client, _) = try await server.client()
        let row = MediaPreview(id: "series-tmdb-30984", type: .series, title: "Bleach", year: 2004, tmdbId: 30984)
        let target = try #require(YAWFExactSearchResumeTarget(spotlight: row, query: "Bleach [2004]"))
        let access = try await client.catalogAccess()
        let selection = try #require(try await client.exactSearchResume(target, catalogAccess: access))
        let today = try #require(ReleaseCalendarDay(rawValue: "2026-12-15"))
        let next = try #require(try await client.nextSearchEpisode(after: selection, target: target, today: today))
        let expectedEpisode = crossesSeason ? 1 : 4
        #expect(next.id == "30984-s17e\(expectedEpisode)" && next.mediaId == "tmdb-30984")
        let reads = server.catalogParameters("/media/episodes").compactMap { $0["season"] }
        #expect(reads == (crossesSeason ? ["16", "17"] : ["17"]))
        #expect(server.catalogParameters("/media/seasons").count == 1)
        let destination = try #require(target.nextEpisodeDestination(spotlight: row, episode: next))
        #expect(destination.seasonNumber == 17 && destination.episodeNumber == expectedEpisode)
        #expect(server.requests.allSatisfy { $0.httpMethod == "GET" })
    }

    @Test(arguments: [false, true])
    func historyReadsTheSavedParentPositionButResolvesOnlyTheSequelFile(desktop: Bool) async throws {
        var routes = payload()
        let media = desktop ? "tmdb-30984" : "series-tmdb-30984"
        let episode = desktop ? "s17e4" : "30984-s17e4"
        let checkpoint = "/history/" + media + "/conditional-progress"
        if desktop {
            let row = routes.removeValue(forKey: "/server/api/history/series-tmdb-30984/conditional-progress")
            routes["/server/api" + checkpoint] = row
            for path in ["/server/api/history", "/server/api" + checkpoint] {
                routes[path] = routes[path]?.replacingOccurrences(of: "series-tmdb-30984", with: media)
                    .replacingOccurrences(of: "30984-s17e4", with: episode)
            }
        }
        let server = CatalogServer(guide: routes)
        let (client, _) = try await server.client()
        let history = try await client.viewingHistory()
        let entry = try #require(history.entries.first)
        let choices = try await client.historyResumeSources(entry: entry, authority: history.authority)
        #expect(choices.choices.map(\.title) == ["Bleach S01E04 1080p AVC"])
        let source = try #require(choices.choices.first)
        let session = try await client.resolveHistoryResume(source, selection: choices)
        #expect(session.episodeId == "30984-s17e4" && session.tmdbId == 30984)
        #expect(session.initialServerResume == 480)
        #expect(session.stream.recoveryContext?.seasonNumber == 17)
        #expect(session.stream.recoveryContext?.mediaID == entry.id.media)
        #expect(server.catalogParameters("/streams/tt14986406") == [["season":"1","episode":"4","type":"series"]])
        #expect(server.catalogParameters("/streams/tt0434665").isEmpty)
        let checks = server.catalogParameters(checkpoint)
        #expect(checks.count >= 3 && checks.allSatisfy { $0 == ["episodeId":episode] })
        try verifyResolution(server)
        let current = try #require(session.playingHistoryEpisode)
        let seasons = try await client.serverPlayingSeasons(current)
        let rows = try await client.serverPlayingEpisodes(17, current: current)
        #expect(seasons.last?.seasonNumber == 17 && rows.last == current.episode)
        #expect(server.requests.allSatisfy { !($0.url?.path.contains("/api/external-stream/") ?? true) })
    }

    @Test func sourceSearchAndReadyResolutionAgreeWithoutChangingSessionOwnership() async throws {
        let server = CatalogServer(guide: payload())
        let (client, _) = try await server.client()
        let query = PlaybackSourceQuery(imdbID: "tt0434665", type: .series, season: 17, episode: 4,
                                        title: "Bleach", year: 2004)
        let results = try await client.searchServerSources(query, onBatch: nil)
        #expect(results.map(\.title) == ["Bleach S01E04 1080p AVC"])
        let first = try #require(results.first)
        let stream = try await client.resolveReadyStream(infoHash: first.infoHash, preferredService: .torBox,
            mediaID: "series-omdb-tt0434665", mediaType: .series, seasonNumber: 17, episodeNumber: 4)
        #expect(stream.recoveryContext?.seasonNumber == 17)
        #expect(stream.recoveryContext?.mediaID == "series-omdb-tt0434665")
        #expect(server.catalogParameters("/streams/tt14986406") == [
            ["season":"1","episode":"4","type":"series","title":"Bleach: Thousand-Year Blood War","year":"2022"]
        ])
        try verifyResolution(server)
        let parent = PlaybackSourceQuery(imdbID: "tt0434665", type: .series, season: 2, episode: 4,
                                        title: "Bleach", year: 2004)
        let originals = try await client.searchServerSources(parent, onBatch: nil)
        #expect(originals.map(\.title) == ["Bleach S02E04 1080p AVC"])
        #expect(server.catalogParameters("/streams/tt0434665").first?["episodeGuide"] == "2")
    }

    private func verifyResolution(_ server: CatalogServer, route: String = "resolve-ready") throws {
        let request = try #require(server.requests.first { $0.url?.lastPathComponent == route })
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                guard n > 0 else { break }
                data.append(contentsOf: buffer.prefix(n))
            }
        }
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(body["mediaId"] as? String == "tt14986406")
        #expect(body["season"] as? Int == 1 && body["episode"] as? Int == 4)
    }

    /// YAWF 2.3.103's bundled server advertises cache state but has no
    /// ready-only endpoint. Do not conflate this with the newer contract.
    @MainActor @Test(arguments: [false, true])
    func aBundledCacheHintOnlyAllowsExplicitWaitAndPlay(neighborOnly: Bool) async throws {
        var routes = payload()
        routes["/server/api/streams/resolve"] = routes.removeValue(forKey: "/server/api/streams/resolve-ready")
        let checkpoint = "/server/api/history/series-tmdb-30984"
        let removed = routes.removeValue(forKey: checkpoint + "/conditional-progress")
        let conditional = try #require(removed)
        let object = try #require(JSONSerialization.jsonObject(with: Data(conditional.utf8)) as? [String: Any])
        let item = try #require(object["item"])
        routes[checkpoint] = String(decoding: try JSONSerialization.data(withJSONObject: ["item": item]), as: UTF8.self)
        let name = neighborOnly ? "Bleach S01E05 1080p" : "Bleach S01E04 1080p"
        let hash = String(repeating: "a", count: 40)
        routes["/server/api/streams/tt14986406"] = """
        {"rows":[{"cachedOn":"torbox","cacheStatus":"cached","result":{"infoHash":"\(hash)","title":"\(name)"}}],
         "hasDebrid":true,"hasIndexers":true,"activeDebridServices":["torbox"]}
        """
        let server = CatalogServer(guide: routes)
        let (client, _) = try await server.client()
        let query = PlaybackSourceQuery(imdbID: "tt0434665", type: .series, season: 17, episode: 4,
                                        title: "Bleach", year: 2004)
        let rows = try await client.searchServerSources(query, onBatch: nil)
        #expect(server.requests.allSatisfy { $0.httpMethod == "GET" })
        #expect(rows.count == (neighborOnly ? 0 : 1))
        if let row = rows.first {
            #expect(row.cachedOnService == "torbox" && !row.isInstantPlaybackCandidate)
            #expect(SourceRowPolicy.primaryPlayAction(for: row) == .waitAndPlay)
        }
        // The older server also has no conditional checkpoint route. Only
        // the exact fallback read is allowed, never an unconditional write.
        let history = try await client.viewingHistory()
        let entry = try #require(history.entries.first)
        let selection = try await client.historyResumeSources(entry: entry, authority: history.authority)
        #expect(!selection.canSaveProgress)
        #expect(server.catalogParameters("/history/series-tmdb-30984") == [["episodeId": "30984-s17e4"]])
        #expect(selection.choices.isEmpty && selection.versions.hiddenByFilters == 0)
        #expect(selection.versions.hasUnverifiedCacheHint == !neighborOnly)
        #expect(server.requests.allSatisfy { $0.httpMethod == "GET" })
        guard !neighborOnly else { return }

        #if canImport(UIKit)
        for largest in [false, true] {
            let width: CGFloat = largest ? 400 : 560
            let panel = YAWFReadyVersionsView(versions: selection.versions, action: .resume,
                retry: { Issue.record("Unexpected retry") }, choose: { _ in Issue.record("Unexpected transfer") })
                .padding(16).frame(width: width, alignment: .leading).background(VPColor.abyss)
                .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
            let image = try #require(ImageRenderer(content: panel).uiImage)
            #expect(image.size.width == width && image.size.height > 100)
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_YAWF_GUIDE_VISIT_RENDER"] {
                try #require(image.pngData()).write(to: URL(fileURLWithPath: output)
                    .appendingPathComponent(largest ? "unverified-largest.png" : "unverified-standard.png"))
            }
        }
        #endif

        // Only an explicit manual request reaches the ordinary mock resolver.
        let stream = try await client.resolveStream(infoHash: hash, preferredService: .torBox,
            mediaID: "series-omdb-tt0434665", mediaType: .series, seasonNumber: 17, episodeNumber: 4)
        #expect(stream.recoveryContext?.seasonNumber == 17)
        #expect(server.requests.filter { $0.httpMethod == "POST" }.count == 1)
        try verifyResolution(server, route: "resolve")
    }

    @Test func fallbackAndSpecialsStayStrictlyScopedToTheirOwnGuide() throws {
        let special = Episode(id: "tt9912345:0:8", mediaId: "tt9912345", seasonNumber: 0, episodeNumber: 8)
        let sparse = YAWFEpisodeGuide.Episodes(episodes: [special], numbering: "cinemeta", guideVersion: "2")
        let rows = try sparse.validated(tmdbID: 42, imdbID: "tt9912345", season: 0)
        #expect(rows.map(\.id) == ["42-s0e8"])
        let legacy = YAWFEpisodeGuide.Episodes(episodes: rows, numbering: "tmdb", guideVersion: nil)
        #expect(try legacy.validated(tmdbID: 42, imdbID: nil, season: 0) == rows)
        #expect(throws: YAWFStreamError.invalidResponse) {
            try sparse.validated(tmdbID: 42, imdbID: "tt9912346", season: 0)
        }
        let mixed = YAWFEpisodeGuide.Episodes(episodes: [special], numbering: nil, guideVersion: nil)
        #expect(throws: YAWFStreamError.invalidResponse) {
            try mixed.validated(tmdbID: 42, imdbID: "tt9912345", season: 0)
        }
        let parent = YAWFEpisodeGuide.Episodes(episodes: [], numbering: "tmdb", guideVersion: nil)
        #expect(throws: YAWFStreamError.invalidResponse) {
            try parent.validated(tmdbID: 30984, imdbID: "tt0434665", season: 17)
        }
    }

    #if canImport(UIKit)
    @MainActor @Test(arguments: [false, true])
    func returningToTheSequelShowsItsLongSeasonTitleAndDisplayEpisode(largest: Bool) async throws {
        let server = CatalogServer(guide: payload())
        let (client, _) = try await server.client()
        let provider = YAWFCatalogProvider(access: try await client.catalogAccess())
        let guide = YAWFPlayerEpisodeGuideWorkspace()
        await guide.loadSeasons(preferred: 17, ownsGuide: { true }) { try await provider.getSeasons(tmdbId: 30984) }
        await guide.loadEpisodes(17, ownsGuide: { true }) { try await provider.getEpisodes(tmdbId: 30984, season: 17) }
        #expect(server.catalogParameters("/media/seasons").count == 1)
        let current = try #require(guide.find.matches?.last)
        #expect(guide.season == 17 && current.id == "30984-s17e4" && guide.ownsDisplayedEpisode(current))
        let today = try #require(ReleaseCalendarDay(rawValue: "2026-12-15"))
        let unexpected: () -> Void = { Issue.record("Rendering changed the episode guide") }
        let width: CGFloat = largest ? 440 : 650
        let view = VStack(alignment: .leading, spacing: VPSpace.normal) {
            VPPageHeading(title: "Episode Guide", subtitle: "Now playing · \(current.shortLabel)")
            YAWFPlayerEpisodeGuideContent(seasons: guide.seasons, selectedSeason: guide.season, find: guide.find,
                isFinding: false, searchText: .constant(""), seasonsFailed: guide.seasonsFailed,
                episodesFailed: guide.episodesFailed, current: current, today: today,
                chooseSeason: { _ in unexpected() }, openFinder: unexpected, closeFinder: unexpected,
                followFinder: { _ in unexpected() }, retrySeasons: unexpected, retryEpisodes: unexpected,
                showEpisode: { _ in unexpected() })
        }
        .padding(16).frame(width: width, alignment: .leading).background(VPColor.abyss)
        .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        let renderer = ImageRenderer(content: view)
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == width && image.size.height > 200)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_YAWF_GUIDE_VISIT_RENDER"] {
            try #require(image.pngData()).write(to: URL(fileURLWithPath: output)
                .appendingPathComponent(largest ? "sequel-largest.png" : "sequel-standard.png"))
        }
    }
    #endif

    @Test func captionsAskForTheSequelButPresentTheViewerSeasonAndKeepManualTitles() throws {
        let lookup = try #require(SubtitleCatalogLookup.resolve(imdbID: "tt0434665", tmdbID: 30984,
            mediaTitle: "Bleach", fallbackQuery: "", episodeID: "30984-s17e4", catalogCoordinate: nil, requiresEpisode: true))
        #expect(lookup.imdbID == "tt14986406")
        #expect(lookup.scopeLabel(title: "Bleach") == "Bleach · Season 17, Episode 4")
        let request = try #require(lookup.yawfSearchRequest(title: "Bleach", languages: ["en"]))
        #expect(request.query == "Bleach: Thousand-Year Blood War" && request.season == 1 && request.episode == 4)
        let edited = try #require(lookup.replacingTitleQuery("Thousand Year Blood War", for: .yawfStream))
        let override = try #require(edited.yawfSearchRequest(title: nil, languages: ["en"]))
        #expect(override.query == "Thousand Year Blood War" && override.season == 1 && override.episode == 4)
    }
}
