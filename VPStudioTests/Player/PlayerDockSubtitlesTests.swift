import SwiftUI
import Testing
@testable import VPStudio

@MainActor
@Suite("Dock subtitle choices")
struct PlayerDockSubtitlesTests {
    private let source = PlayerSourceChoicePolicy.WindowedContext(
        sourceID: "cut", sourceRevision: UUID(), episodeID: "s2e6", scope: .standard)

    @Test func anOldOffButtonCannotClearCaptionsOnTheNewItemOrOnReopening() throws {
        let item = NSObject()
        #expect(PlayerDockSubtitleVisit(source: source, item: nil) == nil)
        let visit = try #require(PlayerDockSubtitleVisit(source: source, item: item))
        let reopened = try #require(PlayerDockSubtitleVisit(source: source, item: item))
        var clears = 0
        func clear() -> Bool { clears += 1; return true }
        for other in [nil, reopened] {
            #expect(visit.apply(ifCurrent: other, source: source, item: item, select: clear) == .retired)
        }
        #expect(visit.apply(ifCurrent: visit, source: source, item: NSObject(), select: clear) == .retired)
        #expect(visit.apply(ifCurrent: visit, source: source, item: nil, select: clear) == .retired)
        let replacements: [PlayerSourceChoicePolicy.WindowedContext] = [
            .init(sourceID: "other", sourceRevision: source.sourceRevision, episodeID: "s2e6", scope: .standard),
            .init(sourceID: "cut", sourceRevision: UUID(), episodeID: "s2e6", scope: .standard),
            .init(sourceID: "cut", sourceRevision: source.sourceRevision, episodeID: "s2e7", scope: .standard),
            .init(sourceID: "cut", sourceRevision: source.sourceRevision, episodeID: "s2e6", scope: .downloadsOnly)
        ]
        for replacement in replacements {
            #expect(visit.apply(ifCurrent: visit, source: replacement, item: item, select: clear) == .retired)
        }
        #expect(clears == 0)
        #expect(visit.apply(ifCurrent: visit, source: source, item: item, select: clear) == .selected)
        #expect(clears == 1)
    }

    @Test func sameNamesAndIndicesKeepIndependentTargetsAndOnlySuccessDismisses() throws {
        let item = NSObject()
        let visit = try #require(PlayerDockSubtitleVisit(source: source, item: item))
        var selections: [PlayerDockSubtitles.Choice.ID] = []
        let ids: [PlayerDockSubtitles.Choice.ID] = [.native("4"), .loaded(4), .bitmap(4), .compatibility("4")]
        let choices = ids.map { id in
            PlayerDockSubtitles.Choice(id: id, track: .init(name: "English", language: "en"),
                selected: id == .loaded(4), select: {
                    selections.append(id)
                    return id != .bitmap(4)
                })
        }
        // Four rows are all in view: they stand in the same order whichever is chosen.
        #expect(panel(choices).orderedChoices.map(\.id) == ids)
        let fifth = PlayerDockSubtitles.Choice(id: .loaded(5), track: .init(name: "Français", language: "fr"),
                                               selected: false, select: { false })
        let long = panel(choices + [fifth]).orderedChoices
        #expect(long.map(\.id) == [.loaded(4), .native("4"), .bitmap(4), .compatibility("4"), .loaded(5)])
        #expect(panel(choices + [fifth], off: true).orderedChoices.map(\.id) == ids + [.loaded(5)])
        let reordered = long.filter { $0.id != .loaded(5) }
        #expect(selections.isEmpty)
        for option in reordered {
            let result = visit.apply(ifCurrent: visit, source: source, item: item) { option.select() }
            #expect(result == (option.id == .bitmap(4) ? .refresh : .selected))
        }
        #expect(selections == reordered.map(\.id))
    }

