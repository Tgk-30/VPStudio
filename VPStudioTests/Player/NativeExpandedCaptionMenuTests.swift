#if os(visionOS)
import AVFoundation
import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Native Expanded subtitle choices")
@MainActor
struct NativeExpandedCaptionMenuTests {
    @Test func duplicateLanguageLabelsKeepTheirExactTrackIdentity() {
        let tracks: [NativeExpandedCaptionMenu.Track] = [
            .init(id: 0, title: "English", origin: "Embedded", language: "en-US", role: .sdh),
            .init(id: 2, title: "English", origin: "Loaded text", language: "en-GB"),
            .init(id: 5, title: "French", origin: "Loaded text"),
        ]
        let display = NativeExpandedCaptionMenu.tracks(tracks)
        #expect(display.map(\.id) == [0, 2, 5])
        #expect(display.map(\.title) == ["English (1)", "English (2)", "French"])
        #expect(display.map(\.origin) == ["Embedded", "Loaded text", "Loaded text"])
        #expect(display.map(\.language) == ["en-US", "en-GB", nil] && display[0].role == .sdh)
    }

    @Test func realLongNativeMenuKeepsItsOriginalAndLoadedOptions() async throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/NativeMedia")
        let file = root.appendingPathComponent("NativeMediaForcedDialogue.mkv")
        let session = try NativeMediaVODSession(maximumVideoLookahead: 0) { _ in try NativeMediaFileReader(url: file) }
        defer { session.stop() }
        let endpoint = try await session.start(preparingSourceTime: 3.25)
        let original = NativeMediaVODPlayerItem(url: endpoint, session: session)
        try #require(try await original.asset.loadTracks(withMediaType: .audio).isEmpty)
        let labels = [("Brazil Dialogue", "pt-BR", "DIALOGUE BRAZIL"),
                      ("Portugal Dialogue", "pt-PT", "DIALOGUE PORTUGAL"),
                      ("Japanese Dialogue", "ja", "DIALOGUE JAPANESE"),
                      ("Spanish Dialogue", "es", "DIALOGUE SPANISH")]
        let sources: [NativeLoadedSubtitleHLS.Source] = labels.enumerated().map { index, value in
            .init(id: 20 + index, name: value.0, language: value.1, offset: 0,
                  cues: [.init(id: 1, startTime: 2.75, endTime: 4, text: value.2)])
        }
        let rendition = try await NativeLoadedSubtitleRendition.prepareHLS(original: original, sources: sources,
            preferredID: nil, sourceTime: 3.25)
        let item = rendition.item
        let group = rendition.group
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        defer { player.replaceCurrentItem(with: nil) }
        let owner = UUID()
        func snapshot() -> NativeExpandedCaptionMenu {
            NativeExpandedCaptionMenu.snapshot(item: item, group: group, sessionID: owner) { option in
                if let id = rendition.loadedID(for: option) { return (labels[id - 20].0, "Loaded text") }
                return (option.displayName, "Source track")
            }
        }
        let menu = snapshot()
        #expect(menu.tracks.count == 7 && menu.tracks.filter { $0.origin == "Source track" }.count == 3)
        #expect(menu.offersTrackFilter && menu.allowsOff && player.rate == 0)
        try captureMenu(NativeExpandedCaptionTrackList(menu: menu, query: .constant(""), onSelect: { _, _ in
            Issue.record("Rendering must not select captions")
            return false
        }), size: .large, width: 550, name: "long-native-menu")

