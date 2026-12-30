import Foundation
import os
import Testing
#if canImport(UIKit)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@Suite(.serialized)
struct SubtitleCatalogLookupTests {
    @Test(arguments: ["vi", "pt-br", "pt-pt", "zh-cn", "zh-tw"])
    func explicitLanguageVariantsReachTheExactEpisodeSearch(code: String) async throws {
        let choice = try #require(SubtitleCatalogLanguage(rawValue: code))
        let lookup = try #require(SubtitleCatalogLookup.resolve(imdbID: "tt1234567", tmdbID: nil,
            mediaTitle: "Night Shift", fallbackQuery: "", episodeID: "s2e3", catalogCoordinate: nil, requiresEpisode: true))
        let fixture = fixtureService(path: "language-variant-qa")
        defer { fixture.session.invalidateAndCancel() }
        let results = try await lookup.search(using: fixture.client, languages: choice.codes(preferred: ["en"]))
        #expect(results.map(\.language) == [code])
        let requests = SubtitleCatalogFixtureProtocol.requests.withLock { $0 }
        #expect(requests.count == 1)
        #expect(requests.first?.query == ["parent_imdb_id": "1234567", "season_number": "2",
                                         "episode_number": "3", "languages": code])
    }

    @Test func preferredPortugueseRegionsKeepTheirDifferentCatalogCodes() {
        #expect(PlayerSubtitlePolicy.automaticCatalogLanguages(savedTrack: nil, configuredLanguageSetting: "pt-PT, pt-BR",
            systemPreferredLanguages: ["en"], closedCaptioningEnabled: false) == ["pt-pt", "pt-br"])
        #expect(SubtitleCatalogLanguage.preferred.codes(preferred: ["pt-br", "en"]) == ["pt-br", "en"])
    }

    @Test @MainActor
    func downloadedEpisodeSearchAndAutomaticSelectionUseTheSameExactScope() async throws {
        let task = DownloadTask(id: "download", mediaId: "series-omdb-tt1234567", episodeId: "opaque-episode",
            fileName: "clip.mp4", status: .completed, destinationPath: "/fixture/clip.mp4",
            mediaTitle: "Night Shift", mediaType: "series", seasonNumber: 2, episodeNumber: 3)
        let request = try #require(DownloadPlaybackPolicy.sessionRequest(for: task))
        #expect(request.stream.recoveryContext == nil)
        let query = try #require(SubtitleCatalogLookup.resolve(imdbID: request.imdbId, tmdbID: nil,
            mediaTitle: request.mediaTitle, fallbackQuery: "clip", episodeID: request.episodeId,
            catalogCoordinate: request.episodeDetails?.matching(request.episodeId)?.playbackCoordinate,
            requiresEpisode: true))
        #expect(query.scopeLabel(title: request.mediaTitle) == "Night Shift · Season 2, Episode 3")
        let service = fixtureService()
        defer { service.session.invalidateAndCancel() }
        let found = try await query.search(using: service.client, languages: SubtitleCatalogLanguage.french.codes(preferred: ["en"]))
        #expect(found.map(\.fileId) == [23])
        let downloaded = try await query.downloadFirstMatch(using: service.client,
                                                            languages: SubtitleCatalogLanguage.preferred.codes(preferred: ["en", "fr"]))
        defer { if let file = downloaded.downloadURL { try? FileManager.default.removeItem(at: file) } }
        let prepared = try await PreparedExternalSubtitle.loadAsync(downloaded)
        let engine = VPPlayerEngine()
        engine.installPreparedExternalSubtitle(prepared)
        engine.updateSubtitleText(at: 42.0)
        #expect(engine.currentSubtitleText == "S02E03 · Bonjour")
        engine.updateSubtitleText(at: 46.0)
        #expect(engine.currentSubtitleText == nil)
        let paths = SubtitleCatalogFixtureProtocol.requests.withLock { $0 }
        let searches = paths.filter { $0.path.hasSuffix("/subtitles") }
        #expect(searches.count == 2)
        #expect(searches.map { $0.query["languages"] } == ["fr", "en,fr"])
        #expect(searches.allSatisfy {
            $0.query["parent_imdb_id"] == "1234567" && $0.query["imdb_id"] == nil && $0.query["query"] == nil
                && $0.query["season_number"] == "2" && $0.query["episode_number"] == "3"
        })
        #expect(paths.contains { $0.path.hasSuffix("/captions/s2e3.srt") && !$0.hasAPIKey })
    }

    @Test @MainActor
    func automaticCaptionsPreferTheMatchingReleaseOverAMorePopularCut() async throws {
        let lookup = try #require(SubtitleCatalogLookup.resolve(imdbID: "tt1234567", tmdbID: nil,
            mediaTitle: "Night Shift", fallbackQuery: "", episodeID: "s2e3", catalogCoordinate: nil, requiresEpisode: true))
        let service = fixtureService(path: "release-caption-qa")
        defer { service.session.invalidateAndCancel() }
        let found = try await lookup.search(using: service.client, languages: ["fr"])
        #expect(found.map(\.fileId) == [96, 97])
        var chosen: [Int] = []
        let engine = VPPlayerEngine()
        try await ExternalSubtitleDownloadTransaction.validateAndCommitFirstAutomatic(found.map(PlayerSubtitleCatalogCandidate.direct),
            languages: ["fr"], videoFileName: "Night.Shift.S02E03.1080p.WEB-DL.H264-Example.mkv",
            preserving: nil, isCurrent: { true }, download: { candidate in
                let id = try #require(candidate.subtitle.fileId)
                chosen.append(id)
                return try await service.client.downloadSubtitle(fileId: id, language: candidate.subtitle.language)
            }
        ) { prepared, file, key in
            defer { try? FileManager.default.removeItem(at: file) }
            let track = try engine.addPreparedExternalSubtitle(prepared, key: key)
            engine.selectSubtitleTrack(track)
        }
        #expect(chosen == [97])
        #expect(found.last?.releaseName == "Night.Shift.S02E03.1080p.WEB-DL.H264-Example")
        engine.updateSubtitleText(at: 42)
        #expect(engine.currentSubtitleText == "Attendez le signal.")
        engine.updateSubtitleText(at: 45)
        #expect(engine.currentSubtitleText == nil)
        let calls = SubtitleCatalogFixtureProtocol.requests.withLock { $0 }
        #expect(calls.map(\.path) == ["/release-caption-qa/subtitles", "/release-caption-qa/download", "/captions/matched-release.fr.srt"])
        #expect(calls.first?.query == ["parent_imdb_id": "1234567", "season_number": "2", "episode_number": "3", "languages": "fr"])
        try captureCaptionIfRequested(engine, name: "release-caption-gap")
        engine.updateSubtitleText(at: 42)
        try captureCaptionIfRequested(engine, name: "release-caption-active")
    }

    @Test func malformedSubtitleRowsDoNotEraseReadableResults() async throws {
        let lookup = try #require(SubtitleCatalogLookup.resolve(imdbID: "tt1234567", tmdbID: nil,
            mediaTitle: "Night Shift", fallbackQuery: "", episodeID: "s2e3", catalogCoordinate: nil, requiresEpisode: true))
        let fixture = fixtureService(path: "partially-malformed-caption-qa")
        defer { fixture.session.invalidateAndCancel() }
        let results = try await lookup.search(using: fixture.client, languages: ["fr"])
        #expect(results.map(\.fileId) == [209, 210])
        #expect(results.first?.rating == nil && results.first?.downloadCount == nil)
        #expect(results.first?.isHearingImpaired == true && results.last?.isHearingImpaired == false)
        let calls = SubtitleCatalogFixtureProtocol.requests.withLock { $0 }
        #expect(calls.count == 1 && calls.first?.query["episode_number"] == "3")

        let unreadable = fixtureService(path: "unreadable-caption-qa")
        defer { unreadable.session.invalidateAndCancel() }
        await #expect(throws: SubtitleError.decodingFailed) {
            _ = try await lookup.search(using: unreadable.client, languages: ["fr"])
        }
    }

    @Test @MainActor
    func manualCaptionSearchFindsTheMatchingReleaseBeforeApplyingTheVisibleLimit() async throws {
        let fileName = "Night.Shift.S02E03.1080p.WEB-DL.H264-Example.mkv"
        let lookup = try #require(SubtitleCatalogLookup.resolve(imdbID: "tt1234567", tmdbID: nil,
            mediaTitle: "Night Shift", fallbackQuery: "", episodeID: "s2e3", catalogCoordinate: nil, requiresEpisode: true))
        let fixture = fixtureService(path: "long-manual-caption-qa")
        defer { fixture.session.invalidateAndCancel() }
        let providerRows = try await lookup.search(using: fixture.client, languages: ["fr"])
        #expect(providerRows.count == 36 && providerRows.last?.fileId == 145)
        #if PRIOR_SUBTITLE_CATALOG
        let rows = PlayerSubtitleServicePolicy.supportedCatalogCandidates(providerRows)
        #else
        let rows = PlayerSubtitleServicePolicy.supportedCatalogCandidates(providerRows, videoFileName: fileName)
        #endif
        #expect(rows.count == 30)
        let first = try #require(rows.first)
        #if canImport(UIKit)
        if let directory = ProcessInfo.processInfo.environment["VPSTUDIO_MANUAL_SUBTITLE_ROW_OUTPUT"] {
            let matcher = try #require(SubtitleReleaseNameMatch(videoFileName: fileName))
            for (name, size, width) in [("standard", DynamicTypeSize.large, CGFloat(520)), ("largest", .accessibility5, CGFloat(360))] {
                let content = PlayerSubtitleCatalogResultRow(subtitle: first, isLoaded: false, matchesVideoReleaseName: matcher.matches(first))
                    .frame(width: width).padding(20)
                    .background(Color(red: 0.06, green: 0.07, blue: 0.11))
                    .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size)
                let renderer = ImageRenderer(content: content)
                renderer.scale = 2
                let image = try #require(renderer.uiImage)
                let destination = URL(fileURLWithPath: directory).appendingPathComponent("first-\(name).png")
                try #require(image.pngData()).write(to: destination)
            }
        }
        #endif
        #expect(Array(rows.prefix(3).compactMap(\.fileId)) == [145, 100, 101])
        guard first.fileId == 145 else { return }
        let engine = VPPlayerEngine()
        let content = try await fixture.client.downloadSubtitle(fileId: 145, language: first.language)
        let file = try PlayerExternalSubtitleWriter.write(content: content, source: first)
        defer { try? FileManager.default.removeItem(at: file) }
        var sourced = first
        sourced.url = file.absoluteString
        let prepared = try await PreparedExternalSubtitle.loadAsync(sourced)
        engine.installPreparedExternalSubtitle(prepared)
        engine.updateSubtitleText(at: 42)
        #expect(engine.currentSubtitleText == "Le bon montage.")
        engine.updateSubtitleText(at: 45)
        #expect(engine.currentSubtitleText == nil)
        #expect(SubtitleCatalogFixtureProtocol.requests.withLock { $0.map(\.path) } == [
            "/long-manual-caption-qa/subtitles", "/long-manual-caption-qa/download", "/captions/matching-manual.fr.srt"
        ])
    }

    @Test(arguments: [404, 410, 403, 503, 0])
    @MainActor
    func automaticEpisodeCaptionsSkipOnlyARetiredCDNFile(_ status: Int) async throws {
        let lookup = try #require(SubtitleCatalogLookup.resolve(imdbID: "tt1234567", tmdbID: nil,
            mediaTitle: "Night Shift", fallbackQuery: "", episodeID: "s2e3", catalogCoordinate: nil, requiresEpisode: true))
        let service = fixtureService(path: "retired-caption-\(status)-qa")
        defer { service.session.invalidateAndCancel() }
        let found = try await lookup.search(using: service.client, languages: ["fr"])
        #expect(found.map(\.fileId) == [91, 92])
        let engine = VPPlayerEngine()
        var attempts: [Int] = []
        let recovered = status == 404 || status == 410
        let failure: SubtitleError?
        do {
            try await ExternalSubtitleDownloadTransaction.validateAndCommitFirstAutomatic(found.map(PlayerSubtitleCatalogCandidate.direct),
                languages: ["fr"], preserving: nil, isCurrent: { true }, download: { candidate in
                    let fileID = try #require(candidate.subtitle.fileId)
                    attempts.append(fileID)
                    return try await service.client.downloadSubtitle(fileId: fileID, language: candidate.subtitle.language)
                }
            ) { prepared, file, key in
                defer { try? FileManager.default.removeItem(at: file) }
                let schedule = try NativeLoadedTextTrack(cues: prepared.timeline.cues, duration: 60, offset: 0)
                let sample = try #require(schedule.samples.first { !$0.text.isEmpty })
                #expect(sample.text == "Fermez la porte." && sample.start == 2_400_000 && sample.end == 2_760_000)
                let selected = try engine.addPreparedExternalSubtitle(prepared, key: key)
                engine.selectSubtitleTrack(selected)
            }
            failure = nil
        } catch let error as SubtitleError {
            failure = error
        }
        #expect(failure == (recovered ? nil : .httpError(status == 0 ? 404 : status)))
        #expect(attempts == (recovered ? [91, 92] : [91]))
        engine.updateSubtitleText(at: 42)
        #expect(engine.currentSubtitleText == (recovered ? "Fermez la porte." : nil))
        try captureCaptionIfRequested(engine, name: "cdn-\(status)-active")
        engine.updateSubtitleText(at: 46)
        #expect(engine.currentSubtitleText == nil)
        try captureCaptionIfRequested(engine, name: "cdn-\(status)-gap")
        engine.updateSubtitleText(at: 42)
        #expect(engine.currentSubtitleText == (recovered ? "Fermez la porte." : nil))
        try captureCaptionIfRequested(engine, name: "cdn-\(status)-backward")
        let calls = SubtitleCatalogFixtureProtocol.requests.withLock { $0 }
        let route = "/retired-caption-\(status)-qa"
        var paths = [route + "/subtitles", route + "/download"]
        if status != 0 { paths.append("/captions/retired-\(status).srt") }
        if recovered { paths += [route + "/download", "/captions/recovered.fr.srt"] }
        #expect(calls.map(\.path) == paths)
        #expect(calls.first?.query == ["parent_imdb_id": "1234567", "season_number": "2", "episode_number": "3", "languages": "fr"])
        #expect(calls.filter { $0.path.hasPrefix("/captions/") }.allSatisfy { !$0.hasAPIKey })
    }

    @MainActor
    private func captureCaptionIfRequested(_ engine: VPPlayerEngine, name: String) throws {
        #if canImport(UIKit)
        guard let output = ProcessInfo.processInfo.environment["VPSTUDIO_RESUME_GEOMETRY_OUTPUT"] else { return }
        let view = ZStack {
            Color(red: 0.20, green: 0.31, blue: 0.41)
            if let content = engine.currentSubtitleFormatting ?? .plain(engine.currentSubtitleText) {
                NativeWindowCaptionLayer(content: content, fontSize: 30, appearance: .default,
                    topInset: 20, bottomInset: 35, videoAspectRatio: 16.0 / 9)
            }
        }.frame(width: 620, height: 348.75)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        try #require(renderer.uiImage?.pngData()).write(to: URL(fileURLWithPath: output).appendingPathComponent(name + ".png"))
        #endif
    }

    @Test
    @MainActor
    func aSavedFrenchSubtitleWinsOverAnEnglishDefaultAndAnotherFrenchRelease() async throws {
        // A legacy catalog choice contained only the base code.
        let saved = try #require(PlayerTitlePreferences.decode(
            #"{"subtitle":{"name":"Night.Shift.S02E03.French.srt","language":"fr"}}"#).subtitle)
        let lookup = try #require(SubtitleCatalogLookup.resolve(imdbID: "tt1234567", tmdbID: nil, mediaTitle: "Night Shift",
            fallbackQuery: "clip", episodeID: "s2e3", catalogCoordinate: nil, requiresEpisode: true))
        let service = fixtureService(path: "saved-caption-qa")
        defer { service.session.invalidateAndCancel() }
        let preflight = PlayerViewStatePolicy.autoSubtitlePreflight(requestedStreamID: "clip", currentStreamID: "clip",
            autoSearchEnabled: true, rawAPIKey: "fixture-only", configuredLanguageSetting: "en",
            systemPreferredLanguages: ["en-US"], closedCaptioningEnabled: true, streamFileName: lookup.preflightSeed,
            savedTrack: saved)
        guard case .download(let request) = preflight else {
            Issue.record("Missing saved-caption request")
            return
        }
        #expect(request.languages == ["fr"])
        let downloaded = try await lookup.downloadSavedMatch(using: service.client, savedTrack: saved, isCurrent: { true })
        defer { if let file = downloaded.downloadURL { try? FileManager.default.removeItem(at: file) } }
        #expect(downloaded.fileName == saved.name)
        let prepared = try await PreparedExternalSubtitle.loadAsync(downloaded)
        let engine = VPPlayerEngine()
        engine.installPreparedExternalSubtitle(prepared)
        engine.updateSubtitleText(at: 42)
        #expect(engine.currentSubtitleText == "S02E03 · Texte enregistré")
        engine.updateSubtitleText(at: 46)
        #expect(engine.currentSubtitleText == nil)
        let calls = SubtitleCatalogFixtureProtocol.requests.withLock { $0 }
        #expect(calls.map(\.path) == ["/saved-caption-qa/subtitles", "/saved-caption-qa/download", "/captions/saved.srt"])
        #expect(calls.first?.query == ["parent_imdb_id": "1234567", "season_number": "2", "episode_number": "3", "languages": "fr"])
    }

    @Test @MainActor
    func savedBrazilianChoiceQueriesItsCatalogCodeAndDownloadsOnlyTheMatchingRelease() async throws {
        let lookup = try #require(SubtitleCatalogLookup.resolve(imdbID: "tt1234567", tmdbID: nil, mediaTitle: "Night Shift",
            fallbackQuery: "", episodeID: "s2e3", catalogCoordinate: nil, requiresEpisode: true))
        let service = fixtureService(path: "variant-caption-qa")
        defer { service.session.invalidateAndCancel() }
        let saved = PlayerTitlePreferences(subtitle: .init(name: "Dialogue.srt", language: "pt-BR"))
        let choice = try #require(PlayerTitlePreferences.decode(saved.encoded).subtitle)
        let downloaded = try await lookup.downloadSavedMatch(using: service.client, savedTrack: choice, isCurrent: { true })
        defer { if let file = downloaded.downloadURL { try? FileManager.default.removeItem(at: file) } }
        #expect(downloaded.fileId == 44 && downloaded.language == "pt-br")
        let prepared = try await PreparedExternalSubtitle.loadAsync(downloaded)
        let engine = VPPlayerEngine()
        engine.installPreparedExternalSubtitle(prepared)
        engine.updateSubtitleText(at: 42)
        #expect(engine.currentSubtitleText == "S02E03 · São Paulo")
        engine.updateSubtitleText(at: 46)
        #expect(engine.currentSubtitleText == nil)
        let calls = SubtitleCatalogFixtureProtocol.requests.withLock { $0 }
        #expect(calls.map(\.path) == ["/variant-caption-qa/subtitles", "/variant-caption-qa/download", "/captions/brazil.srt"])
        #expect(calls.first?.query == ["parent_imdb_id": "1234567", "season_number": "2", "episode_number": "3", "languages": "pt-br"])
    }

    @Test(arguments: [true, false]) @MainActor
    func reopensTheChosenCopyWithoutGuessingAfterWithdrawal(_ stillListed: Bool) async throws {
        let lookup = try #require(SubtitleCatalogLookup.resolve(imdbID: "tt1234567", tmdbID: nil, mediaTitle: "Night Shift",
            fallbackQuery: "", episodeID: "s2e3", catalogCoordinate: nil, requiresEpisode: true))
        let service = fixtureService(path: "twins-qa")
        defer { service.session.invalidateAndCancel() }
        let candidates = try await lookup.search(using: service.client, languages: ["fr"])
        #expect(Set(candidates.map(\.fileName)) == ["S02E03.fr.srt"])
        #expect(Set(candidates.compactMap(\.fileId)) == [32, 33])
        var chosen = try #require(candidates.first { $0.fileId == 33 })
        let text = try await service.client.downloadSubtitle(fileId: 33, language: chosen.language)
        let file = try PlayerExternalSubtitleWriter.write(content: text, source: chosen)
        defer { try? FileManager.default.removeItem(at: file) }
        chosen.url = file.absoluteString
        let original = VPPlayerEngine()
        let trackID = try original.addPreparedExternalSubtitle(PreparedExternalSubtitle.load(chosen), key: .direct(chosen))
        let loaded = try #require(original.subtitleTracks.first { $0.id == trackID })
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: NoCatalogFixtureSecrets())
        let key = try #require(PlayerTitlePreferences.storageKey(mediaID: "night-shift", episodeID: "s2e3"))
        try await settings.savePlayerTitlePreferences(.init(subtitlesOff: false, subtitle: loaded.subtitlePreference), forKey: key)
        let reopened = SettingsManager(database: database, secretStore: NoCatalogFixtureSecrets())
        let saved = try #require(try await reopened.playerTitlePreferences(forKey: key).subtitle)
        #expect(saved.catalogFingerprint != nil)
        let nextKey = try #require(PlayerTitlePreferences.storageKey(mediaID: "night-shift", episodeID: "s2e4"))
        #expect(try await reopened.playerTitlePreferences(forKey: nextKey) == .empty)

        let fresh = fixtureService(path: stillListed ? "twins-qa" : "withdrawn-qa")
        defer { fresh.session.invalidateAndCancel() }
        if stillListed {
            let restored = try await lookup.downloadSavedMatch(using: fresh.client, savedTrack: saved, isCurrent: { true })
            defer { if let url = restored.downloadURL { try? FileManager.default.removeItem(at: url) } }
            #expect(restored.fileId == 33)
            let caption = try PreparedExternalSubtitle.load(restored)
            let reopenedEngine = VPPlayerEngine()
            reopenedEngine.installPreparedExternalSubtitle(caption)
            reopenedEngine.updateSubtitleText(at: 42)
            #expect(reopenedEngine.currentSubtitleText == "S02E03 · Texte enregistré")
            try captureCaptionIfRequested(reopenedEngine, name: "chosen-twin-active")
            reopenedEngine.updateSubtitleText(at: 46)
            #expect(reopenedEngine.currentSubtitleText == nil)
            try captureCaptionIfRequested(reopenedEngine, name: "chosen-twin-gap")
            #expect(SubtitleCatalogFixtureProtocol.requests.withLock { $0.map(\.path) }
                == ["/twins-qa/subtitles", "/twins-qa/download", "/captions/saved.srt"])
        } else {
            await #expect(throws: SubtitleError.noSubtitlesFound) {
                try await lookup.downloadSavedMatch(using: fresh.client, savedTrack: saved, isCurrent: { true })
            }
            #expect(SubtitleCatalogFixtureProtocol.requests.withLock { $0.map(\.path) } == ["/withdrawn-qa/subtitles"])
        }
    }

    @Test(arguments: [false, true])
    @MainActor
    func catalogRoleRestoresTheCorrectFileEvenWithIdenticalNames(_ accessibility: Bool) async throws {
        let lookup = try #require(SubtitleCatalogLookup.resolve(imdbID: "tt1234567", tmdbID: nil, mediaTitle: "Night Shift",
            fallbackQuery: "", episodeID: "s2e3", catalogCoordinate: nil, requiresEpisode: true))
        let service = fixtureService(path: "role-caption-qa")
        defer { service.session.invalidateAndCancel() }
        let expectedRole: PlayerTitlePreferences.Track.Role = accessibility ? .sdh : .main
        let expectedCue = accessibility ? "[Distant alarm] Turn back." : "Turn back."
        let fileID = accessibility ? 62 : 61
        let results = try await lookup.search(using: service.client, languages: ["en"])
        #expect(Set(results.map(\.fileName)) == ["Night.Shift.S02E03.en.srt"])
        var chosen = try #require(results.first { $0.fileId == fileID })
        let content = try await service.client.downloadSubtitle(fileId: fileID, language: chosen.language)
        let file = try PlayerExternalSubtitleWriter.write(content: content, source: chosen)
        defer { try? FileManager.default.removeItem(at: file) }
        chosen.url = file.absoluteString
        let original = VPPlayerEngine()
        let owner = UUID()
        original.resetSessionState(loadedSubtitleOwner: owner)
        try await ExternalSubtitleDownloadTransaction.validateAndCommit(chosen, preserving: nil, isCurrent: { true }) { prepared, _ in
            let key = try #require(ExternalSubtitleCatalogKey.direct(chosen))
            let id = try original.addPreparedExternalSubtitle(prepared, key: key)
            original.selectSubtitleTrack(id)
        }
        original.resetSessionState(loadedSubtitleOwner: owner)
        original.updateSubtitleText(at: 42)
        #expect(original.currentSubtitleText == expectedCue)
        let loaded = try #require(original.subtitleTracks.first { $0.id == original.selectedSubtitleTrack })
        #expect(loaded.subtitleRole == expectedRole)

        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: NoCatalogFixtureSecrets())
        let key = try #require(PlayerTitlePreferences.storageKey(mediaID: "test-night-shift", episodeID: "s2e3"))
        try await settings.savePlayerTitlePreferences(.init(subtitlesOff: false, subtitle: loaded.subtitlePreference), forKey: key)
        let reopened = SettingsManager(database: database, secretStore: NoCatalogFixtureSecrets())
        let restored = try #require(try await reopened.playerTitlePreferences(forKey: key).subtitle)
        #expect(restored.declaredRole == expectedRole)
        SubtitleCatalogFixtureProtocol.requests.withLock { $0.removeAll() }
        let downloaded = try await lookup.downloadSavedMatch(using: service.client, savedTrack: restored, isCurrent: { true })
        defer { if let file = downloaded.downloadURL { try? FileManager.default.removeItem(at: file) } }
        #expect(downloaded.fileId == fileID)
        let prepared = try await PreparedExternalSubtitle.loadAsync(downloaded)
        let engine = VPPlayerEngine()
        engine.installPreparedExternalSubtitle(prepared)
        #expect(engine.subtitleTracks.first?.subtitleRole == expectedRole)
        engine.updateSubtitleText(at: 42)
        #expect(engine.currentSubtitleText == expectedCue)
        engine.updateSubtitleText(at: 47)
        #expect(engine.currentSubtitleText == nil)
        let calls = SubtitleCatalogFixtureProtocol.requests.withLock { $0 }
        let body = accessibility ? "/captions/role-sdh.srt" : "/captions/role-dialogue.srt"
        #expect(calls.map(\.path) == ["/role-caption-qa/subtitles", "/role-caption-qa/download", body])
        #expect(calls.first?.query == ["parent_imdb_id": "1234567", "season_number": "2", "episode_number": "3", "languages": "en"])
    }

    private struct NoCatalogFixtureSecrets: SecretStore {
        func getSecret(for key: String) async throws -> String? {
            Issue.record("Subtitle preferences must not read secrets")
            return nil
        }
        func setSecret(_ secret: String, for key: String) async throws { Issue.record("Unexpected fixture secret write") }
        func deleteSecret(for key: String) async throws { Issue.record("Unexpected fixture secret deletion") }
        func deleteAllSecrets() async throws { Issue.record("Unexpected fixture secret deletion") }
    }

    @Test(arguments: [false, true])
    @MainActor
    func savedSubtitleDoesNotDownloadAfterAnAmbiguousSearchOrAChangedChoice(_ isObsolete: Bool) async throws {
        let lookup = try #require(SubtitleCatalogLookup.resolve(imdbID: "tt1234567", tmdbID: nil, mediaTitle: "Night Shift",
            fallbackQuery: "", episodeID: "s2e3", catalogCoordinate: nil, requiresEpisode: true))
        let service = fixtureService(path: "saved-caption-qa")
        defer { service.session.invalidateAndCancel() }
        let saved = PlayerTitlePreferences.Track(name: "Missing.French.srt", language: "fr")
        var checks = 0
        do {
            let downloaded = try await lookup.downloadSavedMatch(using: service.client, savedTrack: saved, isCurrent: {
                checks += 1
                return !isObsolete || checks == 1
            })
            if let file = downloaded.downloadURL { try? FileManager.default.removeItem(at: file) }
            Issue.record("An ambiguous or obsolete choice downloaded a subtitle.")
        } catch {
            if isObsolete { #expect(error is CancellationError) }
            else { #expect(error as? SubtitleError == .noSubtitlesFound) }
        }
        #expect(SubtitleCatalogFixtureProtocol.requests.withLock { $0.map(\.path) } == ["/saved-caption-qa/subtitles"])
    }

    @Test
    func verifiedEpisodeIMDbUsesTheEpisodeIDAloneWhileTMDBSeriesUsesTheParentID() async throws {
        let service = fixtureService()
        defer { service.session.invalidateAndCancel() }
        let imdbEpisode = try #require(SubtitleCatalogLookup.resolve(imdbID: "tt1234567", tmdbID: 12, mediaTitle: "TV Show",
            fallbackQuery: "unrelated release", episodeID: "episode-omdb-tt7654321",
            catalogCoordinate: EpisodePlaybackCoordinate(season: 2, episode: 3), requiresEpisode: true))
        _ = try await imdbEpisode.search(using: service.client, languages: ["ja"])
        let tmdbParent = try #require(SubtitleCatalogLookup.resolve(imdbID: nil, tmdbID: 12, mediaTitle: "TV Show",
            fallbackQuery: "unrelated release", episodeID: "series-tmdb-12-s2e3", catalogCoordinate: nil,
            requiresEpisode: true))
        _ = try await tmdbParent.search(using: service.client, languages: ["en"])
        let calls = SubtitleCatalogFixtureProtocol.requests.withLock { $0 }
        #expect(calls.map(\.query) == [
            ["imdb_id": "7654321", "languages": "ja"],
            ["parent_tmdb_id": "12", "season_number": "2", "episode_number": "3", "languages": "en"]
        ])
    }

    @Test @MainActor
    func correctedTitleFindsAndLoadsAnExactEpisodeWithoutChangingItsLookup() async throws {
        let lookup = try #require(SubtitleCatalogLookup.resolve(imdbID: nil, tmdbID: nil,
            mediaTitle: "Bleach: Thousand-Year Blood War", fallbackQuery: "", episodeID: "s2e3",
            catalogCoordinate: nil, requiresEpisode: true))
        let service = fixtureService(path: "title-correction-qa")
        defer { service.session.invalidateAndCancel() }
        let languages = ["fr"]
        #expect(try await lookup.search(using: service.client, languages: languages).isEmpty)
        #expect(lookup.manualTitleSeed(for: .openSubtitles, mediaTitle: nil) == "Bleach: Thousand-Year Blood War")
        let edited = try #require(lookup.replacingTitleQuery("  Bleach   Thousand Year Blood War  ", for: .openSubtitles))
        var selected = try #require(try await edited.search(using: service.client, languages: languages).first)
        #expect(selected.fileId == 75)
        let content = try await service.client.downloadSubtitle(fileId: try #require(selected.fileId), language: selected.language)
        let file = try PlayerExternalSubtitleWriter.write(content: content, source: selected)
        defer { try? FileManager.default.removeItem(at: file) }
        selected.url = file.absoluteString
        let prepared = try await PreparedExternalSubtitle.loadAsync(selected)
        let engine = VPPlayerEngine()
        engine.installPreparedExternalSubtitle(prepared)
        engine.updateSubtitleText(at: 42)
        #expect(engine.currentSubtitleText == "Voici le sous-titre corrigé.")
        engine.updateSubtitleText(at: 46)
        #expect(engine.currentSubtitleText == nil)
        let searches = SubtitleCatalogFixtureProtocol.requests.withLock { $0.filter { $0.path.hasSuffix("/subtitles") } }
        #expect(searches.map(\.query) == [
            ["query": "Bleach: Thousand-Year Blood War", "season_number": "2", "episode_number": "3", "languages": "fr"],
            ["query": "Bleach Thousand Year Blood War", "season_number": "2", "episode_number": "3", "languages": "fr"]
        ])
        #expect(lookup.titleQuery == "Bleach: Thousand-Year Blood War")
    }

    @Test func appendedEpisodeLooksUpCaptionsUnderItsOwnParentAndSeason() async throws {
        let service = fixtureService()
        defer { service.session.invalidateAndCancel() }
        let lookup = try #require(SubtitleCatalogLookup.resolve(imdbID: "tt0434665", tmdbID: 30984,
            mediaTitle: "Bleach", fallbackQuery: "", episodeID: "30984-s17e4", catalogCoordinate: nil,
            requiresEpisode: true))
        _ = try await lookup.search(using: service.client, languages: ["ja"])
        let calls = SubtitleCatalogFixtureProtocol.requests.withLock { $0 }
        #expect(calls.map(\.query) == [
            ["parent_imdb_id": "14986406", "season_number": "1", "episode_number": "4", "languages": "ja"]
        ])
        #expect(lookup.coordinate == EpisodePlaybackCoordinate(season: 17, episode: 4))
    }

    @Test
    func titleCorrectionUsesTheSelectedProvidersScopeWithoutWeakeningIDs() throws {
        let parent = try #require(SubtitleCatalogLookup.resolve(imdbID: "tt1234567", tmdbID: nil,
            mediaTitle: "Night Shift", fallbackQuery: "", episodeID: "s2e3",
            catalogCoordinate: nil, requiresEpisode: true))
        #expect(parent.manualTitleSeed(for: .openSubtitles, mediaTitle: "Night Shift") == nil)
        #expect(parent.replacingTitleQuery("Different Show", for: .openSubtitles) == nil)
        #expect(parent.manualTitleSeed(for: .yawfStream, mediaTitle: "Night Shift") == "Night Shift")
        let edited = try #require(parent.replacingTitleQuery("Nightshift", for: .yawfStream))
        #expect(edited.yawfSearchRequest(title: nil, languages: ["pt-br"]) == .init(
            imdbId: nil, query: "Nightshift", season: 2, episode: 3, languages: ["pt-br"]))
        #expect(parent.yawfSearchRequest(title: "Night Shift", languages: ["pt-br"])?.query == "Night Shift")

        let exact = try #require(SubtitleCatalogLookup.resolve(imdbID: "tt1234567", tmdbID: nil,
            mediaTitle: "Night Shift", fallbackQuery: "", episodeID: "episode-omdb-tt7654321",
            catalogCoordinate: EpisodePlaybackCoordinate(season: 2, episode: 3), requiresEpisode: true))
        for provider in [SubtitleCatalogProvider.openSubtitles, .yawfStream] {
            #expect(exact.manualTitleSeed(for: provider, mediaTitle: "Night Shift") == nil)
            #expect(exact.replacingTitleQuery("Different Show", for: provider) == nil)
        }
        #expect(exact.yawfSearchRequest(title: nil, languages: ["en"])?.imdbId == "tt7654321")
        let special = try #require(SubtitleCatalogLookup.resolve(imdbID: "tt1234567", tmdbID: nil,
            mediaTitle: "Night Shift", fallbackQuery: "", episodeID: "s0e1",
            catalogCoordinate: nil, requiresEpisode: true))
        #expect(special.manualTitleSeed(for: .yawfStream, mediaTitle: "Night Shift") == nil)
        #expect(special.replacingTitleQuery("Nightshift", for: .yawfStream) == nil)
    }

    @Test(arguments: ["", "   ", "https://example.invalid/?token=fixture", "/private/video", #"C:\Movies\video"#])
    func blankAndPathLikeTitleCorrectionsDoNotBecomeRequests(_ draft: String) throws {
        let lookup = try #require(SubtitleCatalogLookup.resolve(imdbID: nil, tmdbID: nil, mediaTitle: "Night Shift",
            fallbackQuery: "", episodeID: nil, catalogCoordinate: nil, requiresEpisode: false))
        #expect(lookup.replacingTitleQuery(draft, for: .openSubtitles) == nil)
        #expect(lookup.replacingTitleQuery(draft, for: .yawfStream) == nil)
    }

    @Test
    func failsClosedForAmbiguousEpisodesAndDoesNotSubmitURLsAsTitles() {
        let wrongSeason = EpisodePlaybackCoordinate(season: 1, episode: 3)
        #expect(SubtitleCatalogLookup.resolve(imdbID: "tt1234567", tmdbID: nil, mediaTitle: "Night Shift",
            fallbackQuery: "file.mp4", episodeID: "s2e3", catalogCoordinate: wrongSeason, requiresEpisode: true) == nil)
        #expect(SubtitleCatalogLookup.resolve(imdbID: "tt1234567", tmdbID: nil, mediaTitle: "Night Shift",
            fallbackQuery: "file.mp4", episodeID: "unknown-episode", catalogCoordinate: nil, requiresEpisode: true) == nil)
        #expect(SubtitleCatalogLookup.resolve(imdbID: nil, tmdbID: nil, mediaTitle: "https://example.invalid/?token=fake",
            fallbackQuery: "/private/Downloads/movie", episodeID: nil, catalogCoordinate: wrongSeason, requiresEpisode: false) == nil)
        let movie = SubtitleCatalogLookup.resolve(imdbID: nil, tmdbID: nil, mediaTitle: "  Tom & Jerry ",
            fallbackQuery: "opaque", episodeID: nil, catalogCoordinate: wrongSeason, requiresEpisode: false)
        #expect(movie?.titleQuery == "Tom & Jerry")
        #expect(movie?.coordinate == nil)
    }

    private func fixtureService(path: String = "subtitle-qa") -> (client: OpenSubtitlesService, session: URLSession) {
        SubtitleCatalogFixtureProtocol.requests.withLock { $0 = [] }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SubtitleCatalogFixtureProtocol.self]
        let session = URLSession(configuration: configuration)
        return (OpenSubtitlesService(apiKey: "fixture-only", session: session, baseURL: "https://1.1.1.1/\(path)"), session)
    }
}