    @Test func panelUsesSourceOwnedSelectorsAndExistingFullPickerHandoff() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let player = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"),
                                encoding: .utf8)
        let start = try #require(player.range(of: "private var dockSubtitleButton:"))
        let end = try #require(player.range(of: "private var subtitlePickerPresentation:", range: start.upperBound..<player.endIndex))
        let dock = player[start.lowerBound..<end.lowerBound]
        for required in ["selectAVSubtitle(track)", "selectKSSubtitle(track)", "selectNativeBitmapSubtitle(track, item: item)",
                         "nativeTrackInventory.ownsPublishedOptions(item: item)", "where available.contains(track.option)",
                         "where track.choice != nil", "revision == engine.subtitleTranslationRevision && selectExternalSubtitle(index: id)",
                         "selectSubtitlesOff(dismissPicker: false)", "case .selected: dockSubtitleVisit = nil",
                         "trackPickerNeedsRefresh = true"] {
            #expect(dock.contains(required), "Missing route or guard: \(required)")
        }
        let handoff = try #require(player.range(of: "private func selectQuickPlayerTool("))
        let ready = try #require(player.range(of: "Task.sleep(for: PlayerCinemaEnvironmentPolicy.menuDismissalDelay)",
            range: handoff.upperBound..<player.endIndex))
        let finish = try #require(player.range(of: "case .episodes: presentEpisodeBrowser()", range: ready.upperBound..<player.endIndex))
        let actions = player[ready.upperBound..<finish.lowerBound]
        #expect(player[handoff.lowerBound..<ready.lowerBound].contains("dockSubtitleVisit = nil"))
        #expect(actions.contains("visit.owns(source: windowedSourceContext, item: playbackPictureOwner)"))
        #expect(actions.contains("presentSubtitlePicker()"))
        #expect(player.contains("nowPlayingDetailsSource != nil\n            || dockSubtitleVisit != nil"))
        #expect(dock.contains("caption: status.caption, active: status.active"))
        #expect(dock.contains(".accessibilityValue(held ? dockWaitReason : PlayerDockText.text(status.title, dockLanguage))"))
    }

    @Test func currentLanguageComesFromTheSelectionNotTheNameOrThePreferredLanguage() {
        let locale = Locale(identifier: "en_US")
        typealias Presentation = PlayerSubtitleSelectionPresentation
        func caption(_ language: String?) -> String? {
            Presentation.semanticTrack(.init(name: "Signs & Songs", language: language), .loaded)
                .dockCaption(locale: locale)
        }
        #expect(caption("eng") == "English")
        #expect(caption("pt-BR") == "PT-BR" && caption("pt-PT") == "PT-PT")
        #expect(caption("zh-Hant") != caption("zh-Hans"))
        #expect(caption("zh-Hant-TW") == "ZH")
        #expect(caption("und") == nil && caption(nil) == nil)
        #expect(Presentation.track("English", .embedded).dockCaption() == nil)
        #expect(Presentation.off.dockCaption() == nil && Presentation.noTrack.dockCaption() == nil)
    }

    @Test func filteringKeepsTheOriginalTargetAndDoesNotSwitchTheCurrentTrack() throws {
        typealias Choice = PlayerDockSubtitles.Choice
        var selected: [Choice.ID] = []
        func row(_ id: Choice.ID, _ language: String, _ role: PlayerTitlePreferences.Track.Role,
                 _ name: String = "") -> Choice {
            Choice(id: id, track: .init(name: name, language: language, declaredRole: role),
                   selected: id == .compatibility("1"), select: { selected.append(id); return true })
        }
        let menu = panel([
            row(.loaded(1), "en", .forced, "Signs & Songs"), row(.native("1"), "pt-PT", .main),
            row(.bitmap(1), "pt-BR", .main), row(.compatibility("1"), "en", .sdh),
            row(.loaded(2), "pt", .main), row(.bitmap(2), "fr", .forced, "Panneaux")
        ], online: false)
        #expect(menu.results(for: nil).first?.id == .compatibility("1"))
        #expect(menu.results(for: "").map(\.id) == menu.orderedChoices.map(\.id))
        #expect(menu.results(for: "en SDH").map(\.id) == [.compatibility("1")])
        #expect(menu.results(for: "en forced").map(\.id) == [.loaded(1)])
        #expect(menu.results(for: "panneaux").map(\.id) == [.bitmap(2)])
        #expect(menu.results(for: "pt-PT").map(\.id) == [.native("1")])
        #expect(menu.results(for: "fr SDH").isEmpty && selected.isEmpty)
        let matches = menu.results(for: "pt-BR")
        #expect(matches.map(\.id) == [.bitmap(1)])
        let found = try #require(matches.first)
        #expect(found.select())
        #expect(selected == [.bitmap(1)])
    }

    /// The same tracks, named by the window's panel and by a room's list: the same words, the
    /// language once and never as the file's code. The room showed "fre" and "en" (candidate 92).
    @Test func aRoomNamesTheLanguagesAsTheWindowDoes() {
        let named: [(name: String, language: String?)] = [("Fran\u{e7}ais", "fre"), ("English", "en"), ("Signs & Songs", "eng"),
            ("", "fre"), ("Brazil", "pt-BR"), ("Commentary", nil), ("Mystery", "zxx")]
        let tracks = named.map { PlayerTitlePreferences.Track(name: $0.name, language: $0.language) }
        for track in tracks {
            let window = PlayerDockSubtitles.Choice(id: .loaded(0), track: track, selected: false, select: { false })
            let room = ImmersiveTrackPicker.Choice(subtitle: track, isSelected: false) { false }
            let role = PlayerTrackNamePolicy.subtitleRoleLabel(track.role, unlessNamedIn: window.title)
            // The window draws a forced or accessibility track's role on its second line.
            #expect(room.row.name == [window.title, role].compactMap { $0 }.joined(separator: " · "), "\(track)")
            #expect(room.row.detail == window.details(for: window.title), "\(track)")
            #expect(room.row.detail == nil || room.row.detail != track.language, "a code is shown: \(track)")
        }
        let french = ImmersiveTrackPicker.Choice(subtitle: tracks[0], isSelected: true) { false }
        #expect(french.row.detail == Locale.current.localizedString(forLanguageCode: "fr"))
        #expect(ImmersiveTrackPicker.Choice(subtitle: tracks[1], isSelected: true) { false }.row.detail == nil)
        #expect(ImmersiveTrackPicker.Choice(subtitle: tracks[1], extra: "Image subtitle", isSelected: true) { false }.row.detail == "Image subtitle")
    }

    @Test func labelsKeepRegionsAndNamedTracksWithoutRepeatingLanguageCodes() throws {
        let english = try #require(Locale.current.localizedString(forLanguageCode: "en"))
        func option(_ name: String, _ language: String) -> PlayerDockSubtitles.Choice {
            .init(id: .native("id"), track: .init(name: name, language: language), selected: false, select: { false })
        }
        let main = option(english, "en")
        #expect(main.details(for: main.title) == nil)
        let signs = option("Signs & Songs", "en")
        #expect(signs.details(for: signs.title) == english)
        let brazil = option("", "pt-BR")
        let portugal = option("", "pt-PT")
        #expect(brazil.title != portugal.title)
        #expect(!brazil.title.isEmpty && !portugal.title.isEmpty)
    }

    private func panel(_ choices: [PlayerDockSubtitles.Choice], off: Bool = false, online: Bool = true, query: String? = nil,
                       container: CGSize = .init(width: 920, height: 540)) -> PlayerDockSubtitles {
        PlayerDockSubtitles(choices: choices, isOff: off, canFind: online, container: container,
            choose: { _ in Issue.record("Unexpected selection") }, turnOff: { Issue.record("Unexpected Off") },
            manage: { Issue.record("Unexpected sheet") }, find: { Issue.record("Unexpected lookup") },
            close: { Issue.record("Unexpected dismissal") }, query: query)
    }

    #if os(visionOS)
    @Observable final class Inventory {
        var choices: [PlayerDockSubtitles.Choice] = []
        var isReading = true
    }

    private struct ReadingPanel: View {
        let inventory: Inventory
        var body: some View {
            PlayerDockSubtitles(choices: inventory.choices, isOff: !inventory.choices.contains(where: \.selected), canFind: true,
                container: .init(width: 920, height: 900), isReading: inventory.isReading,
                choose: { _ in }, turnOff: {}, manage: {}, find: {}, close: {})
        }
    }

    private struct ChoosingPanel: View {
        let inventory: Inventory
        var body: some View {
            PlayerDockSubtitles(choices: inventory.choices, isOff: !inventory.choices.contains(where: \.selected), canFind: true,
                container: .init(width: 920, height: 900), choose: { _ = $0.select() },
                turnOff: {}, manage: {}, find: {}, close: {})
        }
    }

    /// The list does not move while it is open: the mark moves to the row that was pressed (U32).
    /// Three rows, and six, where the track in use heads the list when the panel opens.
    @Test(arguments: [3, 6]) func choosingATrackMarksItWhereItStands(count: Int) async throws {
        let inventory = Inventory()
        let names = Array(["English", "Français", "Deutsch", "Italiano", "Español", "Polski"].prefix(count))
        let codes = ["en", "fr", "de", "it", "es", "pl"]
        func use(_ chosen: Int) {
            inventory.choices = names.indices.map { index in
                .init(id: .loaded(index), track: .init(name: names[index], language: codes[index]), selected: index == chosen,
                      select: { use(index); return true })
            }
        }
        use(1)
        let host = SwiftUIViewDiagnosticHost.LiveHost(ChoosingPanel(inventory: inventory), width: 920, height: 900)
        defer { host.close() }
        func rows() -> [(name: String, y: CGFloat, marked: Bool)] {
            SwiftUIViewDiagnosticHost.elements(host.rootView).compactMap { element in
                guard element.accessibilityFrame.height > 0, let label = element.accessibilityLabel,
                      let name = names.first(where: { label.hasPrefix($0) }) else { return nil }
                return (name, element.accessibilityFrame.minY, element.accessibilityTraits.contains(.selected))
            }.sorted { $0.y < $1.y }
        }
        // Read once the rows stand still: in run 93 the sixth was read at y 1037 before it had its place
        // and at 622 after the press, with no other row reported as moved.
        func readingIsStill() -> () -> Bool {
            var last: [String] = [], same = 0
            return {
                let now = rows().map { "\($0.name) \($0.y)" }
                same = now.count == count && now == last ? same + 1 : 0
                last = now
                return same >= 4
            }
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(readingIsStill()), "\(rows())")
        let before = rows()
        #expect(before.first?.name == (count > PlayerDockSubtitles.shortListCount ? "Français" : "English"), "\(before)")
        #expect(before.filter(\.marked).map(\.name) == ["Français"], "\(before)")
        let row = try #require(SwiftUIViewDiagnosticHost.elements(host.rootView).first {
            ($0.accessibilityLabel ?? "").hasPrefix("Deutsch") && $0.accessibilityTraits.contains(.button)
        }, "\(host.accessibleText())")
        try #require(row.accessibilityActivate())
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { rows().filter(\.marked).map(\.name) == ["Deutsch"] }, "\(rows())")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(readingIsStill()), "the rows do not come to rest: \(rows())")
        let after = rows()
        print("QA_SUBTITLE_ROWS \(count) before=\(before.map { "\($0.name) \($0.y)" }) after=\(after.map { "\($0.name) \($0.y)" })")
        #expect(after.map(\.name) == before.map(\.name), "the list moved: \(before) then \(after)")
        for (old, new) in zip(before, after) { #expect(abs(old.y - new.y) < 0.5, "\(old) then \(new)") }
    }

    /// Opened before the video's tracks are reported, the panel says so, then fills in, or says
    /// there are none. It is never blank, and tracks that go away later are not called missing.
    @Test func aPanelOpenedBeforeTheTracksAreReportedFillsInOrSaysThereAreNone() async throws {
        let inventory = Inventory()
        let host = SwiftUIViewDiagnosticHost.LiveHost(ReadingPanel(inventory: inventory), width: 920, height: 540)
        defer { host.close() }
        func shows(_ text: String) async -> Bool {
            await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { host.accessibleText().contains { $0.contains(text) } }
        }
        #expect(await shows("Looking for subtitles"), "\(host.accessibleText())")
        inventory.isReading = false
        #expect(await shows("No subtitle tracks are listed"), "\(host.accessibleText())")
        #expect(await shows("Find subtitles online or open a subtitle file"), "\(host.accessibleText())")
        inventory.choices = [.init(id: .bitmap(2), track: .init(name: "Panneaux", language: "fr"), selected: false, select: { false })]
        #expect(await shows("Panneaux"), "\(host.accessibleText())")
        #expect(!host.accessibleText().contains { $0.contains("No subtitle tracks") || $0.contains("Looking for") })
        inventory.choices = []
        #expect(await shows("Tracks changed"), "\(host.accessibleText())")
    }

    /// A loaded file is listed while the video's own tracks are still read. The chosen track of the
    /// video arrives after it and heads the long list; from then on the list does not move.
    @Test func aTrackThatArrivesAfterALoadedFileStillHeadsTheList() async throws {
        let inventory = Inventory()
        let host = SwiftUIViewDiagnosticHost.LiveHost(ReadingPanel(inventory: inventory), width: 920, height: 900)
        defer { host.close() }
        let names = ["Loaded file", "English", "Français", "Deutsch", "Italiano", "Español"]
        func list(_ count: Int, chosen: Int) -> [PlayerDockSubtitles.Choice] {
            (0..<count).map { (index: Int) -> PlayerDockSubtitles.Choice in
                let id: PlayerDockSubtitles.Choice.ID = index == 0 ? .loaded(0) : .bitmap(Int32(index))
                let track = PlayerTitlePreferences.Track(name: names[index], language: nil)
                return PlayerDockSubtitles.Choice(id: id, track: track, selected: index == chosen, select: { false })
            }
        }
        func rows() -> [String] {
            SwiftUIViewDiagnosticHost.elements(host.rootView).compactMap { element -> (String, CGFloat)? in
                guard element.accessibilityFrame.height > 0, element.accessibilityTraits.contains(.button),
                      let label = element.accessibilityLabel, let name = names.first(where: { label.hasPrefix($0) }) else { return nil }
                return (name, element.accessibilityFrame.minY)
            }.sorted { $0.1 < $1.1 }.map(\.0)
        }
        inventory.choices = list(1, chosen: -1)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { rows() == ["Loaded file"] }, "\(host.accessibleText())")
        inventory.choices = list(6, chosen: 3)
        inventory.isReading = false
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { rows().count == 6 && rows().first == "Deutsch" }, "\(rows())")
        let settled = rows()
        inventory.choices = list(6, chosen: 4)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(rows() == settled, "the list moved: \(settled) then \(rows())")
    }

    @Test func activeLanguageFitsInTheExistingSlotAndRespectsIconOnlyMode() throws {
        func render(_ language: String, labels: Bool, size: DynamicTypeSize) throws -> UIImage {
            let selection = PlayerSubtitleSelectionPresentation.semanticTrack(
                .init(name: "", language: language), .embedded)
            let tools = HStack(spacing: 0) {
                PlayerDockToolFace(symbol: "captions.bubble.fill", title: selection.dockCaption() ?? "Subtitles",
                                   active: true)
                PlayerDockToolFace(symbol: "speedometer", title: "Speed", rate: 1)
                PlayerDockToolFace(symbol: "ellipsis", title: "Player Tools")
                PlayerDockToolFace(symbol: "arrow.up.left.and.arrow.down.right", title: "Expand", prominent: true)
            }
            let plan = PlayerChromeLayoutPolicy.DockPlan(showsNextInRow: false, showsSpeedInRow: true,
                                                         showsInlineVolume: false, layout: .compact)
            let timeline = PlayerTimelineStrip(readout: .init(displayTime: 1034, duration: 3801)) {
                Capsule().fill(.white.opacity(0.35)).frame(height: 5)
                    .frame(height: PlayerCinematicChromePolicy.progressHitHeight)
            }
            let symbols = HStack(spacing: PlayerChromeLayoutPolicy.transportButtonSpacing) {
                ForEach(["gobackward.10", "play.fill", "goforward.10"], id: \.self) { symbol in
                    Image(systemName: symbol).frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
                }
            }
            let dock = PlayerTransportDeck(plan: plan, timeline: AnyView(timeline), transport: AnyView(symbols),
                                           toolbar: AnyView(tools), showsLabels: labels)
                .frame(width: 680).background(.black)
                .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
            let image = try #require(ImageRenderer(content: dock).uiImage)
            if let path = ProcessInfo.processInfo.environment["VPSTUDIO_DOCK_OUT"] {
                try #require(image.pngData()).write(to: URL(fileURLWithPath: path)
                    .appendingPathComponent("badge-\(language)-\(size)-\(labels).png"))
            }
            return image
        }
        for size in [DynamicTypeSize.large, .xxxLarge, .accessibility5] {
            let english = try render("en", labels: true, size: size)
            let regional = try render("pt-BR", labels: true, size: size)
            let icons = try render("en", labels: false, size: size)
            let regionalIcons = try render("pt-BR", labels: false, size: size)
            #expect(english.size == regional.size && english.size == icons.size)
            #expect(icons.pngData() == regionalIcons.pngData())
            #expect((english.pngData() == regional.pngData()) == size.isAccessibilitySize)
        }
    }

    @Test func aShortListDoesNotUseTheSpaceForALongList() throws {
        let unavailable: @MainActor @Sendable () -> Bool = { Issue.record("Rendering cannot select a track"); return false }
        let choices: [PlayerDockSubtitles.Choice] = [
            .init(id: .native("1"), track: .init(name: "English", language: "en", declaredRole: .forced),
                  selected: false, select: unavailable),
            .init(id: .native("2"), track: .init(name: "English", language: "en", declaredRole: .sdh),
                  selected: true, select: unavailable),
            .init(id: .loaded(1), track: .init(name: "Portuguese", language: "pt-BR"),
                  selected: false, detail: "Loaded text", select: unavailable),
            .init(id: .bitmap(1), track: .init(name: "Japanese", language: "ja"),
                  selected: false, detail: "Image subtitle", select: unavailable)
        ]
        let extra = (2...48).map { id in
            PlayerDockSubtitles.Choice(id: .loaded(id), track: .init(name: "Version \(id)", language: "fr"),
                selected: false, detail: "Loaded text", select: unavailable)
        }
        for (size, window) in [(DynamicTypeSize.large, CGSize(width: 920, height: 540)),
                               (.xxxLarge, CGSize(width: 640, height: 400)),
                               (.accessibility5, CGSize(width: 440, height: 480))] {
            func render(_ name: String, _ tracks: [PlayerDockSubtitles.Choice], off: Bool = false,
                        online: Bool = true, query: String? = nil) throws -> UIImage {
                let content = panel(tracks, off: off, online: online, query: query, container: window)
                    .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
                let image = try #require(ImageRenderer(content: content).uiImage)
                let limit = PlayerToolsMenuSize(container: window, usesAccessibilityText: size.isAccessibilitySize)
                #expect(image.size.width <= limit.maxWidth && image.size.height <= limit.maxHeight)
                if let path = ProcessInfo.processInfo.environment["VPSTUDIO_DOCK_OUT"] {
                    try #require(image.pngData()).write(to: URL(fileURLWithPath: path)
                        .appendingPathComponent("\(name)-\(size).png"))
                }
                return image
            }
            let few = try render("one", [choices[1]])
            let off = try render("off", [choices[1]], off: true)
            #expect(few.pngData() != off.pngData())
            _ = try render("language", choices)
            _ = try render("offline", choices, online: false)
            _ = try render("withdrawn", [], online: false)
            let many = try render("many", choices + extra)
            if size == .large { #expect(few.size.height < many.size.height) }
            let matches = try render("filtered", choices + extra, query: "en SDH")
            let none = try render("no-matches", choices + extra, query: "en commentary")
            let offline = try render("last", choices + extra, online: false, query: "Version 48")
            #expect(matches.size == many.size && none.size == many.size && offline.size == many.size)

            // ImageRenderer doesn't host UIScrollView. Capture the *same*
            // ForEach separately, including rows beyond the first viewport.
            let long = panel(choices + extra, container: window)
            let rows = VStack(spacing: 4) { long.trackRows(long.orderedChoices) }
                .frame(width: many.size.width - 24).padding(.horizontal, 12)
                .foregroundStyle(.white).background(Color(white: 0.07))
                .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
            let column = try #require(ImageRenderer(content: rows).uiImage)
            #expect(column.size.height >= CGFloat(long.choices.count) * VPSpace.minTapTarget)
            #expect(long.orderedChoices.first?.id == .native("2") && long.orderedChoices.last?.id == .loaded(48))
            if let path = ProcessInfo.processInfo.environment["VPSTUDIO_DOCK_OUT"] {
                try #require(column.pngData()).write(to: URL(fileURLWithPath: path)
                    .appendingPathComponent("track-column-\(size).png"))
            }
        }
    }
    #endif
}
