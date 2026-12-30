import AVFoundation
import SwiftUI
import Testing
@testable import VPStudio

@MainActor
@Suite("Native track inventory ownership")
struct PlayerNativeTrackInventoryTests {
    @Test func automaticMixPrefersVerifiedMultichannelOnlyWithinTheChosenEdition() {
        typealias Track = PlayerTitlePreferences.Track
        let candidates: [(id: String, track: Track)] = [
            ("two", .init(name: "Original (Stereo)", language: "pt-BR", sourceChannelCount: 2)),
            ("dub", .init(name: "Original (7.1)", language: "pt-PT", sourceChannelCount: 8)),
            ("cut", .init(name: "Extended", language: "pt-BR", sourceChannelCount: 8)),
            ("description", .init(name: "Original", language: "pt-BR", declaredRole: .audioDescription, sourceChannelCount: 6)),
            ("unverified", .init(name: "Original (7.1)", language: "pt-BR")),
            ("six", .init(name: "Original 5.1", language: "pt-BR", sourceChannelCount: 6)),
            ("eight", .init(name: "Original", language: "pt-BR", sourceChannelCount: 8))
        ]
        let tracks = candidates.map(\.track)
        #expect(Track.preferredAudioIndex(in: tracks, languages: ["pt-BR"]) == 5)
        #expect(Track.preferredAudioIndex(in: Array(tracks.prefix(5)), languages: ["pt-BR"]) == 0)
        #expect(Track.automaticMix(in: tracks, startingAt: 4) == 4)
        #expect(Track.automaticMix(in: tracks, startingAt: 6) == 6)
        let initial = PlayerNativeAudioPolicy.selectionPlan(currentIndex: 0, candidates: candidates,
            languages: ["pt-BR"], prefersConfiguredLanguage: true, preferredCharacteristics: [])
        #expect(initial.selectedID == "six" && initial.autoSelectIndex == 5)
        let manual = PlayerNativeAudioPolicy.selectionPlan(currentIndex: 0, candidates: candidates,
            languages: ["pt-BR"], prefersConfiguredLanguage: true, preferredCharacteristics: [], allowsAutomaticMix: false)
        #expect(manual.selectedID == "two" && manual.autoSelectIndex == nil)
        let saved = PlayerNativeAudioPolicy.selectionPlan(currentIndex: 5, candidates: candidates,
            languages: ["pt-BR"], prefersConfiguredLanguage: true, preferredCharacteristics: [], savedTrack: tracks[0])
        #expect(saved.selectedID == "two" && saved.autoSelectIndex == 0)
        let accessible = PlayerNativeAudioPolicy.selectionPlan(currentIndex: 0, candidates: candidates,
            languages: ["pt-BR"], prefersConfiguredLanguage: true, preferredCharacteristics: [.describesVideoForAccessibility])
        #expect(accessible.selectedID == "description" && accessible.autoSelectIndex == 3)
        let refresh = PlayerNativeAudioPolicy.selectionPlan(currentIndex: 0, candidates: candidates,
            languages: ["pt-BR"], prefersConfiguredLanguage: false, preferredCharacteristics: [])
        #expect(refresh.selectedID == "two" && refresh.autoSelectIndex == nil)
    }

    @Test func automaticFrenchDoesNotKeepCommentaryWhenOnlyEnglishDialogueIsAvailable() {
        let candidates: [(id: String, track: PlayerTitlePreferences.Track)] = [
            ("commentary", .init(name: "Director Commentary", language: "fr")),
            ("dialogue", .init(name: "Original Soundtrack", language: "en"))
        ]
        let automatic = PlayerNativeAudioPolicy.selectionPlan(currentIndex: 0, candidates: candidates,
            languages: ["fr"], prefersConfiguredLanguage: true, preferredCharacteristics: [])
        #expect(automatic.selectedID == "dialogue" && automatic.autoSelectIndex == 1)
        let manual = PlayerNativeAudioPolicy.selectionPlan(currentIndex: 0, candidates: candidates,
            languages: ["fr"], prefersConfiguredLanguage: false, preferredCharacteristics: [])
        #expect(manual.selectedID == "commentary" && manual.autoSelectIndex == nil)
        let commentaryOnly = PlayerNativeAudioPolicy.selectionPlan(currentIndex: 0, candidates: [candidates[0]],
            languages: ["fr"], prefersConfiguredLanguage: true, preferredCharacteristics: [])
        #expect(commentaryOnly.selectedID == "commentary" && commentaryOnly.autoSelectIndex == nil)
    }