private final class SubtitleCatalogFixtureProtocol: URLProtocol, @unchecked Sendable {
    struct Seen {
        let path: String
        let query: [String: String]
        let hasAPIKey: Bool
    }
    static let requests = OSAllocatedUnfairLock(initialState: [Seen]())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, url.host == "1.1.1.1" else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        Self.requests.withLock { $0.append(Seen(path: url.path,
            query: Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") }),
            hasAPIKey: request.value(forHTTPHeaderField: "Api-Key") != nil)) }
        let reply: String
        var status = 200
        switch url.path {
        case "/language-variant-qa/subtitles":
            let language = query.first(where: { $0.name == "languages" })?.value ?? ""
            if ["vi", "pt-br", "pt-pt", "zh-cn", "zh-tw"].contains(language) {
                reply = #"{"data":[{"id":23,"attributes":{"language":"\#(language)","files":[{"file_id":23,"file_name":"Night.Shift.S02E03.srt"}]}}]}"#
            } else {
                reply = #"{"data":[]}"#
            }
        case "/subtitle-qa/subtitles":
            reply = #"{"data":[{"id":7,"attributes":{"language":"fr","files":[{"file_id":23,"file_name":"Night.Shift.S02E03.srt"}]}}]}"#
        case "/subtitle-qa/download":
            reply = #"{"link":"https://1.1.1.1/captions/s2e3.srt"}"#
        case "/captions/s2e3.srt":
            reply = "1\n00:00:40,000 --> 00:00:46,000\nS02E03 · Bonjour\n"
        case "/title-correction-qa/subtitles":
            let fields = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
            reply = fields == ["query": "Bleach Thousand Year Blood War", "season_number": "2",
                               "episode_number": "3", "languages": "fr"]
                ? #"{"data":[{"id":75,"attributes":{"language":"fr","files":[{"file_id":75,"file_name":"Bleach.S02E03.fr.srt"}]}}]}"#
                : #"{"data":[]}"#
        case "/title-correction-qa/download":
            guard Self.downloadFileID(from: request) == 75 else {
                client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
                return
            }
            reply = #"{"link":"https://1.1.1.1/captions/corrected.srt"}"#
        case "/captions/corrected.srt":
            reply = "1\n00:00:40,000 --> 00:00:46,000\nVoici le sous-titre corrigé.\n"
        case "/saved-caption-qa/subtitles":
            reply = #"{"data":[{"id":1,"attributes":{"language":"en","download_count":1000,"files":[{"file_id":31,"file_name":"Night.Shift.S02E03.English.srt"}]}},{"id":2,"attributes":{"language":"fr","download_count":100,"files":[{"file_id":32,"file_name":"Night.Shift.S02E03.Other.French.srt"}]}},{"id":3,"attributes":{"language":"fr","download_count":10,"files":[{"file_id":33,"file_name":"Night.Shift.S02E03.French.srt"}]}}]}"#
        case "/twins-qa/subtitles":
            reply = #"{"data":[{"id":2,"attributes":{"language":"fr","files":[{"file_id":32,"file_name":"S02E03.fr.srt"}]}},{"id":3,"attributes":{"language":"fr","files":[{"file_id":33,"file_name":"S02E03.fr.srt"}]}}]}"#
        case "/withdrawn-qa/subtitles":
            reply = #"{"data":[{"id":2,"attributes":{"language":"fr","files":[{"file_id":32,"file_name":"S02E03.fr.srt"}]}}]}"#
        case "/saved-caption-qa/download", "/twins-qa/download":
            let file = Self.downloadFileID(from: request)
            let name = file == 33 ? "saved" : file == 32 ? "other" : file == 31 ? "english" : "unrecognized"
            reply = "{\"link\":\"https://1.1.1.1/captions/\(name).srt\"}"
        case "/captions/saved.srt":
            reply = "1\n00:00:40,000 --> 00:00:46,000\nS02E03 · Texte enregistré\n"
        case "/captions/english.srt":
            reply = "1\n00:00:40,000 --> 00:00:46,000\nS02E03 · English decoy\n"
        case "/role-caption-qa/subtitles":
            reply = #"{"data":[{"id":61,"attributes":{"language":"en","hearing_impaired":false,"files":[{"file_id":61,"file_name":"Night.Shift.S02E03.en.srt"}]}},{"id":62,"attributes":{"language":"en","hearing_impaired":true,"files":[{"file_id":62,"file_name":"Night.Shift.S02E03.en.srt"}]}}]}"#
        case "/role-caption-qa/download":
            let id = Self.downloadFileID(from: request)
            guard id == 61 || id == 62 else {
                client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
                return
            }
            let name = id == 62 ? "role-sdh" : "role-dialogue"
            reply = "{\"link\":\"https://1.1.1.1/captions/\(name).srt\"}"
        case "/captions/role-sdh.srt":
            reply = "1\n00:00:40,000 --> 00:00:46,000\n[Distant alarm] Turn back.\n"
        case "/captions/role-dialogue.srt":
            reply = "1\n00:00:40,000 --> 00:00:46,000\nTurn back.\n"
        case "/variant-caption-qa/subtitles":
            reply = #"{"data":[{"id":4,"attributes":{"language":"pt-pt","download_count":1000,"files":[{"file_id":41,"file_name":"Dialogue.srt"}]}},{"id":5,"attributes":{"language":"pt-br","download_count":10,"files":[{"file_id":44,"file_name":"Dialogue.srt"}]}}]}"#
        case "/variant-caption-qa/download":
            let name = Self.downloadFileID(from: request) == 44 ? "brazil" : "unrecognized"
            reply = "{\"link\":\"https://1.1.1.1/captions/\(name).srt\"}"
        case "/captions/brazil.srt":
            reply = "1\n00:00:40,000 --> 00:00:46,000\nS02E03 · São Paulo\n"
        case "/release-caption-qa/subtitles":
            reply = #"{"data":[{"id":96,"attributes":{"language":"fr","download_count":9500,"release":"Night.Shift.S02E03.1080p.WEB-DL.H264-Elsewhere","files":[{"file_id":96,"file_name":"Night.Shift.S02E03.1080p.WEB-DL.H264-Elsewhere.fr.srt"}]}},{"id":97,"attributes":{"language":"fr","download_count":2,"release":"Night.Shift.S02E03.1080p.WEB-DL.H264-Example","files":[{"file_id":97,"file_name":"Transcript French.srt"}]}}]}"#
        case "/partially-malformed-caption-qa/subtitles":
            reply = #"{"data":[null,{"id":205,"attributes":{"language":["fr"],"files":[]}},{"id":206,"attributes":{"language":"fr","files":[{"file_id":0,"file_name":"Broken.srt"}]}},{"id":209,"attributes":{"language":"fr","ratings":"unrated","download_count":"unknown","hearing_impaired":true,"files":[{"file_id":209,"file_name":"Readable SDH.fr.srt"}]}},{"id":208,"attributes":{"language":"fr","hearing_impaired":"broken","files":[{"file_id":208,"file_name":"Wrong role.srt"}]}},{"id":210,"attributes":{"language":"fr","hearing_impaired":false,"files":[{"file_id":210,"file_name":"Readable dialogue.fr.srt"}]}}]}"#
        case "/unreadable-caption-qa/subtitles":
            reply = #"{"data":[null,{},42]}"#
        case "/long-manual-caption-qa/subtitles":
            let others = (100...134).map { id in
                #"{"id":\#(id),"attributes":{"language":"fr","download_count":1500,"release":"Night.Shift.S02E03.1080p.WEB-DL.H264-Cut\#(id)","files":[{"file_id":\#(id),"file_name":"French subtitles Cut \#(id).srt"}]}}"#
            }
            let match = #"{"id":145,"attributes":{"language":"fr","download_count":2,"release":"Night.Shift.S02E03.1080p.WEB-DL.H264-Example","files":[{"file_id":145,"file_name":"French dialogue.srt"}]}}"#
            reply = "{\"data\":[\((others + [match]).joined(separator: ","))]}"
        case "/long-manual-caption-qa/download":
            guard Self.downloadFileID(from: request) == 145 else {
                client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
                return
            }
            reply = #"{"link":"https://1.1.1.1/captions/matching-manual.fr.srt"}"#
        case "/captions/matching-manual.fr.srt":
            reply = "1\n00:00:40,000 --> 00:00:45,000\nLe bon montage.\n"
        case "/release-caption-qa/download":
            let name = Self.downloadFileID(from: request) == 97 ? "matched-release" : "different-release"
            reply = #"{"link":"https://1.1.1.1/captions/\#(name).fr.srt"}"#
        case "/captions/matched-release.fr.srt":
            reply = "1\n00:00:40,000 --> 00:00:45,000\nAttendez le signal.\n"
        case "/captions/different-release.fr.srt":
            reply = "1\n00:00:56,000 --> 00:01:01,000\nAttendez le signal.\n"
        case let path where path.hasPrefix("/retired-caption-") && path.hasSuffix("-qa/subtitles"):
            reply = #"{"data":[{"id":91,"attributes":{"language":"fr","files":[{"file_id":91,"file_name":"Night.Shift.S02E03.fr.srt"}]}},{"id":92,"attributes":{"language":"fr","files":[{"file_id":92,"file_name":"Night.Shift.S02E03.Alternate.fr.srt"}]}}]}"#
        case let path where path.hasPrefix("/retired-caption-") && path.hasSuffix("-qa/download"):
            let id = Self.downloadFileID(from: request)
            if path == "/retired-caption-0-qa/download" {
                status = 404
                reply = "{}"
            } else if id == 91, let code = path.split(separator: "-").dropFirst(2).first {
                reply = #"{"link":"https://1.1.1.1/captions/retired-\#(code).srt"}"#
            } else if id == 92 {
                reply = #"{"link":"https://1.1.1.1/captions/recovered.fr.srt"}"#
            } else {
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
                return
            }
        case let path where path.hasPrefix("/captions/retired-") && path.hasSuffix(".srt"):
            status = Int(path.dropFirst("/captions/retired-".count).dropLast(4)) ?? 500
            reply = "The file was retired."
        case "/captions/recovered.fr.srt":
            reply = "1\n00:00:40,000 --> 00:00:46,000\nFermez la porte.\n"
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func downloadFileID(from request: URLRequest) -> Int? {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream, data.isEmpty {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 256)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Int])?["file_id"]
    }
    override func stopLoading() {}
}
