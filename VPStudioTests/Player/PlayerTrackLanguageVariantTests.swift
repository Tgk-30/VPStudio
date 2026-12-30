import AVFoundation
import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Player track language variants")
struct PlayerTrackLanguageVariantTests {
    private typealias Track = PlayerTitlePreferences.Track

    @Test(arguments: [("por_BR", "pt-PT"), ("zh_Hant", "zh-Hans"), ("es-419", "es-ES")])
    func explicitChoiceSurvivesStorageAndEpisodeContinuation(chosen: String, other: String) throws {
        let saved = PlayerTitlePreferences(subtitlesOff: false,
            subtitle: .init(name: "Dialogue", language: chosen))
        let restored = try #require(PlayerTitlePreferences.decode(saved.encoded).forEpisodeContinuation.subtitle)
        let intended = Track(name: "Dialogue", language: chosen)
        let wrong = Track(name: "Dialogue", language: other)
        #expect(restored.matchingIndex(in: [wrong, intended]) == 1)
        #expect(restored.matchingIndex(in: [wrong]) == nil)
        #expect(PlayerNativeSubtitlePolicy.matchingIndex(for: restored, in: [wrong]) == nil)
        #expect(PlayerNativeSubtitlePolicy.matchingIndex(for: restored, in: [wrong, intended]) == 1)
    }