    @Test func sameLanguageAndSavedCommentaryUseDifferentRolesAtStartup() {
        let commentary = PlayerTitlePreferences.Track(name: "Director Commentary", language: "fr")
        let candidates = [(id: "commentary", track: commentary),
            (id: "dialogue", track: PlayerTitlePreferences.Track(name: "Dialogue", language: "fr"))]
        let automatic = PlayerNativeAudioPolicy.selectionPlan(currentIndex: 0, candidates: candidates,
            languages: ["fr"], prefersConfiguredLanguage: true, preferredCharacteristics: [])
        #expect(automatic.selectedID == "dialogue" && automatic.autoSelectIndex == 1)
        let saved = PlayerNativeAudioPolicy.selectionPlan(currentIndex: 1, candidates: candidates,
            languages: ["fr"], prefersConfiguredLanguage: true, preferredCharacteristics: [], savedTrack: commentary)
        #expect(saved.selectedID == "commentary" && saved.autoSelectIndex == 0)
    }

    @Test func audioStartupHonorsRegionWithoutReplacingALaterManualSelection() {
        let candidates: [(id: String, track: PlayerTitlePreferences.Track)] = [
            ("fallback", .init(name: "French", language: "fr")),
            ("pt-PT", .init(name: "Dialogue", language: "pt-PT")),
            ("pt-BR", .init(name: "Dialogue", language: "pt-BR"))
        ]
        let initial = PlayerNativeAudioPolicy.selectionPlan(currentIndex: 1, candidates: candidates,
            languages: ["pt-BR", "fr"], prefersConfiguredLanguage: true, preferredCharacteristics: [])
        #expect(initial.selectedID == "pt-BR" && initial.autoSelectIndex == 2)
        let later = PlayerNativeAudioPolicy.selectionPlan(currentIndex: 1, candidates: candidates,
            languages: ["pt-BR", "fr"], prefersConfiguredLanguage: false, preferredCharacteristics: [])
        #expect(later.selectedID == "pt-PT" && later.autoSelectIndex == nil)
    }

    private func item() -> AVPlayerItem {
        AVPlayerItem(asset: AVMutableComposition())
    }

    @Test func latestReadAloneMayPublishForTheSamePlayerAndItem() {
        let item = item()
        let player = AVPlayer(playerItem: item)
        var inventory = PlayerNativeTrackInventory()
        let first = inventory.begin(player: player, item: item)
        let latest = inventory.begin(player: player, item: item)
        let publishedFirst = inventory.publish(first, player: player)
        let publishedLatest = inventory.publish(latest, player: player)
        #expect(!publishedFirst)
        #expect(publishedLatest)
        #expect(inventory.ownsPublishedOptions(item: item, read: latest))
        #expect(!inventory.ownsPublishedOptions(item: item, read: first))
    }

    @Test func replacingAnItemOnTheSamePlayerInvalidatesTheReadAndOldPickerRows() {
        let old = item(), new = item()
        let player = AVPlayer(playerItem: old)
        var inventory = PlayerNativeTrackInventory()
        let published = inventory.begin(player: player, item: old)
        let publishedOldItem = inventory.publish(published, player: player)
        #expect(publishedOldItem)
        let inFlight = inventory.begin(player: player, item: old)
        player.replaceCurrentItem(with: new)
        let publishedLateRead = inventory.publish(inFlight, player: player)
        #expect(!publishedLateRead)
        #expect(!inventory.ownsPublishedOptions(item: new, read: published))
        let replacement = inventory.begin(player: player, item: new)
        let publishedNewItem = inventory.publish(replacement, player: player)
        #expect(publishedNewItem)
        #expect(inventory.ownsPublishedOptions(item: new, read: replacement))
        #expect(!inventory.ownsPublishedOptions(item: old, read: published))
    }

    @Test func existingRowsRemainUsableWhileRefreshingUntilTheReplacementCommits() {
        let item = item()
        let player = AVPlayer(playerItem: item)
        var inventory = PlayerNativeTrackInventory()
        let first = inventory.begin(player: player, item: item)
        let publishedFirst = inventory.publish(first, player: player)
        #expect(publishedFirst)
        let refresh = inventory.begin(player: player, item: item)
        #expect(inventory.ownsPublishedOptions(item: item, read: first))
        #expect(!inventory.ownsPublishedOptions(item: item, read: refresh))
        let publishedRefresh = inventory.publish(refresh, player: player)
        #expect(publishedRefresh)
        #expect(!inventory.ownsPublishedOptions(item: item, read: first))
    }

