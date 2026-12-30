import Foundation
import Testing
#if os(visionOS)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@Suite("Player Subtitle Policy")
struct PlayerSubtitlePolicyTests {
    @Test func onlyACompleteNonConflictingReleaseNameQualifies() throws {
        let name = "Night.Shift.S02E03.1080p.WEB-DL.H264-Example"
        let matcher = try #require(SubtitleReleaseNameMatch(videoFileName: name + ".mkv"))
        let exact = Subtitle(id: "caption", language: "fr-CA",
            fileName: "night shift S02E03 1080P WEB DL h264 example.fr-CA.sdh.srt", url: "", format: .srt)
        #expect(matcher.matches(exact))
        var other = exact
        for changed in [
            name.replacingOccurrences(of: "Example", with: "Elsewhere") + ".srt",
            name.replacingOccurrences(of: "S02E03", with: "S02E04") + ".srt",
            name + ".extended.srt", "Night Shift.srt", "https://example.invalid/" + name + ".srt"
        ] {
            other.fileName = changed
            #expect(!matcher.matches(other))
        }
        other.fileName = "Transcript French.srt"
        other.releaseName = name
        #expect(matcher.matches(other))
        other.fileName = name + ".extended.srt"
        #expect(!matcher.matches(other), "Provider metadata cannot override a contradictory full filename")
        var conflicting = exact
        conflicting.releaseName = name + ".extended"
        #expect(!matcher.matches(conflicting))
        #expect(SubtitleReleaseNameMatch(videoFileName: "Night Shift.mkv") == nil)
        #expect(SubtitleReleaseNameMatch(videoFileName: name) == nil)
        #expect(SubtitleReleaseNameMatch(videoFileName: "https://example.invalid/" + name + ".mkv") == nil)
        #expect(SubtitleReleaseNameMatch.catalogName(String(repeating: "a", count: 513)) == nil)
        #expect(SubtitleReleaseNameMatch.catalogName(name + "\nother") == nil)

        let legacy = try JSONDecoder().decode(Subtitle.self,
            from: Data(#"{"id":"legacy","language":"fr","fileName":"Captions.srt","url":"","format":"srt"}"#.utf8))
        #expect(legacy.releaseName == nil)
    }

    @Test func standardReleaseSpellingAndLanguageSuffixesDoNotHideAnExactCopy() throws {
        let release = "Night.Shift.S02E04.1080p.WEB-DL.H264-Example"
        let caption = "Night.Shift.S02E04.1080p.WEBDL.H264-Example"
        let matcher = try #require(SubtitleReleaseNameMatch(videoFileName: release + ".mkv"))
        let exact = Subtitle(id: "right-cut", language: "fr-CA", fileName: caption + ".fra-CA.sdh.srt",
                             url: "", format: .srt, releaseName: release)
        #expect(matcher.matches(exact))

        var decoy = exact
        decoy.id = "different-cut"
        for name in [caption + ".fra-FR.srt", caption + ".fra.srt", caption + ".extended.fra-CA.srt",
                     caption.replacingOccurrences(of: "WEBDL", with: "WEBRip") + ".fra-CA.srt",
                     caption.replacingOccurrences(of: "S02E04", with: "S02E05") + ".fra-CA.srt"] {
            decoy.fileName = name
            #expect(!matcher.matches(decoy))
        }
        decoy.fileName = exact.fileName
        decoy.releaseName = release.replacingOccurrences(of: "Example", with: "AnotherGroup")
        #expect(!matcher.matches(decoy))
        #expect(SubtitleReleaseNameMatch.prioritize([decoy, exact], for: release + ".mkv", subtitle: { $0 })
            .map(\.id) == [exact.id, decoy.id])

        for (split, joined) in [("WEB.RIP", "WEBRip"), ("Blu-Ray", "BluRay")] {
            let media = release.replacingOccurrences(of: "WEB-DL", with: split)
            let file = caption.replacingOccurrences(of: "WEBDL", with: joined)
            let match = try #require(SubtitleReleaseNameMatch(videoFileName: media + ".mkv"))
            #expect(match.matches(Subtitle(id: "caption", language: "en", fileName: file + ".eng.srt",
                                          url: "", format: .srt)))
        }
    }

    @Test func legacyCatalogChoiceRecoversOnlyAnUnambiguousExactAccessibilityFile() {
        let saved = PlayerTitlePreferences.Track(name: "Dialogue.srt", language: "en")
        let captions = Subtitle(id: "captions", language: "en", fileName: saved.name, url: "", format: .srt,
            isHearingImpaired: true)
        var ordinary = captions
        ordinary.id = "ordinary"
        ordinary.fileName = "Different.release.srt"
        ordinary.isHearingImpaired = false
        func match(_ saved: PlayerTitlePreferences.Track, in candidates: [Subtitle]) -> String? {
            PlayerSubtitlePolicy.savedCatalogMatch(in: candidates, savedTrack: saved, subtitle: { $0 })?.id
        }
        #expect(match(saved, in: [ordinary, captions]) == captions.id)

        ordinary.fileName = saved.name
        #expect(match(saved, in: [ordinary, captions]) == nil)
        let explicitMain = PlayerTitlePreferences.Track(name: saved.name, language: "en", declaredRole: .main)
        let explicitSDH = PlayerTitlePreferences.Track(name: saved.name, language: "en", declaredRole: .sdh)
        #expect(match(explicitMain, in: [captions, ordinary]) == ordinary.id)
        #expect(match(explicitSDH, in: [ordinary, captions]) == captions.id)
        #expect(match(explicitSDH, in: [ordinary]) == nil)
    }

    @Test func pinnedFileMustStillHaveTheRightLanguageRoleFormatAndProvider() throws {
        let file = Subtitle(id: "one", language: "zh-tw", fileName: "Movie.srt", url: "", format: .srt, fileId: 803)
        let fingerprint = try #require(ExternalSubtitleCatalogKey.direct(file)?.preferenceFingerprint)
        let saved = PlayerTitlePreferences.Track(name: "Original.srt", language: "zh-Hant",
                                                 declaredRole: .main, catalogFingerprint: fingerprint)
        func match(_ candidates: [Subtitle]) -> String? {
            PlayerSubtitlePolicy.savedCatalogMatch(in: candidates, savedTrack: saved, subtitle: { $0 })?.id
        }
        #expect(match([file]) == file.id)
        #expect(match([file, file]) == nil)
        var changed = file
        changed.language = "zh-cn"
        #expect(match([changed]) == nil)
        changed = file
        changed.isHearingImpaired = true
        #expect(match([changed]) == nil)
        changed = file
        changed.fileName = "Image.jpg"
        changed.format = .unknown
        #expect(match([changed]) == nil)
        let server = ExternalSubtitleCatalogKey.yawfStream(destination: UUID(), fileID: "803",
                                                           imdbID: "tt1234567", catalogScope: "server")
        #expect(PlayerSubtitlePolicy.savedCatalogMatch(in: [file], savedTrack: saved,
            subtitle: { $0 }, catalogKey: { _ in server }) == nil)
        #expect(ExternalSubtitleCatalogKey.localFile("/file").preferenceFingerprint == nil)
        #expect(ExternalSubtitleCatalogKey.embeddedTextCopy(session: UUID(), track: 3).preferenceFingerprint == nil)
        #expect(ExternalSubtitleCatalogKey.openSubtitles(0).preferenceFingerprint == nil)
    }

    @Test @MainActor
    func exactEpisodeFileBeatsGenericContinuationButNotLiveChangesOrOff() throws {
        let file = ExternalSubtitleCatalogKey.openSubtitles(85414500)
        let saved = PlayerTitlePreferences(subtitlesOff: false, subtitle: .init(name: "Episode.srt", language: "pt-BR",
            declaredRole: .sdh, catalogFingerprint: file.preferenceFingerprint))
        let encoded = try #require(saved.encoded)
        #expect(!encoded.contains("85414500"))
        #expect(PlayerTitlePreferences.decode(encoded) == saved)
        let inherited = saved.forEpisodeContinuation
        #expect(inherited.subtitle == .init(name: "Episode.srt", language: "pt-BR", declaredRole: .sdh))
        let next = PlayerTitlePreferences(subtitlesOff: false, subtitle: .init(name: "Another.srt", language: "fr"))
        let off = PlayerTitlePreferences(subtitlesOff: true)
        #expect(PlayerTitlePreferenceLoader.resolved(saved: saved, inherited: next, live: .empty, preservesLive: false) == saved)
        #expect(PlayerTitlePreferenceLoader.resolved(saved: saved, inherited: next, live: next, preservesLive: true) == next)
        #expect(PlayerTitlePreferenceLoader.resolved(saved: saved, inherited: off, live: .empty, preservesLive: false) == off)
        #expect(saved.merging(off).subtitle == nil)
        #expect(PlayerTitlePreferences(audio: saved.subtitle).normalized.audio?.catalogFingerprint == nil)
        let invalid = #"{"subtitle":{"name":"Episode.srt","language":"fr","catalogFingerprint":"https://bad.invalid"}}"#
        #expect(PlayerTitlePreferences.decode(invalid).subtitle == .init(name: "Episode.srt", language: "fr"))
    }

    @Test func aSavedLanguageWinsOverGlobalDefaultsAndAnUnknownLanguageDoesNotBroaden() {
        for (code, expected) in [("fr-CA", ["fr"]), ("und", []), ("", [])] {
            let saved = PlayerTitlePreferences.Track(name: "Saved subtitle", language: code)
            #expect(PlayerSubtitlePolicy.automaticCatalogLanguages(savedTrack: saved, configuredLanguageSetting: "en",
                systemPreferredLanguages: ["en-US"], closedCaptioningEnabled: true) == expected)
        }
        #expect(PlayerSubtitlePolicy.automaticCatalogLanguages(savedTrack: nil, configuredLanguageSetting: "fr, en",
            systemPreferredLanguages: ["en-US"], closedCaptioningEnabled: true) == ["en", "fr"])
    }

    @Test func preferredLanguageCodesCanonicalizeAndPreserveOrder() {
        #expect(
            PlayerSubtitlePolicy.preferredLanguageCodes(from: " en-US, es , ,fr-CA, EN_us, por_BR ")
                == ["en-US", "es", "fr-CA", "pt-BR"]
        )
    }

    @Test func automaticSubtitleLanguageCodesPreferSystemWhenClosedCaptionsEnabled() {
        let codes = PlayerSubtitlePolicy.automaticSubtitleLanguageCodes(
            configuredLanguageSetting: "es, fr",
            systemPreferredLanguages: ["de-DE", "en_US", "de-DE"],
            closedCaptioningEnabled: true
        )

        #expect(codes == ["de-DE", "en-US", "es", "fr"])
    }

    @Test func automaticSubtitleLanguageCodesNormalizeHyphenAndUnderscoreLocaleInputs() {
        let codes = PlayerSubtitlePolicy.automaticSubtitleLanguageCodes(
            configuredLanguageSetting: "en, ja",
            systemPreferredLanguages: [" pt-BR ", "en_US", "pt_BR", ""],
            closedCaptioningEnabled: true
        )

        #expect(codes == ["pt-BR", "en-US", "en", "ja"])
    }

    @Test func automaticSubtitleLanguageCodesFallsBackToConfiguredThenSystemThenEnglish() {
        #expect(
            PlayerSubtitlePolicy.automaticSubtitleLanguageCodes(
                configuredLanguageSetting: " it ",
                systemPreferredLanguages: ["fr-CA"],
                closedCaptioningEnabled: false
            ) == ["it"]
        )
        #expect(
            PlayerSubtitlePolicy.automaticSubtitleLanguageCodes(
                configuredLanguageSetting: nil,
                systemPreferredLanguages: ["fr-CA"],
                closedCaptioningEnabled: false
            ) == ["fr-CA"]
        )
        #expect(
            PlayerSubtitlePolicy.automaticSubtitleLanguageCodes(
                configuredLanguageSetting: nil,
                systemPreferredLanguages: [],
                closedCaptioningEnabled: false
            ) == ["en"]
        )
    }

    @Test func captionLanguageVariantsStayQualifiedInPlaybackButUseCatalogCodesOnline() {
        let configured = "es-419, pt-PT, zh-Hans, fr-CA"
        let system = ["pt_BR", "zh-Hant-TW", "es_MX", "pt-BR"]
        #expect(PlayerSubtitlePolicy.automaticSubtitleLanguageCodes(configuredLanguageSetting: configured,
            systemPreferredLanguages: system, closedCaptioningEnabled: true) ==
            ["pt-BR", "zh-Hant-TW", "es-MX", "es-419", "pt-PT", "zh-Hans", "fr-CA"])
        #expect(PlayerSubtitlePolicy.automaticCatalogLanguages(savedTrack: nil, configuredLanguageSetting: configured,
            systemPreferredLanguages: system, closedCaptioningEnabled: true) ==
            ["pt-br", "zh-tw", "es", "pt-pt", "zh-cn", "fr"])
    }

    @Test func manualCatalogSearchPreservesTheSavedVariantForBothProviders() throws {
        for code in ["pt-br", "pt-pt", "zh-tw", "zh-cn"] {
            let file = Subtitle(id: "saved", language: code, fileName: "Night.srt", url: "", format: .srt)
            let saved = PlayerSubtitlePolicy.catalogTrackPreference(for: file)
            let setting = try #require(saved.preferredLanguageIdentifier)
            let preflight = PlayerViewStatePolicy.subtitleCatalogPreflight(rawAPIKey: "fixture",
                configuredLanguageSetting: setting, systemPreferredLanguages: ["en"],
                closedCaptioningEnabled: false, streamFileName: "Night.mkv")
            guard case .search(let request) = preflight else {
                Issue.record("Expected a valid local search plan")
                continue
            }
            #expect(request.languages == [code])
            let preferred = PlayerSubtitlePolicy.automaticCatalogLanguages(savedTrack: nil,
                configuredLanguageSetting: setting, systemPreferredLanguages: ["en"], closedCaptioningEnabled: false)
            #expect(SubtitleCatalogLanguage.preferred.codes(preferred: preferred) == request.languages)
            #expect(SubtitleCatalogLanguage.french.codes(preferred: preferred) == ["fr"])
        }
    }

    @Test func aCaptionSuffixDoesNotOverrideForcedOrExplicitCatalogMetadata() {
        func role(_ name: String, flag: Bool? = nil) -> PlayerTitlePreferences.Track.Role {
            PlayerSubtitlePolicy.catalogTrackPreference(for: Subtitle(id: "s", language: "en",
                fileName: name, url: "", format: .srt, isHearingImpaired: flag)).role
        }
        #expect(role("Night.en.CC.srt") == .sdh)
        #expect(role("Night [cc].VTT") == .sdh)
        #expect(role("Night - Closed Captions.ass") == .sdh)
        #expect(role("Night.en.CC.srt", flag: false) == .main)
        #expect(role("Night.srt", flag: true) == .sdh)
        #expect(role("Night.en.forced.CC.srt") == .forced)
        #expect(role("Night.commentary.CC.srt") == .commentary)
        #expect(role("CC Rider.srt") == .main)
        #expect(role("Night.ACC.srt") == .main)
    }

    @Test func automaticSubtitleLanguageCodesWithClosedCaptionsFallsBackWhenSystemCodesAreEmpty() {
        #expect(
            PlayerSubtitlePolicy.automaticSubtitleLanguageCodes(
                configuredLanguageSetting: " es, de ",
                systemPreferredLanguages: [" ", "\n"],
                closedCaptioningEnabled: true
            ) == ["es", "de"]
        )
        #expect(
            PlayerSubtitlePolicy.automaticSubtitleLanguageCodes(
                configuredLanguageSetting: " , ",
                systemPreferredLanguages: [" "],
                closedCaptioningEnabled: true
            ) == ["en"]
        )
    }

    @Test func matchesPreferredLanguageByLocaleOrExtendedTagPrefix() {
        #expect(
            PlayerSubtitlePolicy.matchesPreferredLanguage(
                localeIdentifier: "en-US",
                extendedLanguageTag: nil,
                preferredLanguages: ["en"]
            )
        )
        #expect(
            PlayerSubtitlePolicy.matchesPreferredLanguage(
                localeIdentifier: nil,
                extendedLanguageTag: "pt-BR",
                preferredLanguages: ["pt"]
            )
        )
        #expect(
            !PlayerSubtitlePolicy.matchesPreferredLanguage(
                localeIdentifier: "fr-FR",
                extendedLanguageTag: "fr",
                preferredLanguages: ["en", "es"]
            )
        )
    }

    @Test func matchesPreferredLanguageNormalizesRegionalSeparators() {
        #expect(
            PlayerSubtitlePolicy.matchesPreferredLanguage(
                localeIdentifier: "en_US",
                extendedLanguageTag: nil,
                preferredLanguages: ["en-us"]
            )
        )
        #expect(
            PlayerSubtitlePolicy.matchesPreferredLanguage(
                localeIdentifier: nil,
                extendedLanguageTag: "fr_CA",
                preferredLanguages: ["fr-ca"]
            )
        )
        #expect(
            !PlayerSubtitlePolicy.matchesPreferredLanguage(
                localeIdentifier: "english",
                extendedLanguageTag: nil,
                preferredLanguages: ["en"]
            )
        )
    }

    @Test func matchesPreferredLanguageSkipsBlankPreferredLanguages() {
        #expect(
            PlayerSubtitlePolicy.matchesPreferredLanguage(
                localeIdentifier: "ja-JP",
                extendedLanguageTag: nil,
                preferredLanguages: [" ", "ja"]
            )
        )
        #expect(
            !PlayerSubtitlePolicy.matchesPreferredLanguage(
                localeIdentifier: nil,
                extendedLanguageTag: nil,
                preferredLanguages: [" ", "\n"]
            )
        )
    }

    @Test func subtitleSearchQueryCollapsesFilenameSeparatorsAndTrimsExtension() {
        #expect(
            PlayerSubtitlePolicy.subtitleSearchQuery(from: "  S01E01.Final_cut.mkv  ")
                == "S01E01 Final cut"
        )
        #expect(
            PlayerSubtitlePolicy.subtitleSearchQuery(from: "Movie...Director_Cut.en.srt")
                == "Movie Director Cut en"
        )
    }

    @Test func subtitleSearchQueryHandlesBlankAndExtensionOnlyFileNames() {
        #expect(PlayerSubtitlePolicy.subtitleSearchQuery(from: "   ") == "")
        #expect(PlayerSubtitlePolicy.subtitleSearchQuery(from: ".srt") == "srt")
    }

    @Test func mediaTrackDisplayNameFallsBackThroughCandidatesAndIndex() {
        #expect(
            PlayerSubtitlePolicy.mediaTrackDisplayName(
                fallback: "  English  ",
                name: "Track",
                description: "Description",
                index: 0,
                kind: "Audio"
            ) == "English"
        )
        #expect(
            PlayerSubtitlePolicy.mediaTrackDisplayName(
                fallback: " ",
                name: "  Stereo  ",
                description: "Description",
                index: 1,
                kind: "Audio"
            ) == "Stereo"
        )
        #expect(
            PlayerSubtitlePolicy.mediaTrackDisplayName(
                fallback: nil,
                name: "",
                description: "  Commentary  ",
                index: 2,
                kind: "Subtitle"
            ) == "Commentary"
        )
        #expect(
            PlayerSubtitlePolicy.mediaTrackDisplayName(
                fallback: nil,
                name: nil,
                description: " ",
                index: 3,
                kind: "Subtitle"
            ) == "Subtitle 4"
        )
    }
}

