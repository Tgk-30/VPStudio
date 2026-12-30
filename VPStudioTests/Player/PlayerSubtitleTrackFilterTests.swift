import Foundation
import Testing
#if os(visionOS)
import SwiftUI
#endif
@testable import VPStudio

@Suite("Subtitle track filtering")
struct PlayerSubtitleTrackFilterTests {
    private let english = Locale(identifier: "en_US")

    @Test func languageRegionAndRoleMustAllMatchTheSameTrack() {
        let query = PlayerTrackFilter("  ＰＴ-br  SDH  ", locale: english)
        #expect(query.matches(name: "Dialogue", language: "pt-BR", role: .sdh))
        #expect(!query.matches(name: "Dialogue", language: "pt-PT", role: .sdh))
        #expect(!query.matches(name: "Dialogue", language: "pt-BR", role: .forced))
        #expect(!query.matches(name: "Dialogue", language: "pt", role: .sdh))
        #expect(PlayerTrackFilter("portuguese brazil closed", locale: english)
            .matches(name: "Dialogue", language: "pt-BR", role: .sdh))
    }

    @Test func wordsMatchNamesLocalizedLanguagesAndCaptionTypes() {
        #expect(PlayerTrackFilter("Español narr", locale: english)
            .matches(name: "Espanol Narrativo", language: "es", role: nil))
        #expect(PlayerTrackFilter("japa forced", locale: english)
            .matches(name: "Signs and Songs", language: "ja", role: nil))
        #expect(PlayerTrackFilter("中文", locale: Locale(identifier: "zh_TW"))
            .matches(name: "", language: "zh-Hant", role: nil))
        #expect(!PlayerTrackFilter("forced", locale: english)
            .matches(name: "English Full", language: "en", role: .main))
        #expect(!PlayerTrackFilter("brazil", locale: english)
            .matches(name: "https://example.invalid/brazil.srt", language: "en", role: nil))
    }

    @Test func explicitRegionsAndScriptsCannotMatchAnotherVariantOrAnUnqualifiedTrack() {
        let portugal = PlayerTrackFilter("pt-PT", locale: english)
        #expect(portugal.matches(name: "Dialogue", language: "pt-PT", role: nil))
        #expect(!portugal.matches(name: "PT-PT", language: "pt-BR", role: nil))
        #expect(!portugal.matches(name: "Dialogue", language: "pt", role: nil))
        #expect(!portugal.matches(name: "PT-PT", language: nil, role: nil))
        #expect(PlayerTrackFilter("pt_BR forced", locale: english)
            .matches(name: "", language: "pt-BR", role: .forced))
        let traditional = PlayerTrackFilter("zh-Hant", locale: english)
        #expect(traditional.matches(name: "", language: "zh-TW", role: nil))
        #expect(!traditional.matches(name: "", language: "zh-Hans-CN", role: nil))
        #expect(PlayerTrackFilter("es-419", locale: english)
            .matches(name: "", language: "es-Latn-419", role: nil))
        #expect(PlayerTrackFilter("hi-tech", locale: english)
            .matches(name: "Hi-Tech Commentary", language: "en", role: nil))
    }

    @Test func emptyFilterAndPunctuationDoNotHideTracksAndInputIsBounded() {
        #expect(!PlayerTrackFilter("   - ", locale: english).isActive)
        #expect(PlayerTrackFilter("", locale: english).matches(name: "", language: nil, role: nil))
        let query = PlayerTrackFilter.boundedQuery(String(repeating: "🎞️", count: 10_000))
        #expect(query.unicodeScalars.count == PlayerTrackFilter.maximumQueryScalars)
    }

    @Test func windowedPickerFiltersVisibleInventoryButRetainsTrackActionsAndResetsWithSource() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"),
                                encoding: .utf8)
        let start = try #require(source.range(of: "private var subtitlePickerSheet:"))
        let end = try #require(source.range(of: "private var windowSubtitleCatalogPresentation:", range: start.upperBound..<source.endIndex))
        let sheet = source[start.lowerBound..<end.lowerBound]
        for inventory in ["videoTracks", "compatibilityTracks", "loadedTracks"] {
            #expect(sheet.contains("ForEach(\(inventory))"))
        }
        #expect(sheet.contains("filter.matches($0.bitmapSubtitlePreference)"))
        #expect(sheet.contains("PlayerSubtitleTrackRow(track: preference, isSelected: selected"))
        #expect(!sheet.contains("filter.matches(name:"))
        let summary = try #require(source.range(of: "private var subtitleSelectionPresentation:"))
        let accessibility = try #require(source.range(of: "private var subtitleAccessibilityValue:",
            range: summary.upperBound..<source.endIndex))
        #expect(source[summary.lowerBound..<accessibility.lowerBound].contains(".semanticTrack(track, .embedded)"))
        #expect(sheet.contains("if !engine.subtitleTracks.isEmpty {\n                Section(\"Loaded Track Tools\")"))
        #expect(sheet.contains("if trackCount == 0, !filter.isActive"))
        #expect(sheet.contains("isShowingSubtitleTools = false\n            isShowingSubtitleTiming = false"))
        #expect(sheet.contains("if trackCount >= PlayerTrackFilter.minimumTrackCount || !subtitleTrackQuery.isEmpty"))
        #expect(sheet.contains(".onChange(of: trackSourceRevision) { _, _ in\n            subtitleTrackQuery = \"\""))
        let close = try #require(source.range(of: "private func closeSubtitlePicker()"))
        #expect(source[close.lowerBound..<start.lowerBound].contains("subtitleTrackQuery = \"\""))
        let entry = try #require(sheet.range(of: "PlayerFindSubtitlesEntry("))
        let filter = try #require(sheet.range(of: "PlayerTrackSearch("))
        let rows = try #require(sheet.range(of: "ForEach(videoTracks)"))
        let loaded = try #require(sheet.range(of: "ForEach(loadedTracks)"))
        #expect(filter.lowerBound < rows.lowerBound && loaded.lowerBound < entry.lowerBound)
    }

    #if os(visionOS)
    @MainActor @Test(arguments: [false, true], [false, true])
    func emptyInventoryOnlyOffersAvailableWaysToAddCaptions(online: Bool, canImport: Bool) {
        let notice = PlayerSubtitleTrackEmptyNotice(canFindOnline: online, showsFileAction: canImport)
        #expect((notice.detail?.contains("online") == true) == online)
        #expect((notice.detail?.contains("subtitle file") == true) == canImport)
        #expect((notice.detail == nil) == (!online && !canImport))
    }

    @MainActor @Test(arguments: [false, true], [false, true])
    func rendersTheEmptyInventoryWithTheCurrentSubtitleState(online: Bool, largest: Bool) throws {
        let width: CGFloat = largest ? 360 : 570
        var actions = 0
        let view = VStack(alignment: .leading, spacing: 14) {
            PlayerSubtitleSelectionSummary(selection: .off, turnOff: { actions += 1 })
            Divider()
            PlayerSubtitleTrackEmptyNotice(canFindOnline: online, showsFileAction: true)
            if online {
                PlayerFindSubtitlesEntry(provider: .openSubtitles, open: { actions += 1 })
            }
        }
        .padding(20).frame(width: width, alignment: .leading)
        .background(.black)
        .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == width && image.size.height > 110 && actions == 0)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
            let name = "empty-\(online ? "online" : "local")-\(largest ? "largest" : "standard").png"
            try #require(image.pngData()).write(to: URL(fileURLWithPath: output).appendingPathComponent(name))
        }
    }

    @MainActor @Test func pgsRegionAndRoleReachTheRowFilterAndRememberedChoiceTogether() throws {
        func bitmap(_ id: Int32, language: String, forced: Bool, sdh: Bool) -> PlayerTitlePreferences.Track {
            NativeMediaRemuxProducer.Track(index: id, codec: .pgs,
                timeBase: .init(numerator: 1, denominator: 1000), language: language, title: "Dialogue",
                isDefault: false, isForced: forced, isAccessibilityCaption: sdh).bitmapSubtitlePreference
        }
        let portugal = bitmap(2, language: "pt-PT", forced: false, sdh: true)
        let brazil = bitmap(3, language: "pt_BR", forced: false, sdh: true)
        let forced = bitmap(4, language: "pt-BR", forced: true, sdh: false)
        #expect(portugal.language == brazil.language)
        let filter = PlayerTrackFilter("pt-BR SDH", locale: english)
        #expect([portugal, brazil, forced].filter(filter.matches) == [brazil])
        let title = PlayerTrackNamePolicy.subtitleTitle(brazil)
        let variant = try #require(PlayerTrackNamePolicy.qualifiedLanguageLabel("pt-BR"))
        #expect(title.contains(variant) && title.contains("Accessibility captions"))
        #expect(PlayerTrackNamePolicy.subtitleTitle(portugal) != title)
        let row = PlayerSubtitleTrackRow(track: brazil, isSelected: true)
        #expect(row.language == "pt-BR" && row.role == .sdh && row.isSelected)
        let selected = PlayerSubtitleSelectionPresentation.semanticTrack(brazil, .embedded)
        #expect(selected.displayTitle == "Dialogue" && selected.title == title)
        #expect(selected.displayDetail?.contains(variant) == true)
        #expect(selected.displayDetail?.contains("Accessibility captions") == true)
        #expect(selected.displayDetail?.contains("Embedded track") == true)
        let stored = PlayerTitlePreferences(subtitle: brazil)
        let restored = try #require(PlayerTitlePreferences.decode(stored.encoded).forEpisodeContinuation.subtitle)
        #expect(restored.matchingIndex(in: [portugal, forced, brazil]) == 2)
        #expect(restored.matchingIndex(in: [portugal, forced]) == nil)
    }

    @MainActor @Test(arguments: [false, true], [false, true])
    func rendersTheFilterTogetherWithSelection(matches: Bool, largest: Bool) throws {
        let width: CGFloat = largest ? 420 : 640
        let size: DynamicTypeSize = largest ? .accessibility5 : .large
        let query = matches ? "English SDH" : "Portuguese Forced"
        var selections = 0
        let view = VStack(alignment: .leading, spacing: 14) {
            PlayerSubtitleSelectionSummary(selection: .track("English · SDH", .embedded), turnOff: { selections += 1 })
            Divider()
            PlayerTrackSearch(query: .constant(query), matchingCount: matches ? 1 : 0, trackCount: 8)
            if matches {
                Text("From This Video").font(.headline)
                PlayerSubtitleTrackRow(name: "English", language: "en", isSelected: true, role: .sdh, status: nil)
            }
        }
        .padding(20).frame(width: width, alignment: .leading)
        .background(.black)
        .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == width && image.size.height > 140)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
            let label = matches ? "match" : "no-match"
            let path = URL(fileURLWithPath: output).appendingPathComponent("\(label)-\(largest ? "largest" : "standard").png")
            try #require(image.pngData()).write(to: path)
        }
        #expect(selections == 0)
    }
    #endif
}

