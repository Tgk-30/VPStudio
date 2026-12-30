#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

@Suite("Track choices · label layout")
@MainActor
struct PlayerTrackLabelTests {
    typealias Track = PlayerTitlePreferences.Track

    @Test func languageCodesMatchAcrossFileAndTrackWithoutRepeatingTheName() {
        let locale = Locale(identifier: "en_US")
        #expect(PlayerTrackNamePolicy.displayName("eng", language: "en", locale: locale) == "English")
        #expect(PlayerTrackNamePolicy.displayName("fra", language: "fr", locale: locale) == "French")
        #expect(PlayerTrackNamePolicy.displayName("Signs & Songs", language: "en", locale: locale) == "Signs & Songs")
        #expect(PlayerTrackNamePolicy.displayName("fra", language: "en", locale: locale) == "fra")
        let title = PlayerTrackNamePolicy.subtitleTitle("eng", language: "en")
        #expect(PlayerTrackNamePolicy.subtitleDetails(language: "en", role: .main, title: title).isEmpty)
        #expect(PlayerTrackNamePolicy.subtitleDetails(language: "en", role: .forced, title: title) == ["Forced subtitles"])
    }

    // Detached menu metadata only. No session, media file or player.
    @Test func duplicateLabelsUseTheSavedCountOnlyWithinTheExactEdition() throws {
        let selected = Track(name: "Original", language: "fr-CA", sourceChannelCount: 6)
        let saved = PlayerTitlePreferences(audio: selected)
        let choice = try #require(PlayerTitlePreferences.decode(saved.encoded).forEpisodeContinuation.audio)
        let pair = Track(name: "Original", language: "fr-CA", sourceChannelCount: 2)
        let unknown = Track(name: "Original", language: "fr-CA")
        let other = Track(name: "Dub", language: "fr-CA", sourceChannelCount: 6)
        let descriptive = Track(name: "Original", language: "fr-CA", declaredRole: .audioDescription,
                                sourceChannelCount: 6)
        let differentRegion = Track(name: "Original", language: "fr-FR", sourceChannelCount: 6)
        #expect(choice == selected)
        #expect(choice.matchingIndex(in: [other, pair, descriptive, selected, differentRegion]) == 3)
        #expect(choice.matchingIndex(in: [selected, pair]) == 0)
        #expect(choice.matchingIndex(in: [pair, selected]) == 1)
        #expect(choice.matchingIndex(in: [descriptive, differentRegion]) == nil)
        #expect(choice.matchingIndex(in: [pair, unknown, other]) == nil)
        #expect(choice.matchingIndex(in: [selected, selected, pair]) == nil)
        #expect(unknown.matchingIndex(in: [pair, selected]) == nil)
    }

    @Test func olderChoicesAndUncertainLabelsStayNeutral() throws {
        let older = try #require(PlayerTitlePreferences.decode(#"{"audio":{"name":"English","language":"en"}}"#).audio)
        #expect(older.sourceChannelCount == nil)
        #expect(PlayerTrackNamePolicy.audioLabel(older) == "English")
        for n in [-1, 0, 65, Int.max] {
            let invalid = Track(name: "English", language: "en", sourceChannelCount: n)
            #expect(invalid == older)
            #expect(PlayerTrackNamePolicy.channelLabel(invalid) == nil)
        }
        let captions = Track(name: "English", language: "en", sourceChannelCount: 6)
        #expect(PlayerTitlePreferences(subtitle: captions).normalized.subtitle == older)
        let mono = Track(name: "Main", language: nil, sourceChannelCount: 1)
        #expect(PlayerTrackNamePolicy.channelLabel(mono) == "1 channel")
    }

    @Test func aBadgeRequiresAgreementAcrossAllReportedEditions() {
        let agreement = { (values: [Int?]) in PlayerNativeAudioPolicy.consistentChannelCount(values) }
        #expect(agreement([]) == nil)
        #expect(agreement([2]) == 2)
        #expect(agreement([6, 6, 6]) == 6)
        #expect(agreement([6, 2]) == nil)
        #expect(agreement([6, nil]) == nil)
        #expect(agreement([nil, 6]) == nil)
        #expect(agreement([0]) == nil)
        #expect(agreement([65]) == nil)
    }