    @Test func closingRevokesEvenAnUnchangedPlayerItem() {
        let item = item()
        let player = AVPlayer(playerItem: item)
        var inventory = PlayerNativeTrackInventory()
        let read = inventory.begin(player: player, item: item)
        let publishedBeforeClose = inventory.publish(read, player: player)
        #expect(publishedBeforeClose)
        inventory.reset()
        let publishedAfterClose = inventory.publish(read, player: player)
        #expect(!publishedAfterClose)
        #expect(!inventory.ownsPublishedOptions(item: item, read: read))
    }
}

#if os(visionOS)
@MainActor
@Suite("Audio roles from actual native HLS tracks")
struct PlayerNativeAudioAccessibilityTests {
    @Test func accessibleTracksKeepDistinctChoicesAndRenderedLabels() async throws {
        let testFolder = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
        let name = "NativeFileCaptionMultilingual"
        let file = [Bundle.main.url(forResource: name, withExtension: "mp4"),
                    Bundle.main.url(forResource: name, withExtension: "mp4", subdirectory: "Fixtures/NativeMedia"),
                    testFolder.appendingPathComponent("Fixtures/NativeMedia/\(name).mp4")].compactMap { $0 }
        let source = try #require(file.first { FileManager.default.fileExists(atPath: $0.path) })
        let session = try NativeMediaVODSession(container: .isoBaseMedia, maximumVideoLookahead: 0) { _ in
            try NativeMediaFileReader(url: source)
        }
        defer { session.stop() }
        _ = try await session.start()
        let original = String(decoding: try await session.resource(.master), as: UTF8.self)
        let audioTag = "#EXT-X-MEDIA:TYPE=AUDIO"
        let lines = original.components(separatedBy: "\n")
        #expect(lines.filter { $0.hasPrefix(audioTag) }.count == 2)
        try #require(lines.contains { $0.hasPrefix(audioTag) && $0.contains("LANGUAGE=\"ja\"") })
        // Reuse separately authored silent audio packets; declare the second
        // mix as English AD in the multivariant playlist, not a label guess.
        let fixture = Data(lines.map { line in
            guard line.hasPrefix(audioTag), line.contains("LANGUAGE=\"ja\"") else { return line }
            return line.replacingOccurrences(of: "LANGUAGE=\"ja\"", with: "LANGUAGE=\"en\"")
                + ",CHARACTERISTICS=\"public.accessibility.describes-video\""
        }.joined(separator: "\n").utf8)
        let server = try NativeMediaLoopbackServer { resource in
            if resource == .master { return fixture }
            return try await session.resource(resource)
        }
        defer { server.stop() }
        let item = AVPlayerItem(url: try await server.start())
        let group = try #require(try await item.asset.loadMediaSelectionGroup(for: .audible))
        try #require(group.options.count == 2)
        let descriptive = try #require(group.options.first { $0.hasMediaCharacteristic(.describesVideoForAccessibility) })
        let plain = try #require(group.options.first { $0 != descriptive })
        #expect(descriptive.extendedLanguageTag == "en")
        #expect(plain.extendedLanguageTag == "en")

        // Supply the same normalized label for both to make the real media
        // characteristic, not differing names or order, prove their identity.
        let tracks = [descriptive, plain].map { PlayerNativeAudioPolicy.track(
            for: $0, name: "English", language: $0.extendedLanguageTag)
        }
        let candidates = [("description", tracks[0]), ("main", tracks[1])]
        let plan = PlayerNativeAudioPolicy.selectionPlan(currentIndex: nil, candidates: candidates,
            languages: ["en"], prefersConfiguredLanguage: true, preferredCharacteristics: [])
        #expect(plan.selectedID == "main" && plan.autoSelectIndex == 1)
        let traits: [AVMediaCharacteristic] = [.describesVideoForAccessibility]
        let defaults = PlayerNativeAudioPolicy.preferredCharacteristics(for: nil, system: traits)
        let accessible = PlayerNativeAudioPolicy.selectionPlan(currentIndex: 1, candidates: candidates,
            languages: ["en"], prefersConfiguredLanguage: true, preferredCharacteristics: defaults)
        #expect(accessible.selectedID == "description" && accessible.autoSelectIndex == 0)
        let preserved = PlayerNativeAudioPolicy.selectionPlan(currentIndex: 0, candidates: candidates,
            languages: ["en"], prefersConfiguredLanguage: true, preferredCharacteristics: [])
        #expect(preserved.selectedID == "description" && preserved.autoSelectIndex == nil)
        let manual = PlayerNativeAudioPolicy.selectionPlan(currentIndex: 1, candidates: candidates,
            languages: ["en"], prefersConfiguredLanguage: false, preferredCharacteristics: defaults)
        #expect(manual.selectedID == "main" && manual.autoSelectIndex == nil)
        #expect(PlayerNativeAudioPolicy.preferredCharacteristics(for: tracks[1], system: traits).isEmpty)

        item.select(descriptive, in: group)
        let filtered = PlayerAudioTrackMenuProjection(
            tracks: tracks, selectedIndex: 0, query: "commentary", locale: Locale(identifier: "en_US")
        )
        #expect(filtered.matchingIndices.isEmpty)
        #expect(filtered.pinnedCurrentIndex == 0)
        let described = PlayerAudioTrackMenuProjection(
            tracks: tracks, selectedIndex: 0, query: "english ad", locale: Locale(identifier: "en_US")
        )
        #expect(described.matchingIndices == [0])
        #expect(described.pinnedCurrentIndex == nil)
        #expect(item.currentMediaSelection.selectedMediaOption(in: group) == descriptive)
        let saved = PlayerTitlePreferences(audio: tracks[0])
        let restored = try #require(PlayerTitlePreferences.decode(saved.encoded).audio)
        #expect(restored.declaredRole == .audioDescription)
        #expect(restored.matchingIndex(in: [tracks[1]]) == nil)
        #expect(restored.matchingIndex(in: [tracks[1], tracks[0]]) == 1)
        let next = AVPlayerItem(asset: item.asset)
        let ordered = [plain, descriptive]
        let index = try #require(restored.matchingIndex(in: [tracks[1], tracks[0]]))
        next.select(ordered[index], in: group)
        #expect(next.currentMediaSelection.selectedMediaOption(in: group) == descriptive)
        #expect(PlayerTrackNamePolicy.audioLabel(tracks[0]) == "English, Audio Description")
        #expect(PlayerTrackNamePolicy.audioLabel(tracks[1]) == "English")
        #expect(PlayerTitlePreferences.decode(#"{"audio":{"name":"English","language":"en"}}"#).audio == tracks[1])

        // Drive the room's real projection and choose by its row ID. The labels
        // alone cannot identify either option, and computing results must be read-only.
        item.select(plain, in: group)
        let room = ImmersiveTrackPicker()
        let roomChoices = [descriptive, plain].enumerated().map { index, option in
            ImmersiveTrackPicker.Choice(audio: tracks[index], isSelected: option == plain) {
                item.select(option, in: group)
                return item.currentMediaSelection.selectedMediaOption(in: group) == option
            }
        }
        room.show(.audio, choices: roomChoices, ownsInventory: { true })
        let roomMenu = try #require(room.presentation)
        let roomResults = ImmersiveAudioTrackMenu.Results(rows: roomMenu.rows, query: "english ad")
        #expect(!ImmersiveAudioTrackMenu.Results(rows: roomMenu.rows, query: "").showsFilter)
        #expect(roomResults.current?.id == roomChoices[1].row.id)
        #expect(roomResults.matches.map(\.id) == [roomChoices[0].row.id])
        #expect(item.currentMediaSelection.selectedMediaOption(in: group) == plain)
        #expect(room.select(try #require(roomResults.matches.first).id, in: roomMenu.id))
        #expect(room.presentation == nil)
        #expect(item.currentMediaSelection.selectedMediaOption(in: group) == descriptive)

        for (label, size) in [("standard", DynamicTypeSize.large), ("largest", .accessibility5)] {
            let renderer = ImageRenderer(content: VStack(spacing: 12) {
                PlayerAudioTrackRow(track: tracks[1], isSelected: false)
                Divider()
                PlayerAudioTrackRow(track: tracks[0], isSelected: true)
            }
            .padding(18)
            .frame(width: 330)
            .background(.black)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, size))
            renderer.scale = 2
            let picture = try #require(renderer.uiImage)
            #expect(picture.size.width == 330 && picture.size.height >= 120)
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_AUDIO_DESCRIPTION_QA_EXPORT"] {
                let png = try #require(picture.pngData())
                try png.write(to: URL(fileURLWithPath: output).appendingPathComponent("audio-tracks-\(label).png"))

                let roomRenderer = ImageRenderer(content: ImmersiveAudioTrackMenu(
                    rows: roomMenu.rows.reversed(), onSelect: { _ in }
                )
                    .padding(28)
                    .frame(width: 520)
                    .background(.black)
                    .environment(\.colorScheme, .dark)
                    .environment(\.dynamicTypeSize, size))
                roomRenderer.scale = 2
                let roomPicture = try #require(roomRenderer.uiImage)
                #expect(roomPicture.size.width == 520)
                let roomPNG = try #require(roomPicture.pngData())
                try roomPNG.write(to: URL(fileURLWithPath: output).appendingPathComponent("room-audio-\(label).png"))
            }
        }
    }
}
#endif
