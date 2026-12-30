import Foundation
import Testing
#if os(visionOS)
import SwiftUI
#endif
@testable import VPStudio

@Suite("External subtitle download transaction")
@MainActor
struct ExternalSubtitleDownloadTransactionTests {
    private let combinedFile = "Night.Shift.S02E03-E05.mkv"
    private let combinedChapters: [VPPlayerEngine.ChapterInfo] = [
        .init(id: 1, title: "S02E03", startTime: 0, endTime: 95.25),
        .init(id: 2, title: "S02E04", startTime: 95.25, endTime: 155.5),
        .init(id: 3, title: "S02E05", startTime: 155.5, endTime: 183)
    ]

    @Test func exactEpisodeCatalogCaptionsUseTheAuthoredChapterClock() async throws {
        let body = "WEBVTT\n\n00:03.000 --> 00:07.000\n<i>Leave the light on.</i>\n\n00:57.000 --> 01:00.250\nLast line.\n"
        var subtitle = try fixture(body, name: "Night.Shift.S02E04.fr.vtt", format: .vtt)
        subtitle.fileId = 700
        let file = try #require(subtitle.downloadURL)
        defer { remove(subtitle) }
        let engine = VPPlayerEngine()
        engine.currentTime = 100
        #if VPSTUDIO_EPISODE_CAPTION_CLOCK_BASELINE
        try await ExternalSubtitleDownloadTransaction.validateAndCommit(subtitle, preserving: file, isCurrent: { true }) { prepared, _ in
            let id = try engine.addPreparedExternalSubtitle(prepared, key: .direct(subtitle))
            engine.selectSubtitleTrack(id)
        }
        #expect(engine.currentSubtitleText == "Leave the light on.")
        engine.updateSubtitleText(at: 5)
        #expect(engine.currentSubtitleText == nil)
        #else
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        let clock = try #require(CatalogEpisodeSubtitleClock(coordinate: coordinate, fileName: combinedFile,
            chapters: combinedChapters, duration: 183))
        try await ExternalSubtitleDownloadTransaction.validateAndCommit(subtitle, preserving: file, isCurrent: { true },
            prepare: { try await PreparedExternalSubtitle.loadCatalogAsync($0, episodeClock: clock) }) { prepared, _ in
            #expect(prepared.catalogEpisodeClock == clock)
            let id = try engine.addPreparedExternalSubtitle(prepared, key: .direct(subtitle))
            engine.selectSubtitleTrack(id)
        }
        #expect(engine.currentSubtitleText == "Leave the light on.")
        let formatted = try #require(engine.currentSubtitleFormatting)
        #expect(formatted.dialogue.first?.emphasis == .italic)
        let native = try #require(engine.nativeLoadedSubtitleSnapshot?.sources.first)
        let track = try NativeLoadedTextTrack(cues: native.cues, duration: 183, offset: native.offset, styles: native.styles)
        let first = try #require(track.samples.first { $0.text == "Leave the light on." })
        let timescale = Double(NativeLoadedTextTrack.timescale)
        #expect(first.start == Int64(98.25 * timescale) && first.end == Int64(102.25 * timescale))
        #expect(first.dialogue == formatted.dialogue)
        let samples: [(Double, String?)] = [(5, nil), (98.249, nil), (98.25, "Leave the light on."),
            (102.25, nil), (154.5, "Last line."), (155.5, nil), (100, "Leave the light on.")]
        for (time, expected) in samples {
            engine.updateSubtitleText(at: time)
            #expect(engine.currentSubtitleText == expected)
        }
        #expect(engine.currentTime == 100 && !engine.isPlaying && !engine.isPlaybackRequested)
        #expect(try String(contentsOf: file, encoding: .utf8) == body)
        let ordinary = try await PreparedExternalSubtitle.loadAsync(subtitle)
        #expect(ordinary.catalogEpisodeClock == nil && ordinary.timeline.frame(at: 5)?.text == "Leave the light on.")
        #if os(visionOS)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_EPISODE_CAPTION_CLOCK_RENDER"] {
            let plain = NativeWindowCaptionContent.plain(ordinary.timeline.frame(at: 100)?.text)
            for (name, content) in [("previous-clock", plain), ("episode-clock", Optional(formatted))] {
                let view = ZStack {
                    Color(red: 0.12, green: 0.20, blue: 0.29)
                    if let content {
                        NativeWindowCaptionLayer(content: content, fontSize: 29, appearance: .default,
                            topInset: 16, bottomInset: 35, videoAspectRatio: 16.0 / 9)
                    }
                }.frame(width: 640, height: 360)
                let png = try #require(ImageRenderer(content: view).uiImage?.pngData())
                try png.write(to: URL(filePath: output).appendingPathComponent("\(name).png"))
            }
        }
        #endif
        #endif
    }

    #if !VPSTUDIO_EPISODE_CAPTION_CLOCK_BASELINE
    @Test(arguments: ["bundle", "unknown", "conflicting-release", "conflicting-token", "source-clock", "too-long"])
    func unprovedCatalogTimelinesAreNotMoved(_ fixtureKind: String) async throws {
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        let clock = try #require(CatalogEpisodeSubtitleClock(coordinate: coordinate, fileName: combinedFile,
            chapters: combinedChapters, duration: 183))
        let name: String
        switch fixtureKind {
        case "bundle": name = "Night.Shift.S02E03-E05.fr.srt"
        case "unknown": name = "Captions.fr.srt"
        case "conflicting-token": name = "Night.Shift.S02E04.S02E05.fr.srt"
        default: name = "Night.Shift.S02E04.fr.srt"
        }
        let timing = fixtureKind == "source-clock" ? "00:01:40,000 --> 00:01:42,000"
            : fixtureKind == "too-long" ? "00:00:04,000 --> 00:01:00,251" : "00:00:04,000 --> 00:00:06,000"
        var subtitle = try fixture("1\n\(timing)\nText\n", name: name)
        defer { remove(subtitle) }
        if fixtureKind == "conflicting-release" { subtitle.releaseName = "Night.Shift.S02E05" }
        let raw = try await PreparedExternalSubtitle.loadAsync(subtitle)
        let prepared = try await PreparedExternalSubtitle.loadCatalogAsync(subtitle, episodeClock: clock)
        #expect(prepared.catalogEpisodeClock == nil)
        #expect(prepared.timeline.cues.map(\.startTime) == raw.timeline.cues.map(\.startTime))
        #expect(prepared.timeline.cues.map(\.endTime) == raw.timeline.cues.map(\.endTime))
    }

    @Test func aLaterEpisodeWithoutItsNeighboringBoundaryCannotProvideATimingOrigin() throws {
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        #expect(CatalogEpisodeSubtitleClock(coordinate: coordinate, fileName: combinedFile,
            chapters: Array(combinedChapters.prefix(2)), duration: 183) == nil)
        #expect(CatalogEpisodeSubtitleClock(coordinate: coordinate, fileName: "Night.Shift.S02E04.mkv",
            chapters: combinedChapters, duration: 183) == nil)
    }

    @Test func automaticCatalogPreparationCarriesOnlyTheCurrentEpisodeClock() async throws {
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 5))
        let clock = try #require(CatalogEpisodeSubtitleClock(coordinate: coordinate, fileName: combinedFile,
            chapters: combinedChapters, duration: 183))
        let source = Subtitle(id: "last", language: "fr", fileName: "Night.Shift.S02E05.fr.srt",
            url: "", format: .srt, fileId: 701)
        var accepted = false
        try await ExternalSubtitleDownloadTransaction.validateAndCommitFirstAutomatic([.direct(source)],
            languages: ["fr"], episodeClock: clock, preserving: nil, isCurrent: { true },
            download: { _ in "1\n00:00:03,000 --> 00:00:07,000\nTroisième épisode." }) { prepared, url, _ in
                defer { try? FileManager.default.removeItem(at: url) }
                accepted = true
                #expect(prepared.catalogEpisodeClock?.interval == 155.5..<183)
                #expect(prepared.timeline.frame(at: 100)?.text == nil)
                #expect(prepared.timeline.frame(at: 160)?.text == "Troisième épisode.")
            }
        #expect(accepted)
    }

    @Test(arguments: [false, true])
    func automaticSubtitlesSkipAFullyOutOfEpisodeTimeline(validSourceClock: Bool) async throws {
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        let clock = try #require(CatalogEpisodeSubtitleClock(coordinate: coordinate, fileName: combinedFile,
            chapters: combinedChapters, duration: 183))
        let wrong = Subtitle(id: "outside", language: "fr", fileName: "Full pack.fr.srt",
            url: "", format: .srt, fileId: 702)
        let right = Subtitle(id: "current", language: "fr",
            fileName: validSourceClock ? "Full video.fr.srt" : "Night.Shift.S02E04.fr.srt",
            url: "", format: .srt, fileId: 703)
        let outside = """
        1
        00:01:30,000 --> 00:01:35,250
        Previous episode.

        2
        00:02:35,500 --> 00:02:39,000
        Following episode.
        """
        let cue = validSourceClock ? "00:01:37,000 --> 00:01:43,000" : "00:00:02,000 --> 00:00:08,000"
        var attempts: [String] = []
        try await ExternalSubtitleDownloadTransaction.validateAndCommitFirstAutomatic([.direct(wrong), .direct(right)],
            languages: ["fr"], episodeClock: clock, preserving: nil, isCurrent: { true },
            download: { candidate in
                attempts.append(candidate.id)
                return candidate.id == wrong.id ? outside : "1\n\(cue)\nCurrent episode dialogue."
            }) { prepared, file, key in
                defer { try? FileManager.default.removeItem(at: file) }
                #expect(key == .openSubtitles(703))
                #expect(prepared.timeline.frame(at: 100)?.text == "Current episode dialogue.")
                #expect(prepared.automaticEpisodeCoverageClock == clock)
                #expect(prepared.catalogEpisodeClock == (validSourceClock ? nil : clock))
                #if os(visionOS)
                if let output = ProcessInfo.processInfo.environment["VPSTUDIO_EPISODE_COVERAGE_RENDER"],
                   let caption = NativeWindowCaptionContent.plain(prepared.timeline.frame(at: 100)?.text) {
                    let view = ZStack {
                        Color(red: 0.12, green: 0.20, blue: 0.29)
                        NativeWindowCaptionLayer(content: caption, fontSize: 29, appearance: .default,
                            topInset: 16, bottomInset: 35, videoAspectRatio: 16.0 / 9)
                    }.frame(width: 640, height: 360)
                    let png = try #require(ImageRenderer(content: view).uiImage?.pngData())
                    try png.write(to: URL(filePath: output)
                        .appendingPathComponent(validSourceClock ? "source-clock.png" : "episode-clock.png"))
                }
                #endif
            }
        #expect(attempts == ["outside", "current"])
    }

    @Test func explicitCatalogSelectionDoesNotInheritAutomaticEpisodeCoverageRules() async throws {
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        let clock = try #require(CatalogEpisodeSubtitleClock(coordinate: coordinate, fileName: combinedFile,
            chapters: combinedChapters, duration: 183))
        let source = try fixture("1\n00:00:04,000 --> 00:00:08,000\nUnshifted dialogue.", name: "Full pack.fr.srt")
        defer { remove(source) }
        await #expect(throws: ExternalSubtitlePreparationError.noVisibleCuesInEpisode) {
            try await PreparedExternalSubtitle.loadCatalogAsync(source, episodeClock: clock, requiresVisibleCueInEpisode: true)
        }
        let manual = try await PreparedExternalSubtitle.loadCatalogAsync(source, episodeClock: clock)
        #expect(manual.automaticEpisodeCoverageClock == nil)
        #expect(manual.timeline.frame(at: 5)?.text == "Unshifted dialogue.")
        let noProvedClock = try await PreparedExternalSubtitle.loadCatalogAsync(source, episodeClock: nil, requiresVisibleCueInEpisode: true)
        #expect(noProvedClock.timeline.frame(at: 5)?.text == "Unshifted dialogue.")
    }
    #endif

    @Test(arguments: [false, true])
    func automaticChoiceFollowsLanguageOrderAndDoesNotDisplaceDialogueWithForcedText(_ forcedDecoy: Bool) async throws {
        let preferred = Subtitle(id: "french-dialogue", language: "fr", fileName: "Night.Shift.fr.srt",
            url: "", format: .srt, fileId: 72, downloadCount: 20)
        var decoy = preferred
        decoy.id = "popular"
        decoy.fileId = 71
        decoy.language = forcedDecoy ? "fr" : "en"
        decoy.fileName = forcedDecoy ? "Night.Shift.fr.forced.srt" : "Night.Shift.en.srt"
        decoy.downloadCount = 9_000
        let engine = VPPlayerEngine()
        var attempts: [Int] = []
        try await ExternalSubtitleDownloadTransaction.validateAndCommitFirstAutomatic(
            [.direct(decoy), .direct(preferred)],
            languages: ["fr", "en"], preserving: nil, isCurrent: { true },
            download: { entry in
                let id = try #require(entry.subtitle.fileId)
                attempts.append(id)
                let cue = id == 72 ? "Vérifiez la porte." : (forcedDecoy ? "Sortie" : "Check the door.")
                return "1\n00:00:03,000 --> 00:00:07,000\n\(cue)\n"
            }
        ) { prepared, file, key in
            defer { try? FileManager.default.removeItem(at: file) }
            let track = try engine.addPreparedExternalSubtitle(prepared, key: key)
            engine.selectSubtitleTrack(track)
        }
        #expect(attempts == [72])
        engine.updateSubtitleText(at: 5)
        #expect(engine.currentSubtitleText == "Vérifiez la porte.")
        engine.updateSubtitleText(at: 7)
        #expect(engine.currentSubtitleText == nil)
    }

    @Test func automaticCatalogPrefersMatchingReleaseWithAThreeLetterLanguageSuffix() async throws {
        let earlier = Subtitle(id: "provider-first", language: "en",
            fileName: "Night.Shift.S02E04.1080p.WEBRip.H264-Other.en.srt", url: "", format: .srt, fileId: 704)
        let exact = Subtitle(id: "right-cut", language: "en",
            fileName: "Night.Shift.S02E04.1080p.WEBDL.H264-Example.eng.srt", url: "", format: .srt, fileId: 705)
        var attempts: [String] = []
        try await ExternalSubtitleDownloadTransaction.validateAndCommitFirstAutomatic([.direct(earlier), .direct(exact)],
            languages: ["en"], videoFileName: "Night.Shift.S02E04.1080p.WEB-DL.H264-Example.mkv",
            preserving: nil, isCurrent: { true }, download: { candidate in
                attempts.append(candidate.id)
                return candidate.id == exact.id
                    ? "1\n00:00:04,000 --> 00:00:06,000\nLeave the light on.\n"
                    : "1\n00:00:14,000 --> 00:00:16,000\nDialogue from the other cut.\n"
            }) { prepared, file, key in
                defer { try? FileManager.default.removeItem(at: file) }
                #expect(key == .openSubtitles(705))
                #expect(prepared.timeline.frame(at: 5)?.text == "Leave the light on.")
                #expect(prepared.timeline.frame(at: 15)?.text == nil)
            }
        #expect(attempts == [exact.id])
    }

    @Test(arguments: [false, true])
    func qualifiedPreferenceUsesExactRegionThenGenericWithoutTryingAnotherDialect(brokenExact: Bool) async throws {
        func candidate(_ id: Int, _ region: String) -> PlayerSubtitleCatalogCandidate {
            .direct(.init(id: String(id), language: region, fileName: "Dialogue.\(region).srt",
                          url: "", format: .srt, fileId: id))
        }
        var attempts: [Int] = []
        let engine = VPPlayerEngine()
        try await ExternalSubtitleDownloadTransaction.validateAndCommitFirstAutomatic(
            [candidate(1, "en-US"), candidate(2, "en"), candidate(3, "en_GB")],
            languages: ["en-GB"], preserving: nil, isCurrent: { true }, download: { candidate in
                let id = try #require(candidate.subtitle.fileId)
                attempts.append(id)
                if id == 3 && brokenExact { return "Not a timed subtitle" }
                let cue = id == 3 ? "Leave the torch by the lift." : "Leave the light by the door."
                return "1\n00:00:03,000 --> 00:00:07,000\n\(cue)\n"
            }
        ) { prepared, file, key in
            defer { try? FileManager.default.removeItem(at: file) }
            let track = try engine.addPreparedExternalSubtitle(prepared, key: key)
            engine.selectSubtitleTrack(track)
        }
        #expect(attempts == (brokenExact ? [3, 2] : [3]))
        engine.updateSubtitleText(at: 5)
        #expect(engine.currentSubtitleText == (brokenExact ? "Leave the light by the door." : "Leave the torch by the lift."))
        engine.updateSubtitleText(at: 7)
        #expect(engine.currentSubtitleText == nil)
    }

    @Test func scriptsMatchCatalogAliasesButNotAnotherNamedWritingSystem() async throws {
        let simplified = Subtitle(id: "cn", language: "zh-cn", fileName: "Simplified.srt", url: "", format: .srt, fileId: 11)
        let traditional = Subtitle(id: "tw", language: "zh-tw", fileName: "Traditional.srt", url: "", format: .srt, fileId: 12)
        await #expect(throws: SubtitleError.noSubtitlesFound) {
            try await ExternalSubtitleDownloadTransaction.validateAndCommitFirstAutomatic(
                [.direct(simplified)], languages: ["zh-Hant"], preserving: nil, isCurrent: { true },
                download: { _ in Issue.record("Do not download the other script"); return "" }
            ) { _, _, _ in Issue.record("Do not install the other script") }
        }
        var attempts: [Int] = []
        try await ExternalSubtitleDownloadTransaction.validateAndCommitFirstAutomatic(
            [.direct(simplified), .direct(traditional)], languages: ["zh-Hant"], preserving: nil, isCurrent: { true },
            download: { candidate in
                attempts.append(try #require(candidate.subtitle.fileId))
                return "1\n00:00:03,000 --> 00:00:07,000\n請關上門。"
            }
        ) { prepared, file, _ in
            defer { try? FileManager.default.removeItem(at: file) }
            #expect(prepared.subtitle.language == "zh-tw")
            #expect(prepared.timeline.frame(at: 5)?.text == "請關上門。")
        }
        #expect(attempts == [12])
    }

    @Test func aRankedRetryDoesNotSpendTheBoundedBudgetOnADuplicateOrASignsTrack() async throws {
        let badFrench = Subtitle(id: "bad", language: "fr", fileName: "First.release.srt", url: "", format: .srt, fileId: 81)
        let brokenFrench = Subtitle(id: "broken", language: "fr", fileName: "Second.release.srt", url: "", format: .srt, fileId: 82)
        let signs = Subtitle(id: "signs", language: "fr", fileName: "Third.release.forced.srt", url: "", format: .srt, fileId: 83)
        let english = Subtitle(id: "english", language: "en", fileName: "Third.release.en.srt", url: "", format: .srt, fileId: 84)
        var attempts: [Int] = []
        let engine = VPPlayerEngine()
        try await ExternalSubtitleDownloadTransaction.validateAndCommitFirstAutomatic(
            [english, badFrench, badFrench, signs, brokenFrench].map(PlayerSubtitleCatalogCandidate.direct),
            languages: ["fr", "en"], preserving: nil, isCurrent: { true }, download: { candidate in
                let id = try #require(candidate.subtitle.fileId)
                attempts.append(id)
                return id == 84 ? "1\n00:00:03,000 --> 00:00:07,000\nCheck the door.\n" : "No timed cues"
            }
        ) { prepared, file, key in
            defer { try? FileManager.default.removeItem(at: file) }
            let track = try engine.addPreparedExternalSubtitle(prepared, key: key)
            engine.selectSubtitleTrack(track)
        }
        #expect(attempts == [81, 82, 84])
        engine.updateSubtitleText(at: 5)
        #expect(engine.currentSubtitleText == "Check the door.")
    }

    @Test(arguments: ["language", "region", "sdh", "forced", "unknown"])
    func releaseAffinityNeverOverridesCaptionPreferences(_ priority: String) async throws {
        let source = "Night.Shift.S02E03.1080p.WEB-DL.H264-Example"
        let language = priority == "language" ? "fr" : (priority == "region" ? "en" : "en-GB")
        let suffix = priority == "forced" ? ".forced.srt" : ".srt"
        let matching = Subtitle(id: "matching", language: language, fileName: source + suffix,
            url: "", format: .srt, fileId: 101)
        let preferred = Subtitle(id: "preferred", language: "en-GB", fileName: "Preferred dialogue.srt",
            url: "", format: .srt, fileId: 102, isHearingImpaired: priority == "sdh")
        let candidates = priority == "unknown" ? [preferred, matching] : [matching, preferred]
        var attempts: [Int] = []
        try await ExternalSubtitleDownloadTransaction.validateAndCommitFirstAutomatic(
            candidates.map(PlayerSubtitleCatalogCandidate.direct), languages: ["en-GB", "fr"], prefersSDH: priority == "sdh",
            videoFileName: priority == "unknown" ? "Night Shift.mkv" : source + ".mkv",
            preserving: nil, isCurrent: { true }, download: { candidate in
                attempts.append(try #require(candidate.subtitle.fileId))
                return "1\n00:00:01,000 --> 00:00:04,000\nClose the window.\n"
            }
        ) { _, file, _ in
            try? FileManager.default.removeItem(at: file)
        }
        #expect(attempts == [102])
    }

    @Test func automaticSelectionStopsAfterThreeUnusableCandidatesAndPreservesCurrentFile() async throws {
        let original = try fixture("1\n00:00:00,000 --> 00:00:05,000\nCurrent caption")
        defer { remove(original) }
        var downloaded: [Int] = []
        await #expect(throws: ExternalSubtitlePreparationError.noVisibleCues) {
            try await ExternalSubtitleDownloadTransaction.validateAndCommitFirstAutomatic(
                [1, 2, 3, 4].map(automaticCandidate),
                languages: ["en"], preserving: original.downloadURL, isCurrent: { true },
                download: { candidate in
                    let id = try #require(candidate.subtitle.fileId)
                    downloaded.append(id)
                    if id == 2 { throw SubtitleError.decodingFailed }
                    return "No time codes"
                }
            ) { _, _, _ in Issue.record("A malformed subtitle cannot displace the current track.") }
        }
        #expect(downloaded == [1, 2, 3])
        #expect(exists(original))
    }

    @Test(arguments: [SubtitleError.unauthorized, .httpError(429), .invalidDownloadURL])
    func automaticSelectionNeverRetriesNetworkPolicyOrAccountFailures(error: SubtitleError) async {
        var downloads = 0
        await #expect(throws: error) {
            try await ExternalSubtitleDownloadTransaction.validateAndCommitFirstAutomatic(
                [1, 2].map(automaticCandidate),
                languages: ["en"], preserving: nil, isCurrent: { true },
                download: { _ in
                    downloads += 1
                    throw error
                }
            ) { _, _, _ in Issue.record("An unsuccessful download cannot commit.") }
        }
        #expect(downloads == 1)
    }

    @Test func supersededAutomaticSelectionDoesNotStartAnotherDownloadOrCommitLateText() async throws {
        var isCurrent = true
        var downloads = 0
        try await ExternalSubtitleDownloadTransaction.validateAndCommitFirstAutomatic(
            [1, 2].map(automaticCandidate),
            languages: ["en"], preserving: nil, isCurrent: { isCurrent },
            download: { _ in
                downloads += 1
                isCurrent = false
                return "1\n00:00:00,000 --> 00:00:05,000\nThis belongs to the previous selection"
            }
        ) { _, _, _ in Issue.record("A superseded track cannot commit.") }
        #expect(downloads == 1)
    }

    @Test func aRetiredCandidateCannotAdvanceAfterTheViewerChangesSelection() async throws {
        let original = try fixture("1\n00:00:00,000 --> 00:00:05,000\nCurrent caption")
        defer { remove(original) }
        var isCurrent = true
        var attempts: [Int] = []
        try await ExternalSubtitleDownloadTransaction.validateAndCommitFirstAutomatic(
            [1, 2].map(automaticCandidate), languages: ["en"], preserving: original.downloadURL,
            isCurrent: { isCurrent }, download: { candidate in
                attempts.append(try #require(candidate.subtitle.fileId))
                isCurrent = false
                throw SubtitleError.subtitleFileUnavailable
            }
        ) { _, _, _ in Issue.record("A retired selection cannot commit the next track.") }
        #expect(attempts == [1] && exists(original))
    }

    private func automaticCandidate(_ number: Int) -> PlayerSubtitleCatalogCandidate {
        .direct(Subtitle(id: String(number), language: "en", fileName: "Caption \(number).srt",
                         url: "", format: .srt, fileId: number, source: "Fixture"))
    }

    @Test func malformedReplacementPreservesOriginalTranslationAndPlayhead() async throws {
        let original = try fixture("1\n00:00:00,000 --> 00:00:05,000\nOriginal text")
        let bad = try fixture("Subtitle service error, not a timed file")
        defer { remove(original); remove(bad) }
        let engine = VPPlayerEngine()
        engine.currentTime = 3
        engine.loadExternalSubtitles([original])
        let source = try #require(engine.subtitleTranslationSource)
        let translatedID = try engine.installSubtitleTranslation(
            [.init(id: 1, startTime: 0, endTime: 5, text: "Texte traduit")], from: source, language: .french)
        engine.selectSubtitleTrack(translatedID)
        let revision = engine.subtitleTranslationRevision

        await #expect(throws: ExternalSubtitlePreparationError.noVisibleCues) {
            try await ExternalSubtitleDownloadTransaction.validateAndCommit(
                bad, preserving: original.downloadURL, isCurrent: { true }
            ) { prepared, _ in
                Issue.record("Malformed subtitle must not commit")
                engine.installPreparedExternalSubtitle(prepared)
            }
        }
        #expect(exists(original) && !exists(bad))
        #expect(engine.currentSubtitleText == "Texte traduit")
        #expect(engine.subtitleTracks.map(\.id) == [0, translatedID])
        #expect(engine.selectedSubtitleTrack == translatedID && engine.subtitlesEnabled)
        #expect(engine.subtitleTranslationRevision == revision)
        #expect(engine.currentTime == 3 && !engine.isPlaybackRequested)
        engine.selectSubtitleTrack(0)
        #expect(engine.currentSubtitleText == "Original text")
    }

    @Test func validatedWebVTTInstallsFromFilenameWhenProviderFormatIsUnknown() async throws {
        let subtitle = try fixture("WEBVTT\n\n00:00:01.000 --> 00:00:04.000\nCafé et thé",
                                   name: "French.webvtt", format: .unknown)
        defer { remove(subtitle) }
        let engine = VPPlayerEngine()
        engine.currentTime = 1.5
        engine.selectSubtitleTrack(-1)
        var commits = 0
        try await ExternalSubtitleDownloadTransaction.validateAndCommit(
            subtitle, preserving: nil, isCurrent: { true }
        ) { prepared, file in
            #expect(file == subtitle.downloadURL)
            #expect(prepared.subtitle.format == .vtt)
            engine.installPreparedExternalSubtitle(prepared)
            commits += 1
        }
        #expect(commits == 1 && exists(subtitle))
        #expect(engine.subtitleTracks.first?.codec == "vtt")
        #expect(engine.currentSubtitleText == "Café et thé")
        #expect(engine.selectedSubtitleTrack == 0 && engine.subtitlesEnabled)
    }

    @Test(arguments: [false, true])
    func obsoleteOrCancelledPreparationCannotPublishItsFile(cancelTask: Bool) async throws {
        let playing = try fixture("1\n00:00:00,000 --> 00:00:04,000\nCurrent")
        let pending = try fixture("1\n00:00:00,000 --> 00:00:04,000\nPending")
        defer { remove(playing); remove(pending) }
        let prepared = try PreparedExternalSubtitle.load(pending)
        let gate = Gate()
        let engine = VPPlayerEngine()
        engine.loadExternalSubtitles([playing])
        var isCurrent = true
        let task = Task {
            try await ExternalSubtitleDownloadTransaction.validateAndCommit(
                pending, preserving: playing.downloadURL, isCurrent: { isCurrent },
                prepare: { _ in await gate.delayUntilReleased(); return prepared }
            ) { ready, _ in
                Issue.record("Rejected candidate must not commit")
                engine.installPreparedExternalSubtitle(ready)
            }
        }
        do {
            try await waitUntilStarted(gate)
        } catch {
            await gate.release()
            throw error
        }
        if cancelTask { task.cancel() } else { isCurrent = false }
        await gate.release()
        try await task.value

        #expect(exists(playing) && !exists(pending))
        #expect(engine.currentSubtitleText == "Current")
    }

    @Test func initiallyStaleFileIsCleanedWithoutParsing() async throws {
        let subtitle = try fixture("unreadable")
        defer { remove(subtitle) }
        try await ExternalSubtitleDownloadTransaction.validateAndCommit(
            subtitle, preserving: nil, isCurrent: { false },
            prepare: { _ in throw URLError(.unsupportedURL) }
        ) { _, _ in Issue.record("Stale file must not commit") }
        #expect(!exists(subtitle))
    }

    @Test func staleJobCannotDeleteTheAlreadyOwnedFile() async throws {
        let subtitle = try fixture("1\n00:00:00,000 --> 00:00:04,000\nCurrent")
        defer { remove(subtitle) }
        try await ExternalSubtitleDownloadTransaction.validateAndCommit(
            subtitle, preserving: subtitle.downloadURL, isCurrent: { false }
        ) { _, _ in Issue.record("Stale job must not commit") }
        #expect(exists(subtitle))
    }

    @Test func decorativeAndZeroDurationCuesDoNotAdvertiseAnEmptyTrack() async throws {
        let bad = try fixture("1\n00:00:00,000 --> 00:00:05,000\n<b></b>\n\n2\n00:00:05,000 --> 00:00:05,000\nMarker")
        let good = try fixture("1\n00:00:00,000 --> 00:00:05,000\nValid fallback")
        defer { remove(bad); remove(good) }
        let engine = VPPlayerEngine()
        await engine.loadExternalSubtitlesAsync([bad, good])

        #expect(engine.subtitleTracks.count == 1)
        #expect(engine.selectedSubtitleTrack == 0)
        #expect(engine.currentSubtitleText == "Valid fallback")
    }

    private func waitUntilStarted(_ gate: Gate) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !(await gate.isStarted), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(await gate.isStarted)
    }

    private func fixture(_ text: String, name: String = "fixture.srt", format: SubtitleFormat = .srt) throws -> Subtitle {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID())-\(name)")
        try text.write(to: file, atomically: true, encoding: .utf8)
        return Subtitle(id: file.lastPathComponent, language: "fr", fileName: name, url: file.absoluteString, format: format)
    }

    private func exists(_ subtitle: Subtitle) -> Bool {
        subtitle.downloadURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    private func remove(_ subtitle: Subtitle) {
        if let url = subtitle.downloadURL { try? FileManager.default.removeItem(at: url) }
    }

    private actor Gate {
        private var continuation: CheckedContinuation<Void, Never>?
        private var didRelease = false
        private(set) var isStarted = false

        func delayUntilReleased() async {
            isStarted = true
            guard !didRelease else { return }
            await withCheckedContinuation { continuation = $0 }
        }

        func release() {
            didRelease = true
            continuation?.resume()
            continuation = nil
        }
    }
}