@MainActor
@Suite("Windowed Find Subtitles")
struct PlayerWindowSubtitleCatalogTests {
    private var candidates: [PlayerSubtitleCatalogCandidate] {
        ["Night.en.CC", "Night.en", "Night.forced", "Night.SDH", "Night.commentary"].enumerated().map {
            .direct(Subtitle(id: String($0.offset), language: "en", fileName: $0.element + ".srt", url: "", format: .srt))
        }
    }

    #if os(visionOS)
    @Test(arguments: [false, true])
    func lastChoiceDistinguishesEqualLabelsWithoutImplyingTheFileIsLoaded(largest: Bool) throws {
        let rows = [32, 33].map { (number: Int) in
            PlayerSubtitleCatalogCandidate.direct(Subtitle(id: "copy-\(number)", language: "fr",
                fileName: "Night.Shift.S02E03.fr.srt", url: "", format: .srt, fileId: number))
        }
        let saved = PlayerTitlePreferences.Track(name: rows[1].subtitle.fileName, language: "fr", declaredRole: .main,
            catalogFingerprint: rows[1].playbackLibraryKey?.preferenceFingerprint)
        let last = PlayerSubtitlePolicy.lastChosenID(in: rows, savedTrack: saved)
        #expect(last == rows[1].id)
        #expect(PlayerSubtitlePolicy.lastChosenID(in: rows.reversed(), savedTrack: saved) == last)
        #expect(PlayerSubtitlePolicy.lastChosenID(in: [rows[0]], savedTrack: saved) == nil)
        #expect(PlayerSubtitlePolicy.lastChosenID(in: [rows[1]], savedTrack: saved.semanticChoice) == nil)
        #expect(PlayerSubtitlePolicy.lastChosenID(in: rows, savedTrack: nil) == nil)
        #expect(PlayerSubtitlePolicy.lastChosenID(in: rows + [rows[1]], savedTrack: saved) == nil)
        let roomRows = rows.map { row -> ImmersiveSubtitleCatalog.Result in
            let presentation = PlayerSubtitleCatalogResultPresentation(row.subtitle, isLastChoice: row.id == last)
            #expect(presentation.wrappingName.hasSuffix("fr.srt"))
            #expect(presentation.wrappingName.replacingOccurrences(of: "\u{200B}", with: "") == row.subtitle.fileName)
            return .init(id: row.id, name: presentation.name, detail: presentation.details.joined(separator: " · "),
                         role: presentation.role)
        }
        #expect(!roomRows[0].detail.contains("Last chosen"))
        #expect(roomRows[1].detail.hasPrefix("Last chosen · "))
        let room = ImmersiveSubtitleCatalog.Snapshot(scope: "Night Shift · S02E03", unavailableMessage: "",
            provider: .openSubtitles, language: .french, pendingSearch: nil, pendingDownload: nil,
            resultID: UUID(), results: largest ? Array(roomRows.reversed()) : roomRows, didSearch: true, message: nil)
        func render(_ content: some View, _ width: CGFloat, _ name: String) throws {
            let renderer = ImageRenderer(content: content.padding(20).frame(width: width).background(.black)
                .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large).environment(\.colorScheme, .dark))
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            #expect(image.size.width == width && image.size.height > 100)
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
                let path = URL(fileURLWithPath: output).appendingPathComponent("chosen-\(name)-\(largest ? "largest" : "standard").png")
                try #require(image.pngData()).write(to: path)
            }
        }
        try render(VStack(alignment: .leading, spacing: 18) {
            WindowSubtitleCatalogResults(candidates: rows, isDownloading: false) { row in
                PlayerSubtitleCatalogResultRow(subtitle: row.subtitle, isLoaded: false, isLastChoice: row.id == last)
            }
        }, largest ? 400 : 560, "window")
        try render(ImmersiveSubtitleCatalogView(snapshot: room, onAction: { _ in
            Issue.record("Rendering a choice must not fetch anything")
            return false
        }), 464, "room")
    }
    #endif

    @Test func typeFiltersKeepRankAndIdentityAndNeverHideASingleTypeCatalog() {
        func filtered(_ source: [PlayerSubtitleCatalogCandidate], by filter: SubtitleCatalogFilter)
            -> SubtitleCatalogResults<PlayerSubtitleCatalogCandidate> {
            SubtitleCatalogResults(source, filter: filter) { PlayerSubtitlePolicy.catalogTrackPreference(for: $0.subtitle).role }
        }
        let mixed = candidates
        let all = filtered(mixed, by: .all)
        #expect(all.rows.map(\.id) == mixed.map(\.id))
        #expect(all.counts == [.all: 5, .captions: 2, .dialogue: 1, .forced: 1, .other: 1])
        #expect(filtered(mixed, by: .captions).rows.map(\.id) == ["0", "3"])
        #expect(filtered(mixed, by: .dialogue).rows.map(\.id) == ["1"])
        #expect(filtered(mixed, by: .forced).rows.map(\.id) == ["2"])
        #expect(filtered(mixed, by: .other).rows.map(\.id) == ["4"])
        let noForced = filtered(Array(mixed.prefix(2)), by: .forced)
        #expect(noForced.selection == .all && noForced.rows.count == 2)
        let uniform = filtered([mixed[0], mixed[3]], by: .dialogue)
        #expect(uniform.selection == .all && uniform.counts.isEmpty)
        #expect(uniform.rows.map(\.id) == ["0", "3"])
        #expect(filtered([], by: .captions).counts.isEmpty)
    }

    @Test func aLateSearchCannotUpdateAReopenedPageOrAnotherSource() {
        let revision = UUID()
        let first = PlayerWindowSubtitleCatalogRoute(streamID: "movie", sourceRevision: revision)
        let reopened = PlayerWindowSubtitleCatalogRoute(streamID: "movie", sourceRevision: revision)
        #expect(first.owns(first, streamID: "movie", sourceRevision: revision, pickerIsShowing: true, allowsOnline: true))
        #expect(!first.owns(nil, streamID: "movie", sourceRevision: revision, pickerIsShowing: true, allowsOnline: true))
        #expect(!first.owns(reopened, streamID: "movie", sourceRevision: revision, pickerIsShowing: true, allowsOnline: true))
        #expect(!first.owns(first, streamID: "movie", sourceRevision: UUID(), pickerIsShowing: true, allowsOnline: true))
        #expect(!first.owns(first, streamID: "other", sourceRevision: revision, pickerIsShowing: true, allowsOnline: true))
        #expect(!first.owns(first, streamID: "movie", sourceRevision: revision, pickerIsShowing: false, allowsOnline: true))
        #expect(!first.owns(first, streamID: "movie", sourceRevision: revision, pickerIsShowing: true, allowsOnline: false))
    }

    #if os(visionOS)
    @Test(arguments: [false, true])
    func visibleFindEntryAndTargetSearchShowWithoutStartingAnyRequests(largest: Bool) throws {
        var actions = 0
        let width: CGFloat = largest ? 420 : 640
        let size: DynamicTypeSize = largest ? .accessibility5 : .large
        let entry = VStack(alignment: .leading, spacing: 16) {
            PlayerSubtitleSelectionSummary(selection: .track("English · SDH", .embedded), turnOff: { actions += 1 })
            Divider()
            PlayerFindSubtitlesEntry(provider: .openSubtitles, open: { actions += 1 })
        }
        let search = SubtitleCatalogSearchHeader(language: .constant(.french), scope: "Night Shift · S02E03",
            unavailableMessage: "Unavailable", provider: .yawfStream,
            isSearching: false, isDownloading: false, search: { actions += 1 })
        func capture(_ content: some View, name: String) throws {
            let renderer = ImageRenderer(content: content.padding(20).frame(width: width).background(.black)
                .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark))
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            #expect(image.size.width == width && image.size.height > 60)
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
                let path = URL(fileURLWithPath: output).appendingPathComponent("\(name)-\(largest ? "largest" : "standard").png")
                try #require(image.pngData()).write(to: path)
            }
        }
        try capture(entry, name: "find-entry")
        try capture(search, name: "find-catalog")
        let rows = Array(candidates.prefix(4))
        try capture(VStack(alignment: .leading, spacing: 16) {
            WindowSubtitleCatalogResults(candidates: rows, isDownloading: false) { candidate in
                Button { actions += 1 } label: {
                    PlayerSubtitleCatalogResultRow(subtitle: candidate.subtitle, isLoaded: candidate.id == "0")
                }
                .buttonStyle(.plain)
            }
        }, name: "find-all")
        let matches = SubtitleCatalogResults(rows, filter: .captions) {
            PlayerSubtitlePolicy.catalogTrackPreference(for: $0.subtitle).role
        }
        try capture(VStack(alignment: .leading, spacing: 16) {
            SubtitleCatalogFilterBar(results: matches) { _ in actions += 1 }
            ForEach(matches.rows) { candidate in
                PlayerSubtitleCatalogResultRow(subtitle: candidate.subtitle, isLoaded: candidate.id == "0")
            }
        }, name: "find-captions")
        #expect(actions == 0)
    }
    #endif
}
