import Foundation
import Synchronization
import Testing
@testable import VPStudio

@Suite("Media server originals, captions and watch reporting")
struct ServerLibraryTests {
    private static func reply(_ request: URLRequest, _ body: String, status: Int = 200,
                              headers: [String: String] = [:]) throws -> (HTTPURLResponse, Data) {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)
        else { throw SourceIssue.invalidResponse }
        return (response, Data(body.utf8))
    }

    @Test(arguments: [MediaSource.Kind.jellyfin, .emby])
    func signInSeriesEpisodeAndStaticVideo(kind: MediaSource.Kind) async throws {
        let calls = Mutex<[String]>([])
        let session = URLProtocolHarness.makeSession { request in
            guard let path = request.url?.path else { throw SourceIssue.address }
            calls.withLock { $0.append(path) }
            if path != "/Users/AuthenticateByName" {
                let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
                if kind == .emby {
                    guard request.value(forHTTPHeaderField: "X-Emby-Token") != nil,
                          auth.contains("UserId="), !auth.contains("Token=") else { throw SourceIssue.authentication }
                } else {
                    guard auth.hasPrefix("MediaBrowser "), auth.contains("Token=") else { throw SourceIssue.authentication }
                }
            }
            let fields = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            switch path {
            case "/Users/AuthenticateByName":
                guard request.httpMethod == "POST" else { throw SourceIssue.invalidResponse }
                return try Self.reply(request, #"{"AccessToken":"\#(UUID().uuidString)","User":{"Id":"viewer"}}"#)
            case "/UserViews", "/Users/viewer/Views":
                return try Self.reply(request, #"{"Items":[{"Id":"shows","Name":"Shows","Type":"CollectionFolder"}]}"#)
            case "/Items", "/Users/viewer/Items":
                let parent = fields.first { $0.name == "ParentId" }?.value
                if parent == "shows" {
                    return try Self.reply(request, #"{"Items":[{"Id":"show","Name":"Harbor","Type":"Series"}]}"#)
                }
                if parent == "show" {
                    return try Self.reply(request, #"{"Items":[{"Id":"season","Name":"Season 1","Type":"Season"}]}"#)
                }
                guard parent == "season", fields.contains(where: { $0.name == "Limit" && $0.value == "80" }) else {
                    throw SourceIssue.invalidResponse
                }
                return try Self.reply(request, """
                {"Items":[{"Id":"one","Name":"Tide","Type":"Episode","ParentIndexNumber":1,"IndexNumber":2,
                  "RunTimeTicks":1200000000,"UserData":{"PlaybackPositionTicks":340000000},
                  "MediaSources":[{"Id":"original","Container":"mkv","Size":1,
                    "MediaStreams":[{"Type":"Subtitle","IsExternal":true,"Index":3,"Codec":"subrip","Language":"eng"},
                                    {"Type":"Subtitle","IsExternal":false,"Index":4,"Codec":"subrip"}]}]}],
                  "TotalRecordCount":100}
                """)
            case "/Videos/one/original/Subtitles/3/Stream.srt":
                return try Self.reply(request, "1\n00:00:01,000 --> 00:00:03,000\nWind\n\n")
            case "/Videos/one/stream":
                guard fields.contains(where: { $0.name == "Static" && $0.value == "true" }),
                      request.value(forHTTPHeaderField: "Range") == "bytes=0-0" else { throw SourceIssue.range }
                return try Self.reply(request, "x", status: 206, headers: ["Content-Range": "bytes 0-0/1", "ETag": "\"v1\""])
            case "/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped":
                return try Self.reply(request, "", status: 204)
            case "/Users/viewer/PlayedItems/one": return try Self.reply(request, "{}")
            default: throw SourceIssue.address
            }
        }
        defer { session.invalidateAndCancel() }
        let http = try SourceHTTP(origin: SourceOrigin("https://127.0.0.1"), configuration: session.configuration)
        let login = try await ServerLibrary.signIn(kind: kind, http: http, clientID: UUID().uuidString,
                                                   account: .init(username: "viewer", password: UUID().uuidString))
        let library = try ServerLibrary(kind: kind, http: http, session: login)
        var parent = ""
        for expected in ["shows", "show", "season"] {
            let page = try await library.page(parent: parent, offset: 0)
            #expect(page.rows.first?.isFolder == true)
            parent = try #require(page.rows.first?.id)
            #expect(parent == expected)
        }
        let page = try await library.page(parent: parent, offset: 0)
        #expect(page.nextOffset == 1)
        let row = try #require(page.rows.first)
        let video = try #require(row.media)
        #expect(video.resume == 34 && video.captions.count == 1 && row.playable)
        let input = try await library.open(video, size: row.size)
        try await checkSubtitles(input)
        let play = UUID()
        for event in [ServerLibrary.Event.started, .progress, .stopped, .watched] {
            try await library.report(event, video: video, position: 70, duration: 120, playID: play)
        }
        let observed = calls.withLock { $0 }
        #expect(observed.suffix(4).elementsEqual(["/Sessions/Playing", "/Sessions/Playing/Progress",
                                                 "/Sessions/Playing/Stopped", "/Users/viewer/PlayedItems/one"]))
        #expect(observed.count == 11)
    }

    @MainActor private func checkSubtitles(_ input: SourceRangeInput) throws {
        let engine = VPPlayerEngine()
        input.installSubtitles(in: engine)
        input.installSubtitles(in: engine)
        let caption = try #require(input.subtitles.first)
        let track = try #require(engine.loadedSubtitleTrackID(for: caption.localFileTrackKey))
        #expect(engine.subtitleTracks.filter { $0.id == track }.count == 1)
        #expect(!engine.subtitlesEnabled || engine.selectedSubtitleTrack != track)
        engine.currentTime = 2
        engine.selectSubtitleTrack(track)
        #expect(engine.currentSubtitleText == "Wind")
    }

    @Test func plexPinIsCheckedOnceAndUsesOnlyAViewerMatchedResource() async throws {
        let paths = Mutex<[String]>([])
        let session = URLProtocolHarness.makeSession { request in
            let path = request.url?.path ?? ""
            paths.withLock { $0.append(path) }
            switch path {
            case "/api/v2/pins": return try Self.reply(request, #"{"code":"ABCD","id":15}"#, status: 201)
            case "/api/v2/pins/15": return try Self.reply(request, #"{"authToken":"\#(UUID().uuidString)"}"#)
            case "/api/v2/resources":
                return try Self.reply(request, """
                [{"clientIdentifier":"player","provides":"client"},
                 {"clientIdentifier":"other","provides":"server","accessToken":"\(UUID().uuidString)",
                  "connections":[{"uri":"https://127.0.0.2:32400"}]},
                 {"clientIdentifier":"chosen","provides":"server","accessToken":"\(UUID().uuidString)",
                  "connections":[{"uri":"https://127.0.0.1:32400"}]}]
                """)
            case "/library/sections":
                return try Self.reply(request, #"{"MediaContainer":{"Directory":[{"title":"Shows","key":"2","type":"show"}]}}"#)
            case "/library/sections/2/all":
                return try Self.reply(request, """
                {"MediaContainer":{"Metadata":[{"type":"movie","title":"Harbor","ratingKey":"15","Media":[
                  {"container":"mkv","Part":[{"id":21,"key":"/library/parts/21/100/file.mkv","size":1}]}]},
                  {"type":"movie","title":"Unsafe","ratingKey":"22","Media":[
                  {"container":"mkv","Part":[{"id":22,"key":"https://127.0.0.2/file.mkv"}]}]}]}}
                """)
            case "/library/metadata/15":
                return try Self.reply(request, """
                {"MediaContainer":{"Metadata":[{"type":"movie","title":"Harbor","ratingKey":"15","Media":[
                  {"container":"mkv","Part":[{"id":21,"key":"/library/parts/21/100/file.mkv","size":1,
                   "Stream":[{"id":17,"streamType":3,"codec":"srt","key":"/library/streams/17","languageCode":"eng"}]}]}]}]}}
                """)
            case "/library/streams/17":
                return try Self.reply(request, "1\n00:00:01,000 --> 00:00:03,000\nWind\n\n")
            case "/library/parts/21/100/file.mkv":
                return try Self.reply(request, "x", status: 206, headers: ["Content-Range": "bytes 0-0/1", "ETag": "\"v\""])
            case "/:/timeline", "/:/scrobble": return try Self.reply(request, "")
            default: throw SourceIssue.address
            }
        }
        defer { session.invalidateAndCancel() }
        let origin = try SourceOrigin("https://127.0.0.1:32400")
        let signIn = try PlexSignIn(clientID: UUID().uuidString, loopbackFixture: session.configuration)
        let pin = try await signIn.begin()
        let account = try await signIn.finish(pin, matching: origin)
        let matched = account.userID == "chosen"
        #expect(matched)
        let http = try SourceHTTP(origin: origin, configuration: session.configuration)
        let library = try ServerLibrary(kind: .plex, http: http, session: account)
        let sections = try await library.page(parent: "", offset: 0)
        let section = try #require(sections.rows.first)
        let rows = try await library.page(parent: section.id, offset: 0)
        #expect(rows.rows.count == 1)
        let movie = try #require(rows.rows.first?.media)
        let input = try await library.open(movie, size: 1)
        try await checkSubtitles(input)
        let id = UUID()
        try await library.report(.progress, video: movie, position: 25, duration: 60, playID: id)
        try await library.report(.watched, video: movie, position: 60, duration: 60, playID: id)
        #expect(paths.withLock { $0.count } == 10)
    }

    @Test(arguments: ["keep", "guest", "forget", "reset"])
    func onlyCommittedPlaybackInTheSameGuestEpochReports(_ scenario: String) async throws {
        let paths = Mutex<[String]>([])
        let fixture = URLProtocolHarness.makeSession { request in
            let path = request.url?.path ?? ""
            paths.withLock { $0.append(path) }
            return try Self.reply(request, "", status: path.contains("PlayedItems") ? 200 : 204)
        }
        defer { fixture.invalidateAndCancel() }
        let address = "https://127.0.0.1"
        let http = try SourceHTTP(origin: SourceOrigin(address), configuration: fixture.configuration)
        let library = try ServerLibrary(kind: .jellyfin, http: http, session: .init(
            userID: "viewer", access: UUID().uuidString, clientID: UUID().uuidString))
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let store = MediaSourceStore(database: database, secrets: TestSecretStore())
        let source = MediaSource(id: UUID().uuidString, kind: .jellyfin, name: "Home", address: address,
                                 bookmark: nil, requiresAccount: true)
        try await store.add(source, account: SourceAccount(username: "", password: "", session: library.session))
        let video = ServerVideo(itemID: "video", sourceID: "original", path: "Videos/video/stream",
                                captions: [], resume: 40, duration: 120)
        let item = SourceItem(id: video.itemID, name: "Feature.mkv", isFolder: false, size: 1, media: video)
        let input = try SourceRangeInput(length: 1) { _ in Data([1]) }
        let stream = try input.stream(for: item)
        let playback = try await SourcePlayback.prepare(stream: stream, source: source, item: item,
                                                        store: store, server: library)
        let sink = try #require(playback.reporter)
        #expect(playback.request.downloadedStart(for: stream, episodeID: nil) == .offerResume(time: 40, duration: 120))
        await sink.update(closing: false)
        #expect(paths.withLock { $0.isEmpty })
        try await database.saveWatchHistory(.init(id: UUID().uuidString, mediaId: playback.request.mediaId,
            title: item.name, progress: 42, duration: 120, watchedAt: Date().addingTimeInterval(1), isCompleted: false))
        await sink.update(closing: false)
        await sink.update(closing: false)
        let started = ["/Sessions/Playing", "/Sessions/Playing/Progress"]
        #expect(paths.withLock { $0 } == started)
        if scenario == "forget" {
            try await store.forget(source)
        } else if scenario == "reset" {
            await store.gate.beginReset(nextGeneration: 1)
            await store.gate.finishReset()
        } else if scenario == "guest" {
            _ = try await database.setGuestModeAndUpdateSearchHistoryAuthority("true")
            _ = try await database.setGuestModeAndUpdateSearchHistoryAuthority("false")
        }
        try await database.saveWatchHistory(.init(id: UUID().uuidString, mediaId: playback.request.mediaId,
            title: item.name, progress: 120, duration: 120, watchedAt: Date().addingTimeInterval(2), isCompleted: true))
        await sink.update(closing: true)
        await sink.update(closing: true)
        let completed = ["/Sessions/Playing/Progress", "/Sessions/Playing/Stopped", "/Users/viewer/PlayedItems/video"]
        #expect(paths.withLock { $0 } == started + (scenario == "keep" ? completed : []))
    }
}
