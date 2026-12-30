import Foundation
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// Counts requests a URLProtocolHarness session receives.
private final class ParityRequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []
    func record(_ url: URL?) { lock.lock(); if let url { urls.append(url) }; lock.unlock() }
    var all: [URL] { lock.lock(); defer { lock.unlock() }; return urls }
}

private func parityJSON(_ request: URLRequest, _ body: String) throws -> (HTTPURLResponse, Data) {
    let url = try #require(request.url)
    let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                headerFields: ["Content-Type": "application/json"]))
    return (response, Data(body.utf8))
}

private func omdbTitle(imdbID: String, imdbRating: String, ratings: String, metascore: String) -> String {
    """
    {"Title":"Score Fixture","Year":"1999","Runtime":"136 min","Genre":"Action","Plot":"Fixture.",
     "Poster":"N/A","imdbRating":"\(imdbRating)","imdbID":"\(imdbID)","Type":"movie",
     "Ratings":\(ratings),"Metascore":\(metascore),"Response":"True"}
    """
}

@Suite("Title external ratings (YAWF parity)")
struct TitleExternalRatingsTests {
    @Test func omdbReadsAllThreeScoresFromTheDetailRequestWithoutASecondCall() async throws {
        let log = ParityRequestLog()
        let session = URLProtocolHarness.makeSession { request in
            log.record(request.url)
            return try parityJSON(request, omdbTitle(imdbID: "tt0133093", imdbRating: "8.7",
                ratings: #"[{"Source":"Internet Movie Database","Value":"8.7/10"},{"Source":"Rotten Tomatoes","Value":"83%"},{"Source":"Metacritic","Value":"73/100"}]"#,
                metascore: #""73""#))
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        let detail = try await service.getDetail(id: "movie-omdb-tt0133093", type: .movie)
        let ratings = try await service.getExternalRatings(imdbID: "movie-omdb-tt0133093")

        #expect(detail.imdbRating == 8.7)
        #expect(ratings == TitleExternalRatings(imdb: 8.7, rottenTomatoesPercent: 83, metascore: 73))
        #expect(log.all.count == 1)
        let query = URLComponents(url: try #require(log.all.first), resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(query.contains(URLQueryItem(name: "i", value: "tt0133093")))
        #expect(ratings.scores().map(\.value) == ["8.7", "83%", "73"])
        #expect(ratings.scores().map(\.label) == ["IMDb", "Rotten Tomatoes", "Metacritic"])
    }

    @Test func missingAndNotAvailableScoresAreHiddenNeverShownAsNA() async throws {
        let session = URLProtocolHarness.makeSession { request in
            try parityJSON(request, omdbTitle(imdbID: "tt0000042", imdbRating: "N/A",
                ratings: #"[{"Source":"Internet Movie Database","Value":"N/A"}]"#, metascore: #""N/A""#))
        }
        let ratings = try await OMDbService(apiKey: "test-key", session: session)
            .getExternalRatings(imdbID: "tt0000042")

        #expect(ratings.isEmpty)
        #expect(ratings.scores().isEmpty)
        #expect(DetailExternalScoresRequest.additionalScores(ratings).isEmpty)
    }

    @Test func malformedScoresDoNotFailTheTitleOrInventAValue() async throws {
        let session = URLProtocolHarness.makeSession { request in
            try parityJSON(request, omdbTitle(imdbID: "tt0000043", imdbRating: "7.1",
                ratings: #"[{"Source":"Rotten Tomatoes","Value":91},{"Source":7}]"#, metascore: "64"))
        }
        let service = OMDbService(apiKey: "test-key", session: session)
        let detail = try await service.getDetail(id: "tt0000043", type: .movie)
        let ratings = try await service.getExternalRatings(imdbID: "tt0000043")

        #expect(detail.title == "Score Fixture")
        // A numeric Metascore is still a Metacritic score; a numeric RT value is not trusted.
        #expect(ratings == TitleExternalRatings(imdb: 7.1, rottenTomatoesPercent: nil, metascore: 64))
    }

    @Test func parsingMatchesYAWFsRules() {
        let rows: [(source: String, value: String)] = [("Rotten Tomatoes", " 100% "), ("Metacritic", "50/100")]
        #expect(TitleExternalRatings.rottenTomatoesPercent(in: rows) == 100)
        #expect(TitleExternalRatings.rottenTomatoesPercent(in: [("Rotten Tomatoes", "N/A")]) == nil)
        #expect(TitleExternalRatings.rottenTomatoesPercent(in: [("Metacritic", "50%")]) == nil)
        #expect(TitleExternalRatings.wholeScore("0") == 0)
        #expect(TitleExternalRatings.wholeScore("101") == nil)
        #expect(TitleExternalRatings.wholeScore("7.5") == nil)
        #expect(TitleExternalRatings.wholeScore(" N/A ") == nil)
        // One whole percentage, not the digits of whatever OMDb sent.
        for (value, expected) in [("85%", 85), (" 0% ", 0), ("100%", 100)] {
            #expect(TitleExternalRatings.rottenTomatoesPercent(in: [("Rotten Tomatoes", value)]) == expected, "\(value)")
        }
        for value in ["85/100", "85.5%", "101%", "-5%", "85", "8 5%", "%"] {
            #expect(TitleExternalRatings.rottenTomatoesPercent(in: [("Rotten Tomatoes", value)]) == nil, "\(value)")
        }
        // Metacritic's own form, "85/100", is a Metacritic score.
        #expect(TitleExternalRatings.wholeScore("85/100") == 85)
        #expect(TitleExternalRatings.wholeScore("101/100") == nil)
        #expect(TitleExternalRatings.wholeScore("85/10") == nil)
        let ratedOnlyInRatings = TitleExternalRatings.fromOMDb(imdbRating: "7.0",
            ratings: [("Rotten Tomatoes", "85/100"), ("Metacritic", "85/100")], metascore: "N/A")
        #expect(ratedOnlyInRatings == TitleExternalRatings(imdb: 7.0, rottenTomatoesPercent: nil, metascore: 85))
        // The detail's IMDb value fills in only when the lookup has none.
        let rtOnly = TitleExternalRatings(rottenTomatoesPercent: 64)
        #expect(rtOnly.scores(fallbackIMDb: 6.25).map(\.value) == ["6.2", "64%"] ||
                rtOnly.scores(fallbackIMDb: 6.25).map(\.value) == ["6.3", "64%"])
        #expect(DetailExternalScoresRequest.additionalScores(rtOnly).map(\.source) == [.rottenTomatoes])
    }

    @Test func yawfServerScoresDecodeAndNullMeansNone() throws {
        let full = try JSONDecoder().decode(TitleExternalRatings.YAWFServerResponse.self,
            from: Data(#"{"ratings":{"imdbRating":7.4,"rtPercent":91,"metascore":null}}"#.utf8))
        #expect(full.externalRatings == TitleExternalRatings(imdb: 7.4, rottenTomatoesPercent: 91, metascore: nil))
        let none = try JSONDecoder().decode(TitleExternalRatings.YAWFServerResponse.self,
            from: Data(#"{"ratings":null}"#.utf8))
        #expect(none.externalRatings.isEmpty)
        let outOfRange = try JSONDecoder().decode(TitleExternalRatings.YAWFServerResponse.self,
            from: Data(#"{"ratings":{"rtPercent":140,"metascore":55.5}}"#.utf8))
        #expect(outOfRange.externalRatings.isEmpty)
        #expect(YAWFCatalogEndpoint.omdbRatings("tt0133093").path == ["api", "omdb", "tt0133093"])
        #expect(YAWFCatalogEndpoint.omdbRatings("tt0133093").query.isEmpty)
    }

    @Test func titlePageAsksOnlyWhenItHasAnIMDbTitleAndASource() {
        let movie = MediaItem(id: "movie-omdb-tt0133093", type: .movie, title: "Score Fixture")
        let omdb = TitleExternalRatingsLookup.source(for: .init(omdbApiKey: "  key  "))
        #expect(omdb == .omdb(apiKey: "key"))
        #expect(TitleExternalRatingsLookup.source(for: .init(omdbApiKey: "   ")) == nil)
        #expect(TitleExternalRatingsLookup.source(for: .init(tmdbApiKey: "tmdb")) == nil)
        #expect(DetailExternalScoresRequest(item: movie, source: omdb)?.imdbID == "tt0133093")
        #expect(DetailExternalScoresRequest(item: movie, source: nil) == nil)
        let tmdbOnly = MediaItem(id: "movie-tmdb-603", type: .movie, title: "No IMDb", tmdbId: 603)
        #expect(DetailExternalScoresRequest(item: tmdbOnly, source: omdb) == nil)
        let other = MediaItem(id: "movie-omdb-tt0000001", type: .movie, title: "Other")
        #expect(DetailExternalScoresRequest(item: movie, source: omdb) != DetailExternalScoresRequest(item: other, source: omdb))
    }
}

@Suite("Title trailer (YAWF parity)")
struct TitleTrailerTests {
    @Test func tmdbVideosPickYAWFsTrailerInTheCatalogLanguageFirst() async throws {
        let log = ParityRequestLog()
        let session = URLProtocolHarness.makeSession { request in
            log.record(request.url)
            return try parityJSON(request, """
            {"id":603,"results":[
              {"key":"bad key!","site":"YouTube","type":"Trailer","official":true,"iso_639_1":"fr"},
              {"key":"teaser00001","site":"YouTube","type":"Teaser","official":true,"iso_639_1":"fr"},
              {"key":"vimeo000001","site":"Vimeo","type":"Trailer","official":true,"iso_639_1":"fr"},
              {"key":"enTrailer01","site":"YouTube","type":"Trailer","official":true,"iso_639_1":"en"},
              {"key":"frTrailer01","site":"YouTube","type":"Trailer","official":false,"iso_639_1":"fr","name":"Bande-annonce"},
              {"key":42,"site":"YouTube"}
            ]}
            """)
        }
        let service = TMDBService(apiKey: "key", locale: CatalogLocale(language: .french), session: session)
        let trailer = try #require(try await service.getTrailer(tmdbId: 603, type: .movie))

        // "bad key!" fails validation; the French official teaser loses to a French trailer.
        #expect(trailer.youTubeKey == "frTrailer01")
        #expect(trailer.name == "Bande-annonce")
        let url = try #require(log.all.first)
        #expect(url.path.hasSuffix("/movie/603/videos"))
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(query.contains(URLQueryItem(name: "include_video_language", value: "fr,en,null")))
    }

    @Test func preferenceOrderMatchesYAWF() {
        typealias V = TMDBVideoList.Video
        let clip = V(key: "clip0000001", site: "YouTube", type: "Clip", official: true)
        let teaser = V(key: "teaser00001", site: "YouTube", type: "Teaser", official: false)
        let officialTeaser = V(key: "teaser00002", site: "YouTube", type: "Teaser", official: true)
        let trailer = V(key: "trailer0001", site: "YouTube", type: "Trailer", official: false)
        let official = V(key: "trailer0002", site: "YouTube", type: "Trailer", official: true)
        #expect(TitleTrailer.preferred(in: [clip, teaser, officialTeaser, trailer, official])?.youTubeKey == "trailer0002")
        #expect(TitleTrailer.preferred(in: [clip, teaser, officialTeaser, trailer])?.youTubeKey == "trailer0001")
        #expect(TitleTrailer.preferred(in: [clip, teaser, officialTeaser])?.youTubeKey == "teaser00002")
        #expect(TitleTrailer.preferred(in: [clip, teaser])?.youTubeKey == "teaser00001")
        #expect(TitleTrailer.preferred(in: [clip])?.youTubeKey == "clip0000001")
        #expect(TitleTrailer.preferred(in: [V(key: "x", site: "YouTube", type: "Trailer", official: true)]) == nil)
        #expect(TitleTrailer.preferred(in: []) == nil)
        // A plain decoder (no snake-case conversion) still reads the language.
        let plain = try? JSONDecoder().decode(TMDBVideoList.self,
            from: Data(#"{"results":[{"key":"plainKey001","site":"YouTube","type":"Trailer","iso_639_1":"de"}]}"#.utf8))
        #expect(plain?.results.first?.language == "de")
    }

    @Test func urlsUseYouTubesEmbedAndWatchPagesOnly() throws {
        let trailer = try #require(TitleTrailer(youTubeKey: "dQw4w9WgXcQ"))
        #expect(trailer.embedURL.absoluteString ==
            "https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ?autoplay=1&rel=0&modestbranding=1&playsinline=1")
        #expect(trailer.watchURL.absoluteString == "https://www.youtube.com/watch?v=dQw4w9WgXcQ")
        #expect(TitleTrailer(youTubeKey: "abc/../x") == nil)
        #expect(TitleTrailer(youTubeKey: "dQw4w9WgXcQ\"><script>") == nil)
        let html = DetailTrailerPlayer.html(for: trailer, title: #"Tom & "Jerry" <1>"#)
        #expect(html.contains(#"title="Tom &amp; &quot;Jerry&quot; &lt;1&gt; trailer""#))
        #expect(html.contains(trailer.embedURL.absoluteString))
    }

    @Test func theTrailerPageStaysOnYouTubesPrivacyEnhancedHost() throws {
        typealias Policy = DetailTrailerNavigationPolicy
        let trailer = try #require(TitleTrailer(youTubeKey: "dQw4w9WgXcQ"))
        #expect(Policy.allows(DetailTrailerPlayer.baseURL, opensNewWindow: false))
        #expect(Policy.allows(trailer.embedURL, opensNewWindow: false))
        #expect(Policy.allows(URL(string: "about:blank"), opensNewWindow: false))
        for blocked in ["https://www.youtube.com/watch?v=dQw4w9WgXcQ", "http://www.youtube-nocookie.com/embed/x",
                        "https://youtube-nocookie.com/embed/x", "https://www.youtube-nocookie.com.example.com/embed/x",
                        "https://user@www.youtube-nocookie.com/embed/x", "https://www.youtube-nocookie.com:8443/embed/x",
                        "https://accounts.google.com/ServiceLogin", "javascript:alert(1)", "about:config"] {
            #expect(!Policy.allows(URL(string: blocked), opensNewWindow: false), "\(blocked)")
        }
        // Links that open a window ("Watch on YouTube") never do, even on the embed host.
        #expect(!Policy.allows(trailer.embedURL, opensNewWindow: true))
        #expect(!Policy.allows(nil, opensNewWindow: false))
        // A redirect's response off the host is refused too.
        #expect(Policy.allowsResponse(from: trailer.embedURL))
        #expect(!Policy.allowsResponse(from: URL(string: "https://www.youtube.com/embed/x")))
        #expect(!Policy.allowsResponse(from: nil))
    }

    @Test func trailerNeedsATMDBKeyAndAnIdentityAndStandardPrivacy() throws {
        let configuration = MetadataProviderConfiguration(omdbApiKey: "omdb", tmdbApiKey: " tmdb ")
        let byTMDB = MediaItem(id: "movie-omdb-tt0133093", type: .movie, title: "M", tmdbId: 603)
        let request = try #require(TitleTrailerLookup.Request(item: byTMDB, configuration: configuration))
        #expect(request.apiKey == "tmdb" && request.tmdbID == 603 && request.imdbID == "tt0133093")
        let byIMDb = MediaItem(id: "series-omdb-tt0944947", type: .series, title: "S")
        #expect(TitleTrailerLookup.Request(item: byIMDb, configuration: configuration)?.imdbID == "tt0944947")
        #expect(TitleTrailerLookup.Request(item: byTMDB, configuration: .init(omdbApiKey: "omdb")) == nil)
        #expect(TitleTrailerLookup.Request(item: nil, configuration: configuration) == nil)
        #expect(TitleTrailerLookup.isAllowed(in: .standard))
        #expect(!TitleTrailerLookup.isAllowed(in: .fullLocal))
        #expect(!TitleTrailerLookup.isAllowed(in: .offline))
    }
}

@Suite("Player start volume (YAWF parity)")
struct PlayerStartVolumeTests {
    @Test func lastUsedKeepsTheRememberedOutput() {
        let remembered = PlayerOutputPreference.standard.settingVolume(0.4)
        #expect(PlayerStartVolume.openingPreference(stored: PlayerStartVolume.lastUsed, current: remembered) == remembered)
        #expect(PlayerStartVolume.openingPreference(stored: 140, current: remembered) == remembered)
        #expect(PlayerStartVolume.openingPreference(stored: -7, current: remembered) == remembered)
    }

    @Test func aSetVolumeReplacesTheRememberedLevelAndUnmutes() {
        let mutedQuiet = PlayerOutputPreference.standard.settingVolume(0.2).togglingMute()
        let opening = PlayerStartVolume.openingPreference(stored: 70, current: mutedQuiet)
        #expect(opening.outputVolume == 0.7)
        #expect(!opening.isMuted)
        // Round-trips through storage the player reads at open.
        #expect(PlayerOutputPreference.decode(opening.encoded).outputVolume == 0.7)
    }

    @Test func zeroStartsMutedAndUnmuteReturnsToTheLastAudibleLevel() {
        let remembered = PlayerOutputPreference.standard.settingVolume(0.4)
        let opening = PlayerStartVolume.openingPreference(stored: 0, current: remembered)
        #expect(opening.isMuted && opening.outputVolume == 0)
        #expect(opening.togglingMute().outputVolume == 0.4)
    }

    @Test func storageSnapsToStepsAndReadsItsOwnKey() throws {
        #expect(PlayerStartVolume.stored(percent: 72) == 70)
        #expect(PlayerStartVolume.stored(percent: 73) == 75)
        #expect(PlayerStartVolume.stored(percent: 130) == 100)
        #expect(PlayerStartVolume.stored(percent: -3) == 0)
        #expect(PlayerStartVolume.stored(percent: .nan) == PlayerStartVolume.lastUsed)
        let suite = "vpstudio.start-volume.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(PlayerStartVolume.storedValue(defaults) == PlayerStartVolume.lastUsed)
        defaults.set(55, forKey: PlayerStartVolume.storageKey)
        #expect(PlayerStartVolume.storedValue(defaults) == 55)
        // The in-player slider writes a different key.
        defaults.set(PlayerOutputPreference.standard.settingVolume(0.1).encoded, forKey: PlayerOutputPreference.storageKey)
        #expect(PlayerStartVolume.storedValue(defaults) == 55)
        #expect(PlayerStartVolume.summary(stored: 55) == "New players start at 55%.")
        #expect(PlayerStartVolume.summary(stored: 0) == "New players start muted.")
        #expect(PlayerStartVolume.summary(stored: -1) == "New players start at the last volume you used.")
    }
}

/// Detached renders for review. Set VPSTUDIO_YAWF_PARITY_OUTPUT to an
/// existing directory to keep the PNGs. These are not mounted checks.
@MainActor
@Suite("YAWF parity renders")
struct YAWFParityRenderTests {
    private let movie = MediaItem(id: "movie-omdb-tt0133093", type: .movie, title: "Score Fixture", year: 1999,
                                  imdbRating: 8.7, runtime: 136)

    private func render(_ view: some View, width: CGFloat, size: DynamicTypeSize = .large, name: String?) throws -> CGImage {
        let content = view.frame(width: width).padding(24)
            .background(Color(red: 0.08, green: 0.09, blue: 0.12))
            .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        if let name, let path = ProcessInfo.processInfo.environment["VPSTUDIO_YAWF_PARITY_OUTPUT"] {
            let png = try #require(UIImage(cgImage: image).pngData())
            try png.write(to: URL(fileURLWithPath: path).appending(path: name + ".png"))
        }
        return image
    }

    private func facts(_ ratings: TitleExternalRatings?, item: MediaItem? = nil) -> some View {
        DetailFactsRow(mediaType: .movie, item: item ?? movie, seasons: [], contentRating: nil,
                       externalRatings: ratings) { EmptyView() }
    }

    private func png(_ image: CGImage) throws -> Data { try #require(UIImage(cgImage: image).pngData()) }

    @Test func scoresAppearBesideIMDbAndUnavailableOnesLeaveNoTrace() throws {
        let all = TitleExternalRatings(imdb: 8.7, rottenTomatoesPercent: 83, metascore: 73)
        let full = try render(facts(all), width: 760, name: "ratings-all")
        let imdbOnly = try render(facts(nil), width: 760, name: "ratings-imdb-only")
        let notAvailable = TitleExternalRatings.fromOMDb(imdbRating: "N/A", ratings: [("Rotten Tomatoes", "N/A")],
                                                         metascore: "N/A")
        let hidden = try render(facts(notAvailable), width: 760, name: "ratings-not-available")
        _ = try render(facts(TitleExternalRatings(rottenTomatoesPercent: 64)), width: 760, name: "ratings-rt-only")
        _ = try render(facts(all), width: 360, size: .accessibility5, name: "ratings-all-ax5")
        let serverMode = MediaItem(id: "movie-omdb-tt0133093", type: .movie, title: "Server", year: 1999, runtime: 136)
        _ = try render(facts(TitleExternalRatings(imdb: 7.4, rottenTomatoesPercent: 91), item: serverMode),
                       width: 760, name: "ratings-server-mode")

        #expect(try png(hidden) == png(imdbOnly))
        #expect(try png(full) != png(imdbOnly))
    }

    @Test func trailerSheetAndPrivacyNotice() throws {
        let trailer = try #require(TitleTrailer(youTubeKey: "dQw4w9WgXcQ"))
        let open = try render(DetailTrailerSheet(trailer: trailer, title: "Score Fixture", networkMode: .standard,
                                                 showsPlayer: false), width: 900, name: "trailer-sheet")
        let blocked = try render(DetailTrailerSheet(trailer: trailer, title: "Score Fixture", networkMode: .fullLocal,
                                                    showsPlayer: false), width: 900, name: "trailer-blocked")
        _ = try render(DetailTrailerButton(trailer: trailer, title: "Score Fixture").fixedSize(), width: 300,
                       name: "trailer-button")
        _ = try render(DetailTrailerSheet(trailer: trailer, title: "A Considerably Longer Title For Wrapping",
                       networkMode: .standard, showsPlayer: false), width: 640, size: .accessibility5,
                       name: "trailer-sheet-ax5")
        #expect(open.height > blocked.height)
    }

    @Test func startVolumeSettingBothStates() throws {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: PlayerStartVolume.storageKey)
        defer {
            if let previous { defaults.set(previous, forKey: PlayerStartVolume.storageKey) }
            else { defaults.removeObject(forKey: PlayerStartVolume.storageKey) }
        }
        defaults.removeObject(forKey: PlayerStartVolume.storageKey)
        let lastUsed = try render(PlayerStartVolumeSetting(), width: 640, name: "start-volume-last-used")
        defaults.set(60, forKey: PlayerStartVolume.storageKey)
        let fixed = try render(PlayerStartVolumeSetting(), width: 640, name: "start-volume-60")
        _ = try render(PlayerStartVolumeSetting(), width: 360, size: .accessibility5, name: "start-volume-60-ax5")
        #expect(fixed.height > lastUsed.height)
    }
}
