import SwiftUI
import Testing
@testable import VPStudio

@MainActor @Suite("Chapter dock shortcut")
struct PlayerChapterDockTests {
    private typealias Chapter = VPPlayerEngine.ChapterInfo
    private typealias Layout = PlayerChromeLayoutPolicy
    private let chapters = [
        Chapter(id: 2, title: "Previous episode", startTime: 0, endTime: 120),
        Chapter(id: 5, title: "The Lighthouse", startTime: 120, endTime: 151.25),
        Chapter(id: 9, title: "Across the Bay", startTime: 151.25, endTime: 210),
        Chapter(id: 17, title: "The Long Way Home", startTime: 210, endTime: 240),
        Chapter(id: 19, title: "Following episode", startTime: 240, endTime: 300)
    ]

    private func episode() throws -> PlayerChapterBrowserScope {
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 6))
        return .episode(id: "six", coordinate: coordinate, interval: 120..<240)
    }

    @Test func onlyWindowedSeekableChaptersOfferAPin() throws {
        let scope = try episode()
        let context = PlayerChapterJumpContext(sourceRevision: UUID(), expansionID: nil, scope: scope)
        #expect(context.offersDockShortcut(chapters: chapters, duration: 300))
        #expect(!context.offersDockShortcut(chapters: [], duration: 300))
        #expect(!context.offersDockShortcut(chapters: [chapters[0], chapters[4]], duration: 300))
        for duration in [0, 120, .nan, .infinity] as [TimeInterval] {
            #expect(!context.offersDockShortcut(chapters: chapters, duration: duration))
        }
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 6))
        let unknown = PlayerChapterJumpContext(sourceRevision: UUID(), expansionID: nil,
            scope: .unverified(id: "six", coordinate: coordinate))
        #expect(!unknown.offersDockShortcut(chapters: chapters, duration: 300))
        let expanded = PlayerChapterJumpContext(sourceRevision: context.sourceRevision, expansionID: UUID(), scope: scope)
        #expect(!expanded.offersDockShortcut(chapters: chapters, duration: 300))
        #expect(context.target(for: chapters[2], current: expanded, chapters: chapters, duration: 300) == nil)
        #expect(context.target(for: chapters[2], current: context, chapters: chapters, duration: 300) == 151.25)
        #expect(scope.displayTime(for: chapters[2]) == 31.25)
    }

    @Test func currentAndNextFollowAuthoredBoundariesNotIDsOrNeighboringEpisodes() throws {
        let scope = try episode()
        for time in [0, 119.99, 240, 300, .nan, .infinity] as [TimeInterval] {
            let outside = scope.position(in: chapters, at: time, duration: 300)
            #expect(outside.current == nil && outside.next == nil)
        }
        let before = scope.position(in: chapters, at: 151.249, duration: 300)
        #expect(before.current == 5 && before.next == 9)
        let boundary = scope.position(in: chapters, at: 151.25, duration: 300)
        #expect(boundary.current == 9 && boundary.next == 17)
        let last = scope.position(in: chapters, at: 210, duration: 300)
        #expect(last.current == 17 && last.next == nil)
        let movie = PlayerChapterBrowserScope.wholeFile
        let intro = movie.position(in: Array(chapters.dropFirst()), at: 0, duration: 300)
        #expect(intro.current == nil && intro.next == 5)
        #expect(movie.position(in: chapters, at: 152, duration: 210).next == nil)
    }

    @Test func automaticUsesMovieSpaceWithoutTakingTransportOrSeriesSlots() {
        let movie = Layout.DockAvailability(episodes: false, audio: true, window: .auto,
            versionsAvailable: true, chaptersAvailable: true)
        let plan = Layout.dockPlan(width: 840, hasEpisodes: false, preferences: .standard, shortcuts: movie)
        #expect(plan.shortcuts == [.audio, .chapters])
        #expect(plan.showsSpeedInRow && plan.showsInlineVolume)
        let series = Layout.DockAvailability(episodes: true, audio: true, window: .auto,
            versionsAvailable: true, chaptersAvailable: true)
        #expect(Layout.dockPlan(width: 840, hasEpisodes: true, preferences: .standard,
            shortcuts: series).shortcuts == [.episodes, .audio])
        for layout in PlayerControlPreferences.Layout.allCases {
            var preferences = PlayerControlPreferences.standard
            preferences.layout = layout
            for large in [true, false] {
                for width in stride(from: CGFloat(400), through: 840, by: 4) {
                    let base = Layout.dockPlan(width: width, hasEpisodes: false, preferences: preferences,
                        usesAccessibilityText: large)
                    let enhanced = Layout.dockPlan(width: width, hasEpisodes: false, preferences: preferences,
                        shortcuts: movie, usesAccessibilityText: large)
                    #expect(enhanced.showsInlineVolume == base.showsInlineVolume)
                    #expect(enhanced.showsSpeedInRow == base.showsSpeedInRow)
                    #expect(!enhanced.showsInlineVolume || enhanced.shortcuts.count <= Layout.extraSlotsBesideVolume)
                }
            }
        }
    }

    @Test func chapterPinSurvivesAnUnavailableTitleAndNeverCrowdsOutNext() {
        var preferences = PlayerControlPreferences.standard
        preferences.toggleDockShortcut(.chapters)
        preferences.toggleDockShortcut(.episodes)
        let saved = PlayerControlPreferences.decode(preferences.encoded)
        #expect(saved.dockPins == [.chapters, .episodes])
        var choices = Layout.DockAvailability(episodes: true, audio: false, window: nil)
        func plan(_ width: CGFloat) -> Layout.DockPlan {
            Layout.dockPlan(width: width, hasEpisodes: true, preferences: saved, shortcuts: choices)
        }
        #expect(plan(840).shortcuts == [.episodes])
        choices.chaptersAvailable = true
        #expect(plan(840).shortcuts == [.chapters, .episodes])
        // Comfortable reserves a separate 8 pt gap for the shortcuts.
        #expect(plan(532).shortcuts == [.chapters])
        #expect(plan(531.5).shortcuts.isEmpty && plan(531.5).showsNextInRow)
        preferences.dockShortcut = .off
        #expect(Layout.dockPlan(width: 840, hasEpisodes: true, preferences: preferences, shortcuts: choices).shortcuts.isEmpty)
    }

    @Test func pinOpensAStableBrowserAndOnlyAValidatedChapterSelectionDismissesIt() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let player = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"),
                                encoding: .utf8)
        let buttons = try #require(player.range(of: "private func dockShortcutButton("))
        let pin = try #require(player.range(of: "case .chapters:", range: buttons.upperBound..<player.endIndex))
        let end = try #require(player.range(of: "case .audio:", range: pin.upperBound..<player.endIndex))
        let action = player[pin.upperBound..<end.lowerBound]
        for gate in ["context == chapterJumpContext(expanded: false)", "transportDockPlan.shortcuts.contains(.chapters)",
                     "!isScrubbing", "!isModalOverDockPresented", "pendingNativeExpansionRequestID == nil",
                     "dockPage = .chapters(context)", "isShowingPlaybackOptionsPopover = true"] {
            #expect(action.contains(gate))
        }
        #expect(!action.contains("seek(") && !action.contains("jumpToChapter("))
        #expect(player.contains("case .chapters(let context): AnyView(playbackChapterOptions(context))"))
        #expect(player.contains("case .chapters(let context) = dockPage, context.sourceRevision != revision"))
        let open = try #require(player.range(of: "private func playbackChapterOptions("))
        let anchor = try #require(player.range(of: "proxy.scrollTo(id, anchor: .center)", range: open.upperBound..<player.endIndex))
        #expect(player[open.upperBound..<anchor.lowerBound].contains(".onAppear"))
        let check = try #require(player.range(of: "guard let time = context.target(for: chapter"))
        let seek = try #require(player.range(of: "seek(to: time)", range: check.upperBound..<player.endIndex))
        #expect(player[seek.upperBound...].hasPrefix("\n        if context.expansionID == nil && isShowingPlaybackOptionsPopover { dismissPlaybackOptionsPopover() }"))
    }

    #if os(visionOS)
    @Test func chapterRowsAndDockRenderAtStandardAndAccessibilitySizes() throws {
        let scope = try episode()
        let position = scope.position(in: chapters, at: 153, duration: 300)
        let context = try #require(PlayerDockPreviewContext(size: .init(width: 960, height: 540),
            reservesEpisodeSpace: false, hasNextEpisode: false, mediaTitle: "The Lighthouse"))
        for size in [DynamicTypeSize.large, .accessibility5] {
            let panel = VStack(alignment: .leading, spacing: 18) {
                PlayerWindowDockPreview(preferences: .standard, context: context)
                ForEach(chapters.filter { scope.contains($0.startTime) }) { chapter in
                    PlayerChapterOptionLabel(chapter: chapter, isCurrent: chapter.id == position.current,
                        isNext: chapter.id == position.next, displayStart: scope.displayTime(for: chapter))
                        .frame(width: 380, alignment: .leading)
                        .padding(12).background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
                }
            }
            .padding(16).frame(width: 600).background(VPColor.abyss)
            .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
            let rendered = try #require(ImageRenderer(content: panel).uiImage)
            #expect(rendered.size.width == 600 && rendered.size.height > 300)
            if let out = ProcessInfo.processInfo.environment["VPSTUDIO_DOCK_OUT"] {
                let file = URL(fileURLWithPath: out).appending(path: "chapters-\(size).png")
                try #require(rendered.pngData()).write(to: file)
            }
        }
    }
    #endif
}