@Suite("Windowed audio track filtering")
struct PlayerAudioTrackFilterTests {
    private let english = Locale(identifier: "en_US")
    private let tracks: [PlayerTitlePreferences.Track] = [
        .init(name: "Dialogue", language: "pt-BR"),
        .init(name: "Dialogue", language: "pt-PT"),
        .init(name: "English", language: "en"),
        .init(name: "English", language: "en", declaredRole: .audioDescription),
        .init(name: "English", language: "en", declaredRole: .enhancedDialogue),
        .init(name: "English [AD]", language: "en"),
        .init(name: "Director Commentary", language: "en"),
        .init(name: "Dialogue", language: "ja")
    ]

    @Test func findsTheRequestedRegionAndAudioRoleWithoutSubstitutingATrack() {
        let cases: [(String, [Int])] = [
            ("pt-PT", [1]), ("pt_BR", [0]), ("english audio description", [3, 5]),
            ("en DVS", [3, 5]), ("english speech", [4]), ("director commentary", [6]),
            ("japanese", [7]), ("Portuguese Description", []), ("German", [])
        ]
        for (query, expected) in cases {
            let result = PlayerAudioTrackMenuProjection(tracks: tracks, selectedIndex: 2, query: query, locale: english)
            #expect(result.showsFilter)
            #expect(result.matchingIndices == expected, "Incorrect matches for \(query)")
            #expect(result.pinnedCurrentIndex == 2)
        }
    }