    @Test func languagePrefixesDoNotMatchUnrelatedChannelBadges() {
        let tracks = ["English", "Chinese", "French", "Malay", "Japanese", "German"].map {
            Track(name: $0, language: nil, sourceChannelCount: 6)
        }
        let locale = Locale(identifier: "en_US")
        for (query, expected) in [("c", [1]), ("ch", [1]), ("cha", []), ("channel", []), ("m", [3])] {
            let list = PlayerAudioTrackMenuProjection(tracks: tracks, selectedIndex: 0, query: query, locale: locale)
            #expect(list.matchingIndices == expected, "Unexpected channel badge match for \(query)")
        }
        for query in ["6", "6ch", "6 ch", "6 channels", "multichannel"] {
            #expect(PlayerTrackFilter(query, locale: locale).matches(tracks[0]))
        }
    }

    @Test func channelSearchUsesTheCountNotANumericPrefixOrEditionNumber() {
        let wide = Track(name: "English", language: "en", sourceChannelCount: 16)
        let numbered = Track(name: "Edition 1", language: "en", sourceChannelCount: 6)
        let single = Track(name: "English", language: "en", sourceChannelCount: 1)
        for query in ["1 channel", "1 ch", "1CH"] {
            let filter = PlayerTrackFilter(query, locale: Locale(identifier: "en_US"))
            #expect(!filter.matches(wide))
            #expect(!filter.matches(numbered))
            #expect(filter.matches(single))
        }
        #expect(PlayerTrackFilter("Edition 1 6ch").matches(numbered))
        #expect(PlayerTrackFilter("16 channels").matches(wide))
    }

    @Test func searchAndSpokenLabelsDescribeTheSourceNotTheSpeakers() {
        let tracks: [Track] = [
            .init(name: "English", language: "en", sourceChannelCount: 2),
            .init(name: "English", language: "en", sourceChannelCount: 6),
            .init(name: "English", language: "en", declaredRole: .audioDescription, sourceChannelCount: 6),
            .init(name: "French", language: "fr", sourceChannelCount: 8),
            .init(name: "Original", language: "ja"),
            .init(name: "French", language: "fr", sourceChannelCount: 2)
        ]
        let locale = Locale(identifier: "en_US")
        let list = PlayerAudioTrackMenuProjection(tracks: tracks, selectedIndex: 0,
            query: "English 6ch", locale: locale)
        #expect(list.showsFilter && list.pinnedCurrentIndex == 0)
        #expect(list.matchingIndices == [1, 2])
        #expect(PlayerTrackFilter("multichannel description", locale: locale).matches(tracks[2]))
        #expect(PlayerTrackFilter("French 8 channels", locale: locale).matches(tracks[3]))
        #expect(!PlayerTrackFilter("multichannel", locale: locale).matches(tracks[0]))
        #expect(!PlayerTrackFilter("channels", locale: locale).matches(tracks[4]))
        #expect(PlayerTrackNamePolicy.audioLabel(tracks[1]) == "English, Source: 6 channels")
        #expect(PlayerTrackNamePolicy.audioLabel(tracks[2]) == "English, Audio Description, Source: 6 channels")
        #expect(!PlayerTrackFilter("5.1", locale: locale).matches(tracks[1]))
        #expect(!PlayerTrackFilter("Atmos", locale: locale).matches(tracks[3]))
    }

    @Test func renderChoices() throws {
        let output = ProcessInfo.processInfo.environment["VPSTUDIO_TRACK_LABEL_OUT"]
        let tracks: [Track] = [
            .init(name: "English", language: "en", sourceChannelCount: 2),
            .init(name: "English", language: "en", sourceChannelCount: 6),
            .init(name: "English", language: "en", declaredRole: .audioDescription, sourceChannelCount: 6),
            .init(name: "Commentary", language: "es-MX")
        ]
        for (id, width, size) in [("regular", 500, DynamicTypeSize.large),
                                  ("room", 348, .large), ("largest", 348, .accessibility5)] {
            let content = VStack(spacing: 6) {
                ForEach(tracks.indices, id: \.self) { index in
                    PlayerAudioTrackRow(track: tracks[index], isSelected: index == 1)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(.white.opacity(index == 1 ? 0.16 : 0.08),
                                    in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .padding(14).frame(width: CGFloat(width)).background(VPColor.abyss)
            .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size)
            let text = SwiftUIViewDiagnosticHost.accessibleText(content)
            #expect(text.prefix(2).map { $0 } == ["English, Source: 2 channels", "English, Source: 6 channels"], "\(text)")
            let renderer = ImageRenderer(content: content)
            renderer.scale = 1
            let image = try #require(renderer.cgImage)
            #expect(image.width == width && image.height > 240)
            guard let output else { continue }
            let data = try #require(UIImage(cgImage: image).pngData())
            try data.write(to: URL(fileURLWithPath: output, isDirectory: true).appending(path: id + ".png"))
        }
    }
}
#endif