    @Test func suppressingAnUnavailableNativeVariantDoesNotConsumeTheSavedSelection() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"),
                                encoding: .utf8)
        let refresh = try #require(source.range(of: "private func refreshAVMediaOptions("))
        let suppression = try #require(source.range(of: "PlayerNativeSubtitlePolicy.suppressUnavailableAutomaticVariant(",
                                                    range: refresh.upperBound..<source.endIndex))
        let fallback = try #require(source.range(of: "let usesLanguageFallback", range: suppression.upperBound..<source.endIndex))
        #expect(!source[suppression.lowerBound..<fallback.lowerBound].contains("restoredTitleSubtitlePlayerID ="))
        let restore = try #require(source.range(of: "private func restoreTitleSubtitlePreference("))
        let selection = try #require(source.range(of: "guard selectAVSubtitle(avSubtitleOptions[index]) else { return }",
                                                  range: restore.upperBound..<source.endIndex))
        let reconcile = try #require(source.range(of: "private func reconcileNativeSubtitleRestoration("))
        #expect(source[selection.upperBound..<reconcile.lowerBound].contains("restoredTitleSubtitlePlayerID = playerID"))
        let preserve = try #require(source.range(of: "private func preserveExplicitNativeSubtitleSelection("))
        let ownership = source[preserve.lowerBound..<restore.lowerBound]
        #expect(ownership.contains("!windowedSubtitleControlsAvailable"))
        #expect(ownership.contains("nativeTrackInventory.ownsPublishedOptions(item: item)"))
        #expect(ownership.contains("!item.currentMediaSelection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: group)"))
        #expect(!ownership.contains("titlePlaybackPreferences.subtitle ="))
        #expect(source.contains("preserveExplicitNativeSubtitleSelection()\n        restoreTitleSubtitlePreference("))
    }

    @Test func languageDefaultsRespectScriptAndCaptionRole() {
        let captions: [Track] = [
            .init(name: "Dialogue", language: "zh-Hans"),
            .init(name: "Dialogue", language: "zh-Hant-TW", declaredRole: .sdh),
            .init(name: "Dialogue", language: "zh-Hant-TW"),
            .init(name: "Dialogue", language: "zh-Hant", declaredRole: .forced)
        ]
        #expect(Track.preferredIndex(in: captions, languages: ["zh-Hant"]) == 2)
        #expect(Track.preferredIndex(in: captions, languages: ["zh-Hant"], prefersSDH: true) == 1)
        #expect(Track.preferredIndex(in: captions, languages: ["zh-Hant-HK"]) == nil)
        #expect(Track.preferredIndex(in: captions, languages: ["zh"]) == 0)
    }

    @Test func chineseScriptPreferenceAlsoFindsCommonRegionOnlyTags() {
        let tracks = ["zh-CN", "zh-TW", "zh-Hant-HK"].map { Track(name: "Dialogue", language: $0) }
        #expect(Track.preferredIndex(in: tracks, languages: ["zh-Hant"]) == 1)
        #expect(Track.preferredIndex(in: tracks, languages: ["zh-Hant-TW"]) == 1)
        #expect(Track.preferredIndex(in: tracks, languages: ["zh-Hans"]) == 0)
        #expect(Track.preferredIndex(in: Array(tracks.prefix(1)), languages: ["zh-Hant"]) == nil)
    }

    @Test func genericLegacyChoiceStillRequiresAnUnambiguousMatch() throws {
        let saved = try #require(PlayerTitlePreferences.decode(
            #"{"subtitle":{"name":"Portuguese","language":"por"}}"#).subtitle)
        let europe = Track(name: "Portuguese", language: "pt-PT")
        let brazil = Track(name: "Portuguese", language: "pt-BR")
        #expect(saved.matchingIndex(in: [europe]) == 0)
        #expect(saved.matchingIndex(in: [europe, brazil]) == nil)
        #expect(saved.matchingIndex(in: [.init(name: "Portuguese SDH", language: "pt-BR")]) == nil)
    }

    @Test func qualifiedChoicesRequireMatchingIdentityAndRole() {
        let saved = Track(name: "Dialogue", language: "por_BR")
        let generic = Track(name: "Dialogue", language: "pt")
        let forced = Track(name: "Dialogue", language: "pt-BR", declaredRole: .forced)
        let same = Track(name: "Dialogue", language: "PT-br")
        let moreSpecific = Track(name: "Dialogue", language: "pt-Latn-BR")
        #expect(saved.preferredLanguageIdentifier == "pt-BR")
        #expect(PlayerNativeSubtitlePolicy.matchingIndex(for: saved, in: [generic, forced]) == nil)
        #expect(saved.matchingIndex(in: [moreSpecific, same, generic]) == 1)
        #expect(saved.matchingIndex(in: [moreSpecific]) == 0)
        #expect(saved.matchingIndex(in: [same, same]) == nil)
        #expect(Track.preferredIndex(in: [forced, generic], languages: ["pt-BR"]) == 1)
    }

    @Test func languageIdentifierRetainsAuthoredInformationWithoutStoringUnsafeSuffixes() {
        #expect(Track.languageIdentifier(authored: "por", locale: "pt_BR") == "pt-BR")
        #expect(Track.languageIdentifier(authored: "zh-Hant-TW", locale: "zh") == "zh-Hant-TW")
        #expect(Track.languageIdentifier(authored: "zh-Hant", locale: "zh_Hans") == "zh-Hant")
        #expect(Track.languageIdentifier(authored: "und", locale: "pt_BR") == "pt-BR")
        for raw in ["pt://no", "pt-BR?key=value", "pt-BR-x-secret", "zh--Hant", "en-US-" + String(repeating: "a", count: 80)] {
            let saved = PlayerTitlePreferences(subtitle: .init(name: "Dialogue", language: raw))
            #expect(saved.subtitle?.preferredLanguageIdentifier == nil)
            #expect(!(saved.encoded ?? "").contains(raw))
        }
        let inconsistent = #"{"subtitle":{"name":"Dialogue","language":"en","languageTag":"pt-BR"}}"#
        #expect(PlayerTitlePreferences.decode(inconsistent).subtitle?.preferredLanguageIdentifier == "en")
    }

    @Test func aProviderResultNeedsTheActualSavedVariantEvenWhenTheFileNamesMatch() {
        let choice = Track(name: "captions.srt", language: "pt-BR")
        func entry(id: String, language: String) -> Subtitle {
            .init(id: id, language: language, fileName: "captions.srt", url: "", format: .srt)
        }
        let generic = entry(id: "unknown-region", language: "pt")
        let other = entry(id: "portugal", language: "pt-PT")
        let exact = entry(id: "brazil", language: "pt-BR")
        #expect(PlayerSubtitlePolicy.savedCatalogMatch(in: [other, generic], savedTrack: choice, subtitle: { $0 }) == nil)
        #expect(PlayerSubtitlePolicy.savedCatalogMatch(in: [other, generic, exact], savedTrack: choice, subtitle: { $0 })?.id == "brazil")
    }

    #if os(visionOS)
    @MainActor
    @Test func closedItemCanRestoreTheCorrectAuthoredNativeRendition() async throws {
        let source = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/NativeMedia/WatchTogetherSilent.mp4")
        let session = try NativeMediaVODSession(container: .isoBaseMedia, maximumVideoLookahead: 0) { _ in
            try NativeMediaFileReader(url: source)
        }
        defer { session.stop() }
        _ = try await session.start()
        let master = String(decoding: try await session.resource(.master), as: UTF8.self)
        let captions = master.split(separator: "\n").filter { $0.hasPrefix("#EXT-X-MEDIA:TYPE=SUBTITLES") }
        try #require(captions.count == 2)
        try #require(!master.contains("#EXT-X-MEDIA:TYPE=AUDIO"))
        // Keep the authored renditions and video. Only relabel the languages
        // in the test master so AVFoundation exposes real region metadata.
        let fixture = Data(master.replacingOccurrences(of: "LANGUAGE=\"en\"", with: "LANGUAGE=\"pt-PT\"")
            .replacingOccurrences(of: "LANGUAGE=\"fr\"", with: "LANGUAGE=\"pt-BR\"").utf8)
        let server = try NativeMediaLoopbackServer { resource in
            if resource == .master { return fixture }
            return try await session.resource(resource)
        }
        defer { server.stop() }
        let endpoint = try await server.start()
        func snapshot() async throws -> (AVPlayerItem, AVMediaSelectionGroup, [AVMediaSelectionOption]) {
            let item = AVPlayerItem(url: endpoint)
            let group = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
            let portugal = try #require(group.options.first { $0.extendedLanguageTag == "pt-PT" })
            let brazil = try #require(group.options.first { $0.extendedLanguageTag == "pt-BR" })
            return (item, group, [portugal, brazil])
        }
        func description(_ option: AVMediaSelectionOption) -> Track {
            // Same name as can happen with authored titles or localization.
            PlayerNativeSubtitlePolicy.track(for: option, name: "Portuguese", language: "pt")
        }
        let savedPreference: String?
        do {
            let (item, group, options) = try await snapshot()
            let fromSystem = PlayerSubtitlePolicy.automaticSubtitleLanguageCodes(
                configuredLanguageSetting: "pt-PT", systemPreferredLanguages: ["pt_BR"], closedCaptioningEnabled: true)
            let preferred = try #require(PlayerNativeDefaultSubtitlePolicy.startupIndex(
                preferences: .empty, candidates: options.map(description), languages: fromSystem,
                usesAutomaticSelection: true, prefersSDH: true))
            item.select(options[preferred], in: group)
            #expect(item.currentMediaSelection.selectedMediaOption(in: group)?.extendedLanguageTag == "pt-BR")
            item.select(options[1], in: group)
            let selected = try #require(item.currentMediaSelection.selectedMediaOption(in: group))
            try #require(selected == options[1])
            savedPreference = PlayerTitlePreferences(subtitlesOff: false, subtitle: description(selected)).encoded
        }
        let (replacement, group, options) = try await snapshot()
        let player = AVPlayer(playerItem: replacement)
        let ready = ContinuousClock.now + .seconds(10)
        while replacement.status != .readyToPlay, ContinuousClock.now < ready { try await Task.sleep(for: .milliseconds(20)) }
        try #require(replacement.status == .readyToPlay)
        defer { player.replaceCurrentItem(with: nil) }
        let restored = try #require(PlayerTitlePreferences.decode(savedPreference).subtitle)
        // Simulate a partial menu snapshot from the real native group, then
        // hydrate the exact variant without replacing the player or item.
        replacement.selectMediaOptionAutomatically(in: group)
        let incomplete = [description(options[0])]
        #expect(PlayerNativeSubtitlePolicy.matchingIndex(for: restored, in: incomplete) == nil)
        let suppressedWhilePending = PlayerNativeSubtitlePolicy.suppressUnavailableAutomaticVariant(
            saved: restored, candidates: incomplete, item: replacement, group: group)
        #expect(suppressedWhilePending)
        #expect(replacement.currentMediaSelection.selectedMediaOption(in: group) == nil)
        // The item is loaded, so AVFoundation has had its chance to choose.
        // What matters is that no other variant appears after it was cleared.
        try await Task.sleep(for: .milliseconds(500))
        #expect(replacement.currentMediaSelection.selectedMediaOption(in: group) == nil)
        let index = try #require(PlayerNativeSubtitlePolicy.matchingIndex(for: restored, in: options.map(description)))
        replacement.select(options[index], in: group)
        let selected = try #require(replacement.currentMediaSelection.selectedMediaOption(in: group))
        #expect(selected.extendedLanguageTag == "pt-BR" && player.currentItem === replacement && player.rate == 0)
        let frenchLine = try #require(captions.first { $0.contains("LANGUAGE=\"fr\"") })
        let track = try #require(frenchLine.components(separatedBy: "URI=\"").last?.split(separator: "/").first)
        let cueURL = try #require(URL(string: "\(track)/s0.vtt", relativeTo: endpoint)?.absoluteURL)
        let (bytes, _) = try await URLSession.shared.data(from: cueURL)
        let text = String(decoding: bytes, as: UTF8.self)
        #expect(text.contains("Sous-titres français indépendants"))
        #expect(!text.contains("Independent English captions"))

        let unavailable = Track(name: "Portuguese", language: "pt-AO")
        let appliedOverUserChoice = PlayerNativeSubtitlePolicy.suppressUnavailableAutomaticVariant(
            saved: unavailable, candidates: options.map(description), item: replacement, group: group)
        #expect(!appliedOverUserChoice)
        #expect(replacement.currentMediaSelection.selectedMediaOption(in: group) == selected)
        let (automatic, automaticGroup, automaticOptions) = try await snapshot()
        automatic.selectMediaOptionAutomatically(in: automaticGroup)
        let suppressedAutomaticFallback = PlayerNativeSubtitlePolicy.suppressUnavailableAutomaticVariant(
            saved: unavailable, candidates: automaticOptions.map(description), item: automatic, group: automaticGroup)
        #expect(suppressedAutomaticFallback)
        #expect(automatic.currentMediaSelection.selectedMediaOption(in: automaticGroup) == nil)
    }

    @MainActor
    @Test(arguments: [false, true])
    func duplicateAuthoredNamesHaveReadableVariantLabels(largest: Bool) throws {
        let locale = Locale(identifier: "en_US")
        let brazil = try #require(PlayerTrackNamePolicy.qualifiedLanguageLabel("pt-BR", locale: locale))
        let portugal = try #require(PlayerTrackNamePolicy.qualifiedLanguageLabel("pt-PT", locale: locale))
        #expect(brazil != portugal && brazil.contains("Brazil") && portugal.contains("Portugal"))
        #expect(PlayerTrackNamePolicy.subtitleTitle("Dialogue", language: "pt-BR")
            != PlayerTrackNamePolicy.subtitleTitle("Dialogue", language: "pt-PT"))
        let renderer = ImageRenderer(content: VStack(spacing: 16) {
            PlayerSubtitleTrackRow(name: "Dialogue", language: "pt-BR", isSelected: true, role: .sdh, status: nil)
            Divider()
            PlayerSubtitleTrackRow(name: "Dialogue", language: "pt-PT", isSelected: false, role: nil, status: nil)
        }
        .padding(20)
        .frame(width: 320)
        .background(.black)
        .environment(\.colorScheme, .dark)
        .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large))
        renderer.scale = 2
        let picture = try #require(renderer.uiImage)
        #expect(picture.size.width == 320 && picture.size.height >= 100)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
            let png = try #require(picture.pngData())
            try png.write(to: URL(fileURLWithPath: output)
                .appendingPathComponent(largest ? "variants-largest.png" : "variants-standard.png"))
        }
    }
    #endif
}