    @Test func currentTrackDoesNotAppearTwiceAndClearingRestoresSourceOrder() {
        let matching = PlayerAudioTrackMenuProjection(tracks: tracks, selectedIndex: 3, query: "description", locale: english)
        #expect(matching.matchingIndices == [3, 5])
        #expect(matching.pinnedCurrentIndex == nil)
        let cleared = PlayerAudioTrackMenuProjection(tracks: tracks, selectedIndex: 3, query: "", locale: english)
        #expect(cleared.matchingIndices == Array(tracks.indices))
        #expect(cleared.pinnedCurrentIndex == nil)
    }

    @Test func shortMenusStaySimpleButAnExistingQueryCanAlwaysBeCleared() {
        let short = Array(tracks.prefix(2))
        let initial = PlayerAudioTrackMenuProjection(tracks: short, selectedIndex: nil, query: "", locale: english)
        #expect(!initial.showsFilter)
        #expect(initial.matchingIndices == [0, 1])
        let refreshed = PlayerAudioTrackMenuProjection(tracks: short, selectedIndex: 7, query: "en", locale: english)
        #expect(refreshed.showsFilter)
        #expect(refreshed.matchingIndices.isEmpty)
        #expect(refreshed.pinnedCurrentIndex == nil)
    }

    @Test func audioSheetRetainsSourceOwnedActionsTimingAndRefreshWhileResettingSearch() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"),
                                encoding: .utf8)
        let options = try #require(source.range(of: "private var audioPickerOptions:"))
        let audio = source[options.lowerBound...]
        let sheet = try #require(audio.range(of: "private var audioPickerSheet:"))
        let rows = audio[..<sheet.lowerBound]
        #expect(rows.contains(".native(track.id), track: track.audioPreference"))
        #expect(rows.contains("if selectAVAudio(track)"))
        #expect(rows.contains("guard let choice = ksAudioChoices[track.id]"))
        #expect(rows.contains("if selectEngineAudio(track, choice: choice)"))
        let end = try #require(audio.range(of: "\n    private ", range: sheet.upperBound..<audio.endIndex))
        let body = audio[sheet.lowerBound..<end.lowerBound]
        #expect(body.contains("PlayerAudioTrackMenu(query: $audioTrackQuery, options: options)"))
        #expect(body.contains("refreshCurrentMediaTrackOptions()"))
        #expect(body.contains("Section(\"Audio Timing\")"))
        #expect(body.contains(".onChange(of: trackSourceRevision) { _, _ in\n            audioTrackQuery = \"\""))
        #expect(source.contains(".onChange(of: isShowingAudioPicker) { _, isPresented in\n            if !isPresented { audioTrackQuery = \"\" }"))
    }

    #if os(visionOS)
    @MainActor @Test(arguments: ["pt-PT", "English Description", "Korean"], [false, true])
    func rendersMatchesOrKeepsTheCurrentTrackAndClear(matches: String, largest: Bool) throws {
        let width: CGFloat = largest ? 420 : 520
        let size: DynamicTypeSize = largest ? .accessibility5 : .large
        var activations = 0
        let menuOptions = tracks.enumerated().map { index, track in
            PlayerAudioTrackMenu.Option(
                id: .compatibility(index), track: track, isSelected: index == 2, select: { activations += 1 }
            )
        }
        let view = VStack(alignment: .leading, spacing: 14) {
            Text("Audio").font(.title2.bold())
            PlayerAudioTrackMenu(query: .constant(matches), options: menuOptions)
        }
        .padding(20).frame(width: width, alignment: .leading)
        .background(.black)
        .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == width && image.size.height > 140)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_QUIET_AUDIO_FILTER_OUTPUT"] {
            let label = matches.replacingOccurrences(of: " ", with: "-")
            let path = URL(fileURLWithPath: output).appendingPathComponent("audio-filter-\(label)-\(largest ? "largest" : "standard").png")
            try #require(image.pngData()).write(to: path)
        }
        #expect(activations == 0)
    }
    #endif
}
