import Foundation
import os
import Testing
@testable import VPStudio

@Suite(.serialized)
struct YAWFSubtitleCatalogTests {
    #if os(visionOS)
    @Test @MainActor
    func correctedRoomTitleRecoversTheExactEpisodeAfterAnEmptyCatalogReply() async throws {
        let original = "Bleach: Thousand-Year Blood War", alternate = "Bleach Thousand Year Blood War"
        let fixture = try await makeFixture(requiredCorrectedTitle: alternate)
        defer { fixture.session.invalidateAndCancel() }
        let lookup = try #require(SubtitleCatalogLookup.resolve(imdbID: "tt14986406", tmdbID: nil,
            mediaTitle: original, fallbackQuery: "", episodeID: "s2e3", catalogCoordinate: nil, requiresEpisode: true))
        let language = SubtitleCatalogLanguage.vietnamese.codes(preferred: ["en"])
        let originalScope = try #require(lookup.yawfSearchRequest(title: original, languages: language))
        #expect(try await fixture.client.searchSubtitleCatalog(originalScope, forPlaybackURL: playbackURL).isEmpty)
        let room = ImmersiveSubtitleCatalog.Requests(titleSeed: lookup.manualTitleSeed(for: .yawfStream, mediaTitle: original))
        var proposedTitle: String?
        #expect(room.beginSearch(edited: "  \(alternate)  ") { manualTitle in
            proposedTitle = manualTitle
            return UUID()
        })
        let submittedTitle = try #require(proposedTitle)
        let edited = try #require(lookup.replacingTitleQuery(submittedTitle, for: .yawfStream))
        let scope = try #require(edited.yawfSearchRequest(title: nil, languages: language))
        #expect(scope.season == originalScope.season && scope.episode == originalScope.episode && scope.languages == originalScope.languages)
        let results = try await fixture.client.searchSubtitleCatalog(scope, forPlaybackURL: playbackURL)
        let match = try #require(results.first)
        #expect(results.count == 1 && match.subtitle.language == "vi")
        let content = try await fixture.client.fetchSubtitleCatalogEntry(match)
        var subtitle = match.subtitle
        let file = try PlayerExternalSubtitleWriter.write(content: content, source: subtitle)
        defer { try? FileManager.default.removeItem(at: file) }
        subtitle.url = file.absoluteString
        let engine = VPPlayerEngine()
        engine.installPreparedExternalSubtitle(try await PreparedExternalSubtitle.loadAsync(subtitle))
        engine.updateSubtitleText(at: 25)
        #expect(engine.currentSubtitleText == "YAWF S02E03 · Tiếng Việt")
        engine.updateSubtitleText(at: 29)
        #expect(engine.currentSubtitleText == nil)
        let trace = fixture.requests.withLock { $0 }
        #expect(trace.map(\.url?.path) == ["/root/api/bootstrap", "/root/api/subtitles/search",
                                          "/root/api/subtitles/search", "/root/api/subtitles/fetch"])
        let searches = try trace.filter { $0.url?.path == "/root/api/subtitles/search" }.map(json)
        #expect(searches.map { $0["query"] as? String } == [original, alternate])
        #expect(searches.allSatisfy {
            $0["season"] as? Int == 2 && $0["episode"] as? Int == 3 && $0["languages"] as? [String] == ["vi"]
                && $0["imdbId"] == nil
        })
    }
    #endif

    @Test @MainActor
    func explicitVietnameseSearchLoadsTheSameEpisodesTimedCue() async throws {
        let fixture = try await makeFixture(explicitLanguageCode: "vi")
        defer { fixture.session.invalidateAndCancel() }
        let lookup = try #require(SubtitleCatalogLookup.resolve(imdbID: "tt1100110", tmdbID: nil,
            mediaTitle: "Night Shift", fallbackQuery: "", episodeID: "s2e3", catalogCoordinate: nil, requiresEpisode: true))
        let scope = try #require(lookup.yawfSearchRequest(title: "Night Shift",
            languages: SubtitleCatalogLanguage.vietnamese.codes(preferred: ["fr"])))
        let results = try await fixture.client.searchSubtitleCatalog(scope, forPlaybackURL: playbackURL)
        let match = try #require(results.first)
        #expect(results.count == 1 && match.subtitle.language == "vi")
        let content = try await fixture.client.fetchSubtitleCatalogEntry(match)
        var subtitle = match.subtitle
        let file = try PlayerExternalSubtitleWriter.write(content: content, source: subtitle)
        defer { try? FileManager.default.removeItem(at: file) }
        subtitle.url = file.absoluteString
        let engine = VPPlayerEngine()
        engine.installPreparedExternalSubtitle(try await PreparedExternalSubtitle.loadAsync(subtitle))
        engine.updateSubtitleText(at: 25)
        #expect(engine.currentSubtitleText == "YAWF S02E03 · Tiếng Việt")
        engine.updateSubtitleText(at: 29)
        #expect(engine.currentSubtitleText == nil)
        let requests = fixture.requests.withLock { $0 }
        #expect(requests.map(\.url?.path) == ["/root/api/bootstrap", "/root/api/subtitles/search", "/root/api/subtitles/fetch"])
        let posts = requests.filter { $0.httpMethod == "POST" }
        try #require(posts.count == 2)
        let query = try json(posts[0])
        #expect(query["languages"] as? [String] == ["vi"])
        #expect(query["query"] as? String == "Night Shift")
        #expect(query["season"] as? Int == 2 && query["episode"] as? Int == 3)
        #expect(try json(posts[1]) as? [String: String] == ["fileId": "91"])
    }

    private let playbackURL = URL(string: "https://stream.example.com/root/api/external-stream/fixture/session-capability")!

    @Test @MainActor
    func authenticatedServerSearchAndFetchProducesTheRequestedCueWithoutALocalKey() async throws {
        let fixture = try await makeFixture()
        defer { fixture.session.invalidateAndCancel() }
        #expect(try await fixture.settings.getString(key: SettingsKeys.openSubtitlesApiKey) == nil)
        let lookup = try #require(SubtitleCatalogLookup.resolve(imdbID: "tt1100110", tmdbID: nil, mediaTitle: "Night Shift",
            fallbackQuery: "", episodeID: "series-tmdb-9-s2e3", catalogCoordinate: nil, requiresEpisode: true))
        let scope = try #require(lookup.yawfSearchRequest(title: "Night Shift", languages: [" fr ", "FR"]))
        let results = try await fixture.client.searchSubtitleCatalog(scope, forPlaybackURL: playbackURL)
        #expect(results.map(\.id) == ["yawf.23"])
        let result = try #require(results.first)
        #expect(result.subtitle.fileId == nil)
        #expect(result.subtitle.format == .vtt)
        #expect(result.subtitle.source == "YAWF Stream")
        let vtt = try await fixture.client.fetchSubtitleCatalogEntry(result)
        var subtitle = result.subtitle
        let file = try PlayerExternalSubtitleWriter.write(content: vtt, source: subtitle)
        defer { try? FileManager.default.removeItem(at: file) }
        subtitle.url = file.absoluteString
        let engine = VPPlayerEngine()
        engine.installPreparedExternalSubtitle(try await PreparedExternalSubtitle.loadAsync(subtitle))
        engine.updateSubtitleText(at: 25)
        #expect(engine.currentSubtitleText == "YAWF S02E03 · Bonjour")
        engine.updateSubtitleText(at: 29)
        #expect(engine.currentSubtitleText == nil)

        let requests = fixture.requests.withLock { $0 }
        #expect(requests.map(\.url?.path) == ["/root/api/bootstrap", "/root/api/subtitles/search", "/root/api/subtitles/fetch"])
        let posts = requests.filter { $0.httpMethod == "POST" }
        #expect(posts.count == 2 && posts.allSatisfy {
            $0.value(forHTTPHeaderField: "Cookie") == "yawf_session=fixture-session"
                && $0.value(forHTTPHeaderField: "x-csrf-token") == "fixture-csrf"
                && $0.value(forHTTPHeaderField: "Api-Key") == nil
                && $0.value(forHTTPHeaderField: "Cache-Control") == "no-store"
        })
        let search = try json(posts[0])
        #expect(Set(search.keys) == ["query", "season", "episode", "languages"])
        #expect(search["query"] as? String == "Night Shift")
        #expect(search["season"] as? Int == 2 && search["episode"] as? Int == 3)
        #expect(search["languages"] as? [String] == ["fr"])
        let fetch = try json(posts[1])
        #expect(fetch as? [String: String] == ["fileId": "23"])
    }

    @Test
    func savedEpisodeScriptSelectsItsAuthorizedEntryInsteadOfTheFirstResponse() async throws {
        let fixture = try await makeFixture(mixedSavedCaptions: true)
        defer { fixture.session.invalidateAndCancel() }
        let lookup = try #require(SubtitleCatalogLookup.resolve(imdbID: "tt1100110", tmdbID: nil, mediaTitle: "Night Shift",
            fallbackQuery: "", episodeID: "episode-omdb-tt3322110", catalogCoordinate: nil, requiresEpisode: true))
        let savedTrack = PlayerTitlePreferences.Track(name: "S02E03.srt", language: "zh-Hant")
        let languages = PlayerSubtitlePolicy.automaticCatalogLanguages(savedTrack: savedTrack, configuredLanguageSetting: "en",
            systemPreferredLanguages: ["en-US"], closedCaptioningEnabled: true)
        let scope = try #require(lookup.yawfSearchRequest(title: "Night Shift", languages: languages))
        let entries = try await fixture.client.searchSubtitleCatalog(scope, forPlaybackURL: playbackURL)
        #expect(entries.map(\.id) == ["yawf.31", "yawf.32", "yawf.23"])
        let selected = try #require(PlayerSubtitlePolicy.savedCatalogMatch(in: entries, savedTrack: savedTrack, subtitle: \.subtitle))
        let content = try await fixture.client.fetchSubtitleCatalogEntry(selected)
        #expect(content.contains("YAWF S02E03 · 繁體字幕"))
        let posts = fixture.requests.withLock { $0 }.filter { $0.httpMethod == "POST" }
        try #require(posts.count == 2)
        #expect(try json(posts[0])["languages"] as? [String] == ["zh-tw"])
        #expect(try json(posts[1]) as? [String: String] == ["fileId": "23", "imdbId": "tt3322110"])
    }

    @Test @MainActor
    func aReopenedChoiceResolvesOnlyThroughTheFreshServerEntry() async throws {
        let fixture = try await makeFixture(sameNamedCopies: true)
        defer { fixture.session.invalidateAndCancel() }
        let scope = YAWFSubtitleSearchRequest(imdbId: "tt3322110", query: nil, season: nil, episode: nil, languages: ["fr"])
        let first = try await fixture.client.searchSubtitleCatalog(scope, forPlaybackURL: playbackURL)
        let chosen = try #require(first.first { $0.id == "yawf.alternate-cut" })
        var subtitle = chosen.subtitle
        let content = try await fixture.client.fetchSubtitleCatalogEntry(chosen)
        let file = try PlayerExternalSubtitleWriter.write(content: content, source: subtitle)
        defer { try? FileManager.default.removeItem(at: file) }
        subtitle.url = file.absoluteString
        let engine = VPPlayerEngine()
        let id = try engine.addPreparedExternalSubtitle(PreparedExternalSubtitle.load(subtitle), key: chosen.playbackLibraryKey)
        let row = try #require(engine.subtitleTracks.first { $0.id == id })
        let encoded = try #require(PlayerTitlePreferences(subtitle: row.subtitlePreference).encoded)
        #expect(!encoded.contains("alternate-cut") && !encoded.contains("stream.example.com") && !encoded.contains("tt3322110"))
        let saved = try #require(PlayerTitlePreferences.decode(encoded).subtitle)
        func match(_ fresh: [YAWFSubtitleCatalogEntry]) -> YAWFSubtitleCatalogEntry? {
            PlayerSubtitlePolicy.savedCatalogMatch(in: fresh, savedTrack: saved,
                                                    subtitle: \.subtitle, catalogKey: \.playbackLibraryKey)
        }
        let reopened = YAWFStreamClient(settingsManager: fixture.settings, session: fixture.session)
        let fresh = try await reopened.searchSubtitleCatalog(scope, forPlaybackURL: playbackURL)
        try #require(fresh.map(\.id) == ["yawf.23", "yawf.alternate-cut"])
        #expect(Set(fresh.map(\.subtitle.fileName)) == ["S02E03.fr.srt"])
        #expect(match([fresh[0]]) == nil)
        let selected = try #require(match(fresh))
        #expect(selected.id == chosen.id && selected.playbackLibraryKey != chosen.playbackLibraryKey)
        let rows = fresh.map(PlayerSubtitleCatalogCandidate.server)
        #expect(PlayerSubtitlePolicy.lastChosenID(in: rows, savedTrack: saved) == selected.id)
        await #expect(throws: YAWFStreamError.subtitleCatalogChanged) { try await reopened.fetchSubtitleCatalogEntry(chosen) }
        _ = try await reopened.fetchSubtitleCatalogEntry(selected)
        let posts = fixture.requests.withLock { $0 }.filter { $0.url?.path == "/root/api/subtitles/fetch" }
        #expect(posts.count == 2)
        let fetch = try #require(posts.last)
        #expect(try json(fetch) as? [String: String] == ["fileId": "alternate-cut", "imdbId": "tt3322110"])
        let other = YAWFSubtitleSearchRequest(imdbId: "tt3322111", query: nil, season: nil, episode: nil, languages: ["fr"])
        let anotherEpisode = try await reopened.searchSubtitleCatalog(other, forPlaybackURL: playbackURL)
        #expect(match(anotherEpisode) == nil)
        try await fixture.settings.setString(key: SettingsKeys.yawfStreamUsername, value: "other viewer")
        let anotherAccount = try await reopened.searchSubtitleCatalog(scope, forPlaybackURL: playbackURL)
        #expect(match(anotherAccount) == nil)
        #expect(PlayerSubtitlePolicy.lastChosenID(in: anotherAccount.map(PlayerSubtitleCatalogCandidate.server),
                                                savedTrack: saved) == nil)
    }

    @Test @MainActor
    func manualFiltersKeepSameNamedServerCopiesDistinctWithoutAnotherSearch() async throws {
        let fixture = try await makeFixture(mixedAutomaticCaptions: true)
        defer { fixture.session.invalidateAndCancel() }
        let scope = YAWFSubtitleSearchRequest(imdbId: "tt3322110", query: nil, season: nil, episode: nil, languages: ["fr", "en"])
        let entries = try await fixture.client.searchSubtitleCatalog(scope, forPlaybackURL: playbackURL)
        let candidates = entries.map(PlayerSubtitleCatalogCandidate.server)
        func filtered(_ filter: SubtitleCatalogFilter) -> [PlayerSubtitleCatalogCandidate] {
            SubtitleCatalogResults(candidates, filter: filter) {
                PlayerSubtitlePolicy.catalogTrackPreference(for: $0.subtitle).role
            }.rows
        }
        let dialogue = filtered(.dialogue)
        let captions = filtered(.captions)
        #expect(dialogue.map(\.id) == ["yawf.31", "yawf.23"])
        #expect(filtered(.forced).map(\.id) == ["yawf.25"])
        #expect(captions.map(\.id) == ["yawf.24"])
        let selected = try #require(captions.first)
        #expect(selected.subtitle.fileName == dialogue.last?.subtitle.fileName)
        guard case .server(let entry) = selected else {
            Issue.record("Filtering must not turn a server result into a direct download")
            return
        }
        let text = try await fixture.client.fetchSubtitleCatalogEntry(entry)
        #expect(text.contains("YAWF S02E03 · Bonjour"))
        let posts = fixture.requests.withLock { $0 }.filter { $0.httpMethod == "POST" }
        try #require(posts.count == 2)
        #expect(posts.first?.url?.path == "/root/api/subtitles/search")
        #expect(try json(posts[1]) as? [String: String] == ["fileId": "24", "imdbId": "tt3322110"])
    }

    @Test(arguments: [false, true])
    @MainActor
    func automaticServerChoiceUsesThePreferredLanguageAndCaptionRole(_ prefersSDH: Bool) async throws {
        let fixture = try await makeFixture(mixedAutomaticCaptions: true)
        defer { fixture.session.invalidateAndCancel() }
        let scope = YAWFSubtitleSearchRequest(imdbId: "tt3322110", query: nil, season: nil, episode: nil, languages: ["fr", "en"])
        let entries = try await fixture.client.searchSubtitleCatalog(scope, forPlaybackURL: playbackURL)
        #expect(entries.map(\.id) == ["yawf.31", "yawf.25", "yawf.23", "yawf.24"])
        let engine = VPPlayerEngine()
        let expectedID = prefersSDH ? "24" : "23"
        try await ExternalSubtitleDownloadTransaction.validateAndCommitFirstAutomatic(
            entries.map(PlayerSubtitleCatalogCandidate.server), languages: scope.languages, prefersSDH: prefersSDH,
            preserving: nil, isCurrent: { true }, download: { candidate in
                guard case .server(let entry) = candidate else { throw SubtitleError.noSubtitlesFound }
                return try await fixture.client.fetchSubtitleCatalogEntry(entry)
            }
        ) { prepared, file, key in
            defer { try? FileManager.default.removeItem(at: file) }
            let id = try engine.addPreparedExternalSubtitle(prepared, key: key)
            engine.selectSubtitleTrack(id)
        }
        #expect(engine.subtitleTracks.first?.subtitleRole == (prefersSDH ? .sdh : .main))
        engine.updateSubtitleText(at: 25)
        #expect(engine.currentSubtitleText == "YAWF S02E03 · Bonjour")
        engine.updateSubtitleText(at: 29)
        #expect(engine.currentSubtitleText == nil)
        let posts = fixture.requests.withLock { $0 }.filter { $0.httpMethod == "POST" }
        try #require(posts.count == 2)
        #expect(try json(posts[0])["languages"] as? [String] == ["fr", "en"])
        #expect(try json(posts[1]) as? [String: String] == ["fileId": expectedID, "imdbId": "tt3322110"])
    }

    @Test(arguments: [422, 401, 403, 404, 429, 502])
    @MainActor
    func automaticServerCaptionsSkipOnlyAnUnreadableFile(_ status: Int) async throws {
        let fixture = try await makeFixture(mixedAutomaticCaptions: true, firstAutomaticFileStatus: status)
        defer { fixture.session.invalidateAndCancel() }
        let scope = YAWFSubtitleSearchRequest(imdbId: "tt3322110", query: nil, season: nil, episode: nil, languages: ["fr", "en"])
        let entries = try await fixture.client.searchSubtitleCatalog(scope, forPlaybackURL: playbackURL)
        let engine = VPPlayerEngine()
        let failure: Int?
        do {
            try await ExternalSubtitleDownloadTransaction.validateAndCommitFirstAutomatic(
                entries.map(PlayerSubtitleCatalogCandidate.server), languages: scope.languages,
                preserving: nil, isCurrent: { true }, download: { candidate in
                    guard case .server(let entry) = candidate else { throw SubtitleError.noSubtitlesFound }
                    return try await fixture.client.fetchSubtitleCatalogEntry(entry)
                }
            ) { prepared, file, key in
                defer { try? FileManager.default.removeItem(at: file) }
                let id = try engine.addPreparedExternalSubtitle(prepared, key: key)
                engine.selectSubtitleTrack(id)
            }
            failure = nil
        } catch YAWFStreamError.server(let code, _) {
            failure = code
        }
        #expect(failure == (status == 422 ? nil : status))
        let fetches = fixture.requests.withLock { $0 }.filter { $0.url?.path == "/root/api/subtitles/fetch" }
        let fileIDs = try fetches.map { try json($0)["fileId"] as? String }
        #expect(fileIDs == (status == 422 ? ["23", "24"] : ["23"]))
        #expect(try fetches.allSatisfy { try json($0)["imdbId"] as? String == "tt3322110" })
        engine.updateSubtitleText(at: 25)
        #expect(engine.currentSubtitleText == (status == 422 ? "YAWF S02E03 · Bonjour" : nil))
        engine.updateSubtitleText(at: 29)
        #expect(engine.currentSubtitleText == nil)
    }

    @Test @MainActor
    func automaticServerCaptionsPreferTheMatchingReleaseWithoutSendingTheFilename() async throws {
        let fixture = try await makeFixture(automaticReleaseNames: true)
        defer { fixture.session.invalidateAndCancel() }
        let scope = YAWFSubtitleSearchRequest(imdbId: "tt3322110", query: nil, season: nil, episode: nil, languages: ["fr"])
        let entries = try await fixture.client.searchSubtitleCatalog(scope, forPlaybackURL: playbackURL)
        #expect(entries.map(\.id) == ["yawf.96", "yawf.97"])
        let engine = VPPlayerEngine()
        try await ExternalSubtitleDownloadTransaction.validateAndCommitFirstAutomatic(entries.map(PlayerSubtitleCatalogCandidate.server),
            languages: ["fr"], videoFileName: "Night.Shift.S02E03.1080p.WEB-DL.H264-Example.mp4",
            preserving: nil, isCurrent: { true }, download: { candidate in
                guard case .server(let entry) = candidate else { throw SubtitleError.noSubtitlesFound }
                return try await fixture.client.fetchSubtitleCatalogEntry(entry)
            }
        ) { prepared, file, key in
            defer { try? FileManager.default.removeItem(at: file) }
            let track = try engine.addPreparedExternalSubtitle(prepared, key: key)
            engine.selectSubtitleTrack(track)
        }
        engine.updateSubtitleText(at: 42)
        #expect(engine.currentSubtitleText == "Attendez le signal.")
        let posts = fixture.requests.withLock { $0 }.filter { $0.httpMethod == "POST" }
        try #require(posts.count == 2)
        #expect(Set(try json(posts[0]).keys) == ["imdbId", "languages"])
        #expect(try json(posts[1]) as? [String: String] == ["fileId": "97", "imdbId": "tt3322110"])
    }

    @Test
    func verifiedMovieIDIsForwardedOnBothRequestsWithoutSendingAReleaseName() async throws {
        let fixture = try await makeFixture()
        defer { fixture.session.invalidateAndCancel() }
        let lookup = try #require(SubtitleCatalogLookup.resolve(imdbID: "tt1100110", tmdbID: 17, mediaTitle: "Movie",
            fallbackQuery: "HD release", episodeID: nil, catalogCoordinate: nil, requiresEpisode: false))
        let scope = try #require(lookup.yawfSearchRequest(title: "Movie", languages: ["en"]))
        let results = try await fixture.client.searchSubtitleCatalog(scope, forPlaybackURL: playbackURL)
        _ = try await fixture.client.fetchSubtitleCatalogEntry(try #require(results.first))
        let posts = fixture.requests.withLock { $0 }.filter { $0.httpMethod == "POST" }
        let search = try json(posts[0])
        let fetch = try json(posts[1])
        #expect(Set(search.keys) == ["imdbId", "languages"])
        #expect(search["imdbId"] as? String == "tt1100110")
        #expect(fetch as? [String: String] == ["fileId": "23", "imdbId": "tt1100110"])
    }

    @Test(arguments: ["server", "account", "signout"])
    func savedSearchResultCannotBeFetchedAfterConnectionChanges(_ change: String) async throws {
        let fixture = try await makeFixture()
        defer { fixture.session.invalidateAndCancel() }
        let results = try await fixture.client.searchSubtitleCatalog(
            YAWFSubtitleSearchRequest(imdbId: "tt1100110", query: nil, season: nil, episode: nil, languages: ["en"]),
            forPlaybackURL: playbackURL)
        let entry = try #require(results.first)
        switch change {
        case "server": try await fixture.settings.setString(key: SettingsKeys.yawfStreamBaseURL, value: "https://other.example.com")
        case "account": try await fixture.settings.setString(key: SettingsKeys.yawfStreamUsername, value: "other viewer")
        default: await fixture.client.clearSession()
        }
        await #expect(throws: YAWFStreamError.subtitleCatalogChanged) { try await fixture.client.fetchSubtitleCatalogEntry(entry) }
        #expect(fixture.requests.withLock { $0.count } == 2)
    }

    @Test(arguments: [401, 403, 429])
    func providerFailureIsNotAutomaticallyRepeatedAndDoesNotEchoTheServerBody(_ status: Int) async throws {
        let fixture = try await makeFixture(fetchStatus: status)
        defer { fixture.session.invalidateAndCancel() }
        let results = try await fixture.client.searchSubtitleCatalog(
            YAWFSubtitleSearchRequest(imdbId: "tt1100110", query: nil, season: nil, episode: nil, languages: ["en"]),
            forPlaybackURL: playbackURL)
        let entry = try #require(results.first)
        do {
            _ = try await fixture.client.fetchSubtitleCatalogEntry(entry)
            Issue.record("Rejected response was loaded.")
        } catch {
            let message = YAWFSubtitleCatalogPolicy.errorMessage(error)
            #expect(!message.contains("private fixture reply"))
            switch status {
            case 401: #expect(message.contains("expired"))
            case 403: #expect(message.contains("restricted"))
            default: #expect(message.contains("Too many"))
            }
        }
        #expect(fixture.requests.withLock { $0.count } == 3)
    }

    @Test
    func transportAuthorityAndSpecialsNeverSilentlyBroadenTheSearch() throws {
        var stream = Fixtures.stream()
        #expect(SubtitleCatalogProvider(stream: stream) == .openSubtitles)
        stream.isTrustedConfiguredServerURL = true
        #expect(SubtitleCatalogProvider(stream: stream) == .yawfStream)
        let lookup = try #require(SubtitleCatalogLookup.resolve(imdbID: "tt1100110", tmdbID: nil, mediaTitle: "Night Shift",
            fallbackQuery: "", episodeID: "series-tmdb-9-s0e2", catalogCoordinate: nil, requiresEpisode: true))
        #expect(lookup.yawfSearchRequest(title: "Night Shift", languages: ["en"]) == nil)
        let exact = try #require(SubtitleCatalogLookup.resolve(imdbID: "tt1100110", tmdbID: nil, mediaTitle: "Night Shift",
            fallbackQuery: "", episodeID: "episode-omdb-tt3322110",
            catalogCoordinate: EpisodePlaybackCoordinate(season: 0, episode: 2), requiresEpisode: true))
        #expect(exact.yawfSearchRequest(title: "Night Shift", languages: ["en"])
            == YAWFSubtitleSearchRequest(imdbId: "tt3322110", query: nil, season: nil, episode: nil, languages: ["en"]))
    }

    @Test(arguments: ["https://other.example.com/root", "https://stream.example.com/other"])
    func catalogSearchIsRejectedBeforeSignInIfTheStreamCameFromADifferentServer(_ root: String) async throws {
        let fixture = try await makeFixture()
        defer { fixture.session.invalidateAndCancel() }
        let scope = YAWFSubtitleSearchRequest(imdbId: "tt1100110", query: nil, season: nil, episode: nil, languages: ["en"])
        let differentServer = try #require(URL(string: root + "/api/external-stream/fixture/session-capability"))
        await #expect(throws: YAWFStreamError.subtitleCatalogChanged) {
            try await fixture.client.searchSubtitleCatalog(scope, forPlaybackURL: differentServer)
        }
        #expect(fixture.requests.withLock { $0.isEmpty })
    }

    private func makeFixture(fetchStatus: Int = 200, mixedSavedCaptions: Bool = false,
                             mixedAutomaticCaptions: Bool = false, firstAutomaticFileStatus: Int? = nil,
                             automaticReleaseNames: Bool = false, explicitLanguageCode: String? = nil,
                             requiredCorrectedTitle: String? = nil, sameNamedCopies: Bool = false) async throws -> Fixture {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        try await settings.setBool(key: SettingsKeys.yawfStreamEnabled, value: true)
        try await settings.setString(key: SettingsKeys.yawfStreamBaseURL, value: "https://stream.example.com/root")
        let requests = OSAllocatedUnfairLock(initialState: [URLRequest]())
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            var captured = request
            if requiredCorrectedTitle != nil, url.path == "/root/api/subtitles/search" {
                // URLProtocol can deliver a one-shot body stream. Both
                // the fixture server and assertions inspect the same bytes.
                let bytes = try requestBody(request)
                captured.httpBodyStream = nil
                captured.httpBody = bytes
            }
            requests.withLock { $0.append(captured) }
            let text: String
            var status = 200
            var headers: [String: String] = [:]
            switch url.path {
            case "/root/api/bootstrap":
                text = #"{"session":{},"csrfToken":"fixture-csrf"}"#
                headers = ["Set-Cookie": "yawf_session=fixture-session; Path=/; HttpOnly; Secure"]
            case "/root/api/subtitles/search":
                if let requiredCorrectedTitle {
                    let body = try json(captured)
                    text = body["query"] as? String == requiredCorrectedTitle
                        && body["season"] as? Int == 2 && body["episode"] as? Int == 3
                        && body["languages"] as? [String] == ["vi"]
                        ? #"{"results":[{"fileId":"91","language":"vi","release":"S02E03.vi.srt"}]}"#
                        : #"{"results":[]}"#
                } else if sameNamedCopies {
                    text = #"{"results":[{"fileId":"23","language":"fr","release":"S02E03.fr.srt"},{"fileId":"alternate-cut","language":"fr","release":"S02E03.fr.srt"}]}"#
                } else if let explicitLanguageCode {
                    text = #"{"results":[{"fileId":"91","language":"\#(explicitLanguageCode)","release":"S02E03.srt"}]}"#
                } else if automaticReleaseNames {
                    text = #"{"results":[{"fileId":"96","language":"fr","release":"Night.Shift.S02E03.1080p.WEB-DL.H264-Elsewhere","downloadCount":9500},{"fileId":"97","language":"fr","release":"Night.Shift.S02E03.1080p.WEB-DL.H264-Example.fr.srt","downloadCount":2}]}"#
                } else if mixedAutomaticCaptions {
                    text = #"{"results":[{"fileId":"31","language":"en","release":"S02E03.en.srt"},{"fileId":"25","language":"fr","release":"S02E03.fr.forced.srt"},{"fileId":"23","language":"fr","release":"S02E03.fr.srt","hearingImpaired":false},{"fileId":"24","language":"fr","release":"S02E03.fr.srt","hearingImpaired":true}]}"#
                } else {
                    text = mixedSavedCaptions
                        ? #"{"results":[{"fileId":"31","language":"en","release":"S02E03.srt"},{"fileId":"32","language":"zh-cn","release":"S02E03.srt"},{"fileId":"23","language":"zh-tw","release":"S02E03.srt"}]}"#
                        : #"{"results":[{"fileId":"23","language":"fr","release":"S02E03.srt"},{"fileId":"23","language":"fr","release":"duplicate"},{"fileId":"../untrusted","language":"fr","release":"bad"}]}"#
                }
            case "/root/api/subtitles/fetch":
                if automaticReleaseNames {
                    let matched = try json(request)["fileId"] as? String == "97"
                    let start = matched ? "40" : "56", end = matched ? "45" : "59"
                    text = #"{"vtt":"WEBVTT\n\n00:00:\#(start).000 --> 00:00:\#(end).000\nAttendez le signal.\n"}"#
                } else {
                    if let firstAutomaticFileStatus {
                        status = try json(request)["fileId"] as? String == "23" ? firstAutomaticFileStatus : 200
                    } else {
                        status = fetchStatus
                    }
                    let cue = explicitLanguageCode == "vi" || requiredCorrectedTitle != nil ? "Tiếng Việt"
                        : mixedSavedCaptions ? "繁體字幕" : "Bonjour"
                    text = status == 200 ? #"{"vtt":"WEBVTT\n\n00:00:24.000 --> 00:00:29.000\nYAWF S02E03 · \#(cue)\n"}"#
                        : #"{"message":"private fixture reply"}"#
                }
            default: throw URLError(.unsupportedURL)
            }
            return (HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!,
                    Data(text.utf8))
        }
        return Fixture(client: YAWFStreamClient(settingsManager: settings, session: session),
                       settings: settings, session: session, requests: requests)
    }

    private func json(_ request: URLRequest) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: requestBody(request)) as? [String: Any])
    }

    private func requestBody(_ request: URLRequest) throws -> Data {
        if let body = request.httpBody { return body }
        let stream = try #require(request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var bytes = Data()
        var buffer = [UInt8](repeating: 0, count: 1_024)
        while stream.hasBytesAvailable {
            let length = stream.read(&buffer, maxLength: buffer.count)
            guard length > 0 else { break }
            bytes.append(contentsOf: buffer.prefix(length))
        }
        return bytes
    }

    private struct Fixture {
        let client: YAWFStreamClient
        let settings: SettingsManager
        let session: URLSession
        let requests: OSAllocatedUnfairLock<[URLRequest]>
    }
}