        // Keep the actual video-only item untouched while testing the picker.
        // The authored WebVTT checkpoint is checked separately below.
        try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 12)
        let clock = item.currentTime()
        #expect(clock.isNumeric && player.rate == 0)
        let locale = Locale(identifier: "en_US")
        let brazil = try #require(menu.filteredTracks("pt-BR", locale: locale).matches.only)
        let portugal = try #require(menu.filteredTracks("pt-PT", locale: locale).matches.only)
        #expect(brazil.language == "pt-BR" && rendition.loadedID(for: group.options[brazil.id]) == 20)
        #expect(portugal.language == "pt-PT" && rendition.loadedID(for: group.options[portugal.id]) == 21)
        let forced = try #require(menu.filteredTracks("English forced", locale: locale).matches.only)
        #expect(group.options[forced.id].hasMediaCharacteristic(.containsOnlyForcedSubtitles))
        #expect(NativeExpandedCaptionMenu.apply(.option(brazil.id), menuID: UUID(), activeMenuID: owner,
            item: item, group: group) == .rejected)
        #expect(NativeExpandedCaptionMenu.apply(.option(brazil.id), menuID: owner, activeMenuID: owner,
            item: item, group: group) == .changed)
        let selected = snapshot()
        #expect(selected.selection == .option(brazil.id))
        #expect(selected.filteredTracks("English forced", locale: locale).currentOutsideFilter == brazil)
        #expect(selected.filteredTracks("pt-BR", locale: locale).currentOutsideFilter == nil)
        #expect(selected.filteredTracks("Korean", locale: locale).matches.isEmpty)
        #expect(selected.filteredTracks("Korean", locale: locale).currentOutsideFilter == brazil)
        #expect(selected.filteredTracks(" ", locale: locale).matches.count == 7)

        for (query, size, width, name) in [("English forced", DynamicTypeSize.large, 550.0, "filtered-forced"),
                                         ("Korean", .accessibility5, 420.0, "filtered-no-match-largest")] {
            try captureMenu(NativeExpandedCaptionTrackList(menu: selected, query: .constant(query), onSelect: { _, _ in
                Issue.record("Assigning a filter must not select captions")
                return false
            }), size: size, width: width, name: name)
        }

        let address = try #require((item.asset as? AVURLAsset)?.url)
        func text(_ url: URL) async throws -> String {
            let (data, response) = try await URLSession.shared.data(from: url)
            try #require((response as? HTTPURLResponse)?.statusCode == 200)
            return String(decoding: data, as: UTF8.self)
        }
        let master = try await text(address)
        let entry = try #require(master.split(separator: "\n").first { $0.contains("NAME=\"Brazil Dialogue · Loaded") })
        #expect(entry.contains("LANGUAGE=\"pt-BR\""))
        let path = try #require(entry.components(separatedBy: "URI=\"").last?.split(separator: "\"").first)
        let playlist = try #require(URL(string: String(path), relativeTo: address)?.absoluteURL)
        let segments = try await text(playlist).split(separator: "\n").filter { $0.hasSuffix(".vtt") }
        var parsedCues: [SubtitleParser.SubtitleCue] = []
        for segment in segments {
            let url = try #require(URL(string: String(segment), relativeTo: playlist)?.absoluteURL)
            parsedCues += SubtitleParser.parseVTT(try await text(url))
        }
        let activeCues = parsedCues.filter { $0.startTime <= 3.25 && $0.endTime > 3.25 }
        #expect(activeCues.map(\.text).contains("DIALOGUE BRAZIL"))
        #expect(!activeCues.map(\.text).contains("DIALOGUE PORTUGAL"))
        #expect(NativeExpandedCaptionMenu.apply(.option(forced.id), menuID: owner, activeMenuID: owner,
            item: item, group: group) == .changed)
        #expect(snapshot().selection == .option(forced.id))
        #expect(NativeExpandedCaptionMenu.apply(.off, menuID: owner, activeMenuID: owner, item: item, group: group) == .changed)
        #expect(snapshot().selection == .off && player.rate == 0 && item.currentTime() == clock)
        #expect(player.currentItem === item && session.snapshot.videoEncodingAttempts == 0)
    }

    private func captureMenu<V: View>(_ view: V, size: DynamicTypeSize, width: CGFloat, name: String) throws {
        let appearance = view.padding(20).frame(width: width, alignment: .leading).background(Color(white: 0.08))
            .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size)
        let renderer = ImageRenderer(content: appearance)
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == width)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_CAPTION_ROLE_OUTPUT"] {
            try #require(image.pngData()).write(to: URL(fileURLWithPath: output).appendingPathComponent("\(name).png"))
        }
    }

    @Test func subtitleLabelsKeepAuthoredNamesAndAddOnlyMissingRoleInformation() {
        #expect(PlayerTrackNamePolicy.subtitleTitle("English", language: "en", role: .sdh)
            == "English · Accessibility captions")
        #expect(PlayerTrackNamePolicy.subtitleTitle("English [SDH]", language: "en", role: .sdh) == "English [SDH]")
        #expect(PlayerTrackNamePolicy.subtitleTitle("English (Forced)", language: "en", role: .forced) == "English (Forced)")
        #expect(PlayerTrackNamePolicy.subtitleTitle("Harbor captions", language: "en") == "Harbor captions")
        #expect(PlayerTrackNamePolicy.subtitleTitle("", language: nil) == "Subtitle track")
    }

    @Test func realEnglishOptionsDistinguishForcedFromOrdinarySubtitles() async throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/NativeMedia")
        let asset = AVURLAsset(url: root.appendingPathComponent("NativeLocalChapteredCaption.mp4"))
        try #require(try await asset.loadTracks(withMediaType: .audio).isEmpty)
        let group = try #require(try await asset.loadMediaSelectionGroup(for: .legible))
        let english = group.options.indices.filter { group.options[$0].extendedLanguageTag == "en" }
        let forced = try #require(english.first {
            group.options[$0].hasMediaCharacteristic(.containsOnlyForcedSubtitles)
        })
        let ordinary = try #require(english.first {
            !group.options[$0].hasMediaCharacteristic(.containsOnlyForcedSubtitles)
        })
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        let id = UUID()
        let clock = item.currentTime()
        func menu() -> NativeExpandedCaptionMenu {
            NativeExpandedCaptionMenu.snapshot(item: item, group: group, sessionID: id,
                includes: { $0 == group.options[forced] || $0 == group.options[ordinary] }) { _ in
                ("English", "Source track")
            }
        }
        let rows = Dictionary(uniqueKeysWithValues: menu().tracks.map { ($0.id, $0.title) })
        #expect(rows == [ordinary: "English", forced: "English · Forced subtitles"])
        #expect(!menu().offersTrackFilter)

        for (index, name, typeSize) in [(ordinary, "ordinary", DynamicTypeSize.large),
                                        (forced, "forced-largest", .accessibility5)] {
            #expect(NativeExpandedCaptionMenu.apply(.option(index), menuID: id, activeMenuID: id,
                item: item, group: group) != .rejected)
            let selected = menu()
            #expect(selected.selection == .option(index))
            #expect(item.currentMediaSelection.selectedMediaOption(in: group) == group.options[index])
            let appearance = NativeExpandedCaptionTrackList(menu: selected, query: .constant(""), onSelect: { _, _ in false })
                .padding(20).frame(width: 450, alignment: .leading).background(Color(white: 0.08))
                .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, typeSize)
            let renderer = ImageRenderer(content: appearance)
            renderer.scale = 2
            let render = try #require(renderer.uiImage)
            #expect(render.size.width == 450 && render.size.height > 80)
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_CAPTION_ROLE_OUTPUT"] {
                try #require(render.pngData()).write(to: URL(fileURLWithPath: output)
                    .appendingPathComponent("\(name).png"))
            }
        }
        #expect(player.rate == 0 && item.currentTime() == clock)
    }

    @Test func exactNativeItemSelectionRejectsOldMenusAndNeverChangesTransport() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("expanded-captions-\(UUID())")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let track = try NativeLoadedTextTrack(cues: [.init(id: 1, startTime: 0.5, endTime: 2, text: "Harbor lights")],
                                              duration: 4, offset: 0)
        let file = try await track.write(in: scratch, languageTag: "en")
        defer { withExtendedLifetime(file) {} }
        let asset = AVURLAsset(url: file.url)
        let group = try #require(try await asset.loadMediaSelectionGroup(for: .legible))
        let authoredIndex = try #require(group.options.firstIndex { $0.extendedLanguageTag == "en" })
        let authored = group.options[authoredIndex]
        let item = AVPlayerItem(asset: asset)
        let id = UUID()
        func snapshot() -> NativeExpandedCaptionMenu {
            NativeExpandedCaptionMenu.snapshot(item: item, group: group, sessionID: id) { option in
                option == authored ? ("Harbor captions", "Loaded text") : (option.displayName, "Native track")
            }
        }
        let start = snapshot()
        let row = try #require(start.tracks.first { $0.id == authoredIndex })
        #expect(row.title == "Harbor captions" && row.origin == "Loaded text")
        let unavailable = NativeExpandedCaptionMenu.snapshot(item: item, group: group, sessionID: id,
            includes: { _ in false }) { option in (option.displayName, "Source track") }
        #expect(unavailable.tracks.isEmpty)
        #expect(unavailable.allowsOff == group.allowsEmptySelection)
        #expect(NativeExpandedCaptionMenu.apply(.option(row.id), menuID: UUID(), activeMenuID: id,
                                                item: item, group: group) == .rejected)
        #expect(NativeExpandedCaptionMenu.apply(.option(row.id + 200), menuID: id, activeMenuID: id,
                                                item: item, group: group) == .rejected)
        #expect(snapshot() == start)
        let before = item.currentTime()
        #expect(NativeExpandedCaptionMenu.apply(.option(row.id), menuID: id, activeMenuID: id,
                                                item: item, group: group) != .rejected)
        #expect(snapshot().selection == .option(row.id))
        #expect(NativeExpandedCaptionMenu.apply(.option(row.id), menuID: id, activeMenuID: id,
                                                item: item, group: group) == .unchanged)
        let off = NativeExpandedCaptionMenu.apply(.off, menuID: id, activeMenuID: id, item: item, group: group)
        if group.allowsEmptySelection {
            #expect(off == .changed && snapshot().selection == .off)
        } else {
            #expect(off == .rejected && snapshot().selection == .option(row.id))
        }
        #expect(item.currentTime() == before)
    }

    @Test func playingEntryRecoversExplicitDialogueButNeverPinsOffOrOverridesANewerChoice() async throws {
        let file = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/NativeLocalChapteredCaption.mp4")
        let asset = AVURLAsset(url: file)
        try #require(try await asset.loadTracks(withMediaType: .audio).isEmpty)
        let group = try #require(try await asset.loadMediaSelectionGroup(for: .legible))
        let dialogue = try #require(group.options.first { !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) })
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        typealias Handoff = NativeApplePlayerPresentation.DirectCaptionHandoff
        func snapshot() -> Handoff? { Handoff(item: item, group: group, playingEntry: true) }
        // The automatic room transition reset a full explicit choice to AVKit's
        // automatic one (the forced-only companion in the simulator trace).
        item.select(dialogue, in: group)
        let entry = try #require(snapshot())
        item.selectMediaOptionAutomatically(in: group)
        #expect(snapshot() == nil)
        #expect(entry.restore(in: player))
        #expect(item.currentMediaSelection.selectedMediaOption(in: group) == dialogue)
        #expect(!item.currentMediaSelection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: group))
        let forced = try #require(group.options.first { $0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) })
        item.select(forced, in: group)
        #expect(snapshot() == nil)
        #expect(!entry.restore(in: player))
        #expect(item.currentMediaSelection.selectedMediaOption(in: group) == forced)
        try #require(group.allowsEmptySelection)
        item.select(nil, in: group)
        #expect(snapshot() == nil)
        #expect(!entry.restore(in: player))
        #expect(item.currentMediaSelection.selectedMediaOption(in: group) == nil)
        player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
        #expect(!entry.restore(in: player))
    }

    @Test func pausedDirectCaptionHandoffKeepsExactChoiceWithoutChangingTransport() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("direct-caption-\(UUID())")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let track = try NativeLoadedTextTrack(cues: [.init(id: 1, startTime: 0.5, endTime: 2, text: "Harbor lights")],
                                              duration: 4, offset: 0)
        let file = try await track.write(in: scratch, languageTag: "en")
        defer { withExtendedLifetime(file) {} }
        let asset = AVURLAsset(url: file.url)
        let group = try #require(try await asset.loadMediaSelectionGroup(for: .legible))
        let full = try #require(group.options.first {
            $0.extendedLanguageTag == "en" && !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles)
        })
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        let before = item.currentTime()
        typealias Handoff = NativeApplePlayerPresentation.DirectCaptionHandoff
        #expect(Handoff(item: item, group: group) == nil)

        item.select(full, in: group)
        let explicit = try #require(Handoff(item: item, group: group))
        #expect(explicit.option == full)
        #expect(!explicit.restore(in: player, ownsSelectionChange: true))
        item.selectMediaOptionAutomatically(in: group)
        #expect(item.currentMediaSelection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: group))
        #expect(explicit.restore(in: player))
        #expect(item.currentMediaSelection.selectedMediaOption(in: group) == full)
        #expect(!item.currentMediaSelection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: group))

        if let forced = group.options.first(where: { $0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }) {
            item.select(forced, in: group)
            #expect(!explicit.restore(in: player))
            #expect(item.currentMediaSelection.selectedMediaOption(in: group) == forced)
            #expect(explicit.restore(in: player, ownsSelectionChange: true))
            #expect(item.currentMediaSelection.selectedMediaOption(in: group) == full)
        }
        if group.allowsEmptySelection {
            item.select(nil, in: group)
            #expect(!explicit.restore(in: player))
            let off = try #require(Handoff(item: item, group: group))
            item.selectMediaOptionAutomatically(in: group)
            #expect(off.restore(in: player))
            #expect(item.currentMediaSelection.selectedMediaOption(in: group) == nil)
            #expect(!item.currentMediaSelection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: group))
        }
        #expect(player.rate == 0 && item.currentTime() == before)
        let replacement = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: replacement)
        #expect(!explicit.restore(in: player, ownsSelectionChange: true))
        #expect(replacement.currentMediaSelection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: group))
    }

    @Test func opensWindowToolsOnlyAfterNativeCollapseAndRoomDismissal() async {
        var events: [String] = []
        var expanded = true
        let result = await NativeExpandedSubtitleReturn.perform(isCurrent: { true }, canCollapse: { expanded },
            collapse: { events.append("collapse"); expanded = false },
            isEmbedded: { !expanded },
            finishRoomDismissal: { events.append("room"); return true },
            openTools: { events.append("subtitles") })

        #expect(result == .opened)
        #expect(events == ["collapse", "room", "subtitles"])
    }

    @Test func failedCollapseOrRoomDismissalDoesNotPresentWindowTools() async {
        for collapseSucceeded in [false, true] {
            var events: [String] = []
            let result = await NativeExpandedSubtitleReturn.perform(isCurrent: { true }, canCollapse: { true },
                collapse: { events.append("collapse") },
                isEmbedded: { collapseSucceeded },
                finishRoomDismissal: { events.append("room"); return false },
                openTools: { events.append("subtitles") })

            #expect(result == .failed)
            #expect(events == (collapseSucceeded ? ["collapse", "room"] : ["collapse"]))
        }
    }

    @Test func replacedSourceOrNewExpansionCannotPresentTheStaleSubtitleSheet() async {
        for changeDuringCollapse in [true, false] {
            var ownsRequest = true
            var events: [String] = []
            let result = await NativeExpandedSubtitleReturn.perform(isCurrent: { ownsRequest }, canCollapse: { true },
                collapse: { events.append("collapse"); if changeDuringCollapse { ownsRequest = false } },
                isEmbedded: { true },
                finishRoomDismissal: { events.append("room"); ownsRequest = false; return true },
                openTools: { events.append("subtitles") })

            #expect(result == .superseded)
            #expect(events == (changeDuringCollapse ? ["collapse"] : ["collapse", "room"]))
        }
    }

    @Test func expandedMenuUsesExactActiveItemAndExistingPausedCaptionRefresh() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("VPStudio/Views/Windows/Player")
        let player = try String(contentsOf: root.appendingPathComponent("PlayerView.swift"), encoding: .utf8)
        let presentation = try String(contentsOf: root.appendingPathComponent("NativeApplePlayerPresentation.swift"), encoding: .utf8)
        let body = try #require(presentation.range(of: "func selectExpandedCaption("))
        let end = try #require(presentation.range(of: "#if DEBUG", range: body.upperBound..<presentation.endIndex))
        let apply = presentation[body.upperBound..<end.lowerBound]
        #expect(presentation.contains("playerController?.player?.currentItem === loadedText.item"))
        #expect(apply.contains("guard let session = expandedCaptionSession"))
        #expect(apply.contains("activeMenuID: session.menuID"))
        #expect(!apply.contains(".play(") && !apply.contains("replaceCurrentItem") && !apply.contains(".seek("))
        #expect(presentation.contains("NativeExpandedCaptionMenu.snapshot(item: session.item, group: rendition.group"))
        #expect(player.contains("NativeExpandedCaptionTrackList(menu: menu, query: query)"))
        #expect(player.contains("refreshExpandedPausedSubtitle(choice, for: player)"))
    }

    @Test func expandedSubtitlePageDoesNotOfferWindowOnlyCatalogOrImporterActions() throws {
        let source = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift")
        let player = try String(contentsOf: source, encoding: .utf8)
        let start = try #require(player.range(of: "private var nativePlayerSubtitleTools:"))
        let end = try #require(player.range(of: "private func syncNativeApplePlaybackRate", range: start.upperBound..<player.endIndex))
        let tools = player[start.lowerBound..<end.lowerBound]
        #expect(!tools.contains("subtitlePickerSheet"))
        #expect(tools.contains("nativeApplePlayer.expandedCaptionMenu("))
        #expect(tools.contains("nativeApplePlayer.directExpandedCaptionMenu("))
        #expect(tools.contains("nativeTrackInventory.ownsPublishedOptions(item: item)"))
        #expect(tools.contains("nativeExpandedCaptionStyleControls(player: player, item: item)"))
        #expect(tools.contains("if ownsStyle(target) { applySubtitleTextAppearance(appearance) }"))
        #expect(tools.contains("await self.nativeApplePlayer.dismiss()"))
        #expect(tools.contains("self.presentControlModal(.subtitles)"))
        #expect(!tools.contains(".play(") && !tools.contains("replaceCurrentItem") && !tools.contains(".seek("))
    }

    private var expandedCaptionSourceDirectory: URL {
        #if VPSTUDIO_CAPTION_FILTER_BASELINE
        if let directory = ProcessInfo.processInfo.environment["VPSTUDIO_EXPANDED_CAPTION_BASELINE_SOURCES"] {
            return URL(fileURLWithPath: directory, isDirectory: true)
        }
        #endif
        return TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("VPStudio/Views/Windows/Player")
    }

    @Test func expandedSubtitleFilterIsOwnedByThePageNotTheInventory() throws {
        let source = expandedCaptionSourceDirectory
        let player = try String(contentsOf: source.appendingPathComponent("PlayerView.swift"), encoding: .utf8)
        let menu = try String(contentsOf: source.appendingPathComponent("NativeExpandedCaptionMenu.swift"), encoding: .utf8)
        let start = try #require(player.range(of: "private var nativePlayerSubtitleTools:"))
        let end = try #require(player.range(of: "private func returnToWindowForSubtitles(", range: start.upperBound..<player.endIndex))
        let page = player[start.lowerBound..<end.lowerBound]
        #expect(page.contains("NativeExpandedCaptionFilterPage { query in"))
        #expect(page.contains("nativeExpandedSubtitleChoices(query: query).disabled(returnPending)"))
        #expect(page.contains(".id(NativeExpandedCaptionFilterScope(presentationID: presentationID, sourceRevision: trackSourceRevision))"))
        #expect(page.components(separatedBy: "NativeExpandedCaptionTrackList(menu: menu, query: query)").count == 3)
        #expect(!menu.contains(".onChange(of: menu.tracks)"))
        #expect(page.contains("Loaded subtitles aren’t ready yet."))
    }

    @Test func expandedSubtitleSelectionFailureIsNotClearedByAnUnrelatedTrackUpdate() throws {
        let source = expandedCaptionSourceDirectory.appendingPathComponent("NativeExpandedCaptionMenu.swift")
        let menu = try String(contentsOf: source, encoding: .utf8)
        #expect(!menu.contains(".onChange(of: menu)"))
        #expect(menu.contains(".onChange(of: menu.sessionID) { _, _ in selectionFailed = false }"))
        #expect(menu.contains("selectionFailed = !onSelect(choice, menu.sessionID)"))
    }

    #if !VPSTUDIO_CAPTION_FILTER_BASELINE
    @Test func expandedCaptionFilterScopeResetsForANewSourceOrPresentation() {
        let presentation = UUID(), source = UUID()
        let scope = NativeExpandedCaptionFilterScope(presentationID: presentation, sourceRevision: source)
        let keys: Set<NativeExpandedCaptionFilterScope> = [scope,
            .init(presentationID: presentation, sourceRevision: source),
            .init(presentationID: presentation, sourceRevision: UUID()),
            .init(presentationID: UUID(), sourceRevision: source)]
        #expect(keys.count == 3)
    }
    #endif

    @Test func expandedFilterKeepsNewLanguageMatchesAndTheCurrentCaptionSeparate() throws {
        let owner = UUID()
        let initial: [NativeExpandedCaptionMenu.Track] = [
            .init(id: 0, title: "English Dialogue", origin: "Source track", language: "en"),
            .init(id: 1, title: "French Dialogue", origin: "Source track", language: "fr", role: .sdh),
            .init(id: 2, title: "French Signs", origin: "Source track", language: "fr", role: .forced),
            .init(id: 3, title: "Italian", origin: "Source track", language: "it"),
            .init(id: 4, title: "Portuguese", origin: "Source track", language: "pt-BR", role: .sdh),
            .init(id: 5, title: "French Translation", origin: "Loaded text", language: "fr"),
        ]
        let arrival = NativeExpandedCaptionMenu.Track(id: 8, title: "French Descriptive", origin: "Loaded text", language: "fr-CA", role: .sdh)
        for (name, rows, ids) in [("before-arrival", initial, [1]), ("after-arrival", initial + [arrival], [1, 8])] {
            let menu = NativeExpandedCaptionMenu(sessionID: owner, tracks: rows, allowsOff: true, selection: .option(0))
            let query = "fr SDH"
            let result = menu.filteredTracks(query, locale: Locale(identifier: "en_US"))
            #expect(menu.offersTrackFilter)
            #expect(result.matches.map(\.id) == ids)
            #expect(result.currentOutsideFilter?.id == 0)
            #expect(menu.filteredTracks("").matches == rows)
            guard let directory = ProcessInfo.processInfo.environment["VPSTUDIO_EXPANDED_CAPTION_FILTER_OUTPUT"] else { continue }
            let view = NativeExpandedCaptionTrackList(menu: menu, query: .constant(query), onSelect: { _, _ in
                Issue.record("Rendering must not change the selected caption")
                return false
            })
                .padding(20).frame(width: 560, alignment: .leading).background(.black)
                .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, .accessibility3)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            let raster = try #require(image.cgImage)
            #expect(raster.width == 1120 && raster.height > 350)
            try #require(image.pngData()).write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
        }
    }
}

private extension Array {
    var only: Element? { count == 1 ? first : nil }
}
#endif
