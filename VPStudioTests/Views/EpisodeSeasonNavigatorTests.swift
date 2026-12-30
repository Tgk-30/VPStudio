import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Episode season navigation")
struct EpisodeSeasonNavigatorTests {
    private func season(_ number: Int, count: Int = 8, name: String? = nil) -> Season {
        Season(id: number, seasonNumber: number, name: name ?? "Season \(number)", episodeCount: count)
    }

    @Test func longCatalogShowsTheActualSelectedSeasonAndPreservesTheChoices() throws {
        let late = season(18, count: 24, name: "The Final Arc")
        let values = [late, season(0, name: "Specials"), season(1000), season(-1), season(42)]
            + (1...17).reversed().map { season($0) } + [season(18, count: 1)]
        let guide = EpisodeSeasonGuide(seasons: values, selectedNumber: 18)
        #expect(guide.presentation(atAccessibilitySize: false) == .picker)
        #expect(guide.presentation(atAccessibilitySize: true) == .picker)
        #expect(guide.seasons.map(\.seasonNumber) == Array(0...18) + [42])
        #expect(guide.selected == late)
        #expect(EpisodeSeasonGuide.episodeCount(for: late) == "24 episodes")
        #expect(EpisodeSeasonGuide.alternateName(for: late) == "The Final Arc")
        #expect(EpisodeSeasonGuide.alternateName(for: guide.seasons[0]) == nil)
        #expect(guide.allowsSelection(0) && guide.allowsSelection(42))
        #expect(!guide.allowsSelection(18) && !guide.allowsSelection(19) && !guide.allowsSelection(1000))
    }

    @Test func shortGuideKeepsQuickChoiceButCanReflowAndUnavailableDoesNotLie() {
        let choices = [season(4, count: 1), season(9, count: 0)]
        let active = EpisodeSeasonGuide(seasons: choices, selectedNumber: 4)
        #expect(active.presentation(atAccessibilitySize: false) == .adaptive)
        #expect(active.presentation(atAccessibilitySize: true) == .picker)
        #expect(EpisodeSeasonGuide.episodeCount(for: choices[0]) == "1 episode")
        #expect(EpisodeSeasonGuide.episodeCount(for: choices[1]) == nil)
        let missing = EpisodeSeasonGuide(seasons: choices, selectedNumber: 1)
        #expect(missing.selected == nil && missing.presentation(atAccessibilitySize: false) == .picker)
        #expect(missing.allowsSelection(4) && !missing.allowsSelection(1))
        #expect(EpisodeSeasonGuide(seasons: [season(9)], selectedNumber: 9).presentation(atAccessibilitySize: false) == .summary)
        #expect(EpisodeSeasonGuide(seasons: [season(9)], selectedNumber: 4).presentation(atAccessibilitySize: false) == .picker)
        let empty = EpisodeSeasonGuide(seasons: [], selectedNumber: 4)
        #expect(empty.presentation(atAccessibilitySize: false) == .hidden && !empty.allowsSelection(4))
    }

    @Test func filterFindsBothSeasonNumbersAndCatalogNamesWithoutChangingTheSelectedSeason() {
        let guide = EpisodeSeasonGuide(seasons: [season(18, name: "Final Écho Arc"), season(4, name: "Island Arc"),
                                                season(0, name: "Specials"), season(42)], selectedNumber: 18)
        #expect(guide.matching(" 18 ").map(\.seasonNumber) == [18])
        #expect(guide.matching("echo").map(\.seasonNumber) == [18])
        #expect(guide.matching("arc").map(\.seasonNumber) == [4, 18])
        #expect(guide.matching("specials").map(\.seasonNumber) == [0])
        #expect(guide.matching("401").isEmpty)
        #expect(guide.matching(" ").map(\.seasonNumber) == [0, 4, 18, 42])
        #expect(guide.selected?.seasonNumber == 18)
    }

    @Test func theSeasonLabelAppearsOnceWithoutBreakingFullGuideNameSearch() {
        let name = "Bleach: Thousand-Year Blood War · Season 17"
        let row = season(17, name: name)
        let guide = EpisodeSeasonGuide(seasons: [row, season(16)], selectedNumber: 17)
        #expect(EpisodeSeasonGuide.alternateName(for: row) == "Bleach: Thousand-Year Blood War")
        #expect(guide.matching(name) == [row])
        #expect(guide.matching("Season 17") == [row])
        #expect(EpisodeSeasonGuide.alternateName(for: season(18, name: name)) == name)
        #expect(EpisodeSeasonGuide.alternateName(for: season(17, name: "Season 17")) == nil)
    }

    @Test func searchesTargetAnExactSeasonOrAliasAndClearingReturnsToTheSelectedSeason() {
        let rows = (0...22).map { n in
            season(n, name: n == 17 || n == 18 ? "Bleach: Thousand-Year Blood War · Season \(n)" : nil)
        }
        let guide = EpisodeSeasonGuide(seasons: rows, selectedNumber: 18)
        for query in ["Bleach TYBW", "Bleach Thousand Year Blood Wars", "tybw", "thousand year", "Bleach Sennen Kessen-hen"] {
            #expect(guide.matching(query).map(\.seasonNumber) == [17, 18])
            #expect(guide.scrollTarget(for: query) == 17)
        }
        for query in ["1", "S01", "s 1", "Season 1", "Ｓ０１"] {
            #expect(guide.matching(query).map(\.seasonNumber) == [1])
        }
        #expect(guide.matching("S00").map(\.seasonNumber) == [0])
        #expect(guide.scrollTarget(for: "S17") == 17)
        #expect(guide.scrollTarget(for: "S49") == nil)
        #expect(guide.scrollTarget(for: "") == 18)
        #expect(guide.scrollTarget(for: "  ") == 18)
        #expect(guide.selected?.seasonNumber == 18)
    }

    @Test func aPickerCanOnlyAcceptAnAvailableChoiceFromItsOwnPresentation() {
        let guide = EpisodeSeasonGuide(seasons: [season(4), season(18), season(42)], selectedNumber: 18)
        let request = EpisodeSeasonPickerRequest(guide: guide)
        let replacement = EpisodeSeasonPickerRequest(guide: guide)
        #expect(request.admits(42, activeID: request.id, current: guide, isDisabled: false))
        #expect(!request.admits(42, activeID: replacement.id, current: guide, isDisabled: false))
        #expect(!request.admits(42, activeID: nil, current: guide, isDisabled: false))
        #expect(!request.admits(42, activeID: request.id, current: guide, isDisabled: true))
        #expect(!request.admits(18, activeID: request.id, current: guide, isDisabled: false))
        #expect(!request.admits(99, activeID: request.id, current: guide, isDisabled: false))
        let changed = EpisodeSeasonGuide(seasons: [season(4), season(18), season(42)], selectedNumber: 4)
        #expect(!request.admits(42, activeID: request.id, current: changed, isDisabled: false))
    }

    @Test func stagingASeasonWaitsForDismissalAndOnlyCommitsOnce() throws {
        let guide = EpisodeSeasonGuide(seasons: [season(4), season(18), season(42)], selectedNumber: 4)
        var picker = EpisodeSeasonPickerHandoff()
        picker.present(guide, isDisabled: false)
        let opened = try #require(picker.presented)
        let premature = picker.finishDismissal(opened.id, current: guide, isDisabled: false)
        #expect(premature == nil)
        picker.stage(18, for: opened.id, current: guide, isDisabled: false)
        #expect(picker.presented == nil && picker.isBusy)
        picker.dismissWithoutChoice(opened.id) // A late nil from the presentation binding.
        picker.stage(42, for: opened.id, current: guide, isDisabled: false)
        picker.present(guide, isDisabled: false)
        #expect(picker.presented == nil)
        let wrongOwner = picker.finishDismissal(UUID(), current: guide, isDisabled: false)
        #expect(wrongOwner == nil && picker.requestID == opened.id)
        let accepted = picker.finishDismissal(opened.id, current: guide, isDisabled: false)
        #expect(accepted == 18 && !picker.isBusy)
        let duplicate = picker.finishDismissal(opened.id, current: guide, isDisabled: false)
        #expect(duplicate == nil)
    }

    @Test(arguments: ["changed", "disabled", "retired"])
    func dismissalCannotCommitAnInvalidatedSeason(reason: String) throws {
        let seasons = [season(4), season(18)]
        let guide = EpisodeSeasonGuide(seasons: seasons, selectedNumber: 4)
        let changed = EpisodeSeasonGuide(seasons: seasons, selectedNumber: 18)
        var picker = EpisodeSeasonPickerHandoff()
        picker.present(guide, isDisabled: false)
        let opened = try #require(picker.presented)
        picker.stage(18, for: opened.id, current: guide, isDisabled: false)
        if reason == "retired" { picker.invalidate() }
        let result = picker.finishDismissal(opened.id, current: reason == "changed" ? changed : guide, isDisabled: reason == "disabled")
        #expect(result == nil && !picker.isBusy)
    }

    @Test func closingWithoutAChoiceDoesNotPublishAndAnOlderPickerCannotCloseTheNextOne() throws {
        let guide = EpisodeSeasonGuide(seasons: [season(4), season(18)], selectedNumber: 4)
        var picker = EpisodeSeasonPickerHandoff()
        picker.present(guide, isDisabled: false)
        let first = try #require(picker.presented)
        picker.dismissWithoutChoice(first.id)
        let result = picker.finishDismissal(first.id, current: guide, isDisabled: false)
        #expect(result == nil)
        picker.present(guide, isDisabled: false)
        let reopened = try #require(picker.presented)
        picker.stage(18, for: first.id, current: guide, isDisabled: false)
        picker.dismissWithoutChoice(first.id)
        #expect(reopened.id != first.id && picker.presented?.id == reopened.id)
    }

    #if os(visionOS)
    @Test(arguments: [false, true])
    @MainActor
    func compactSeasonPromptAndFilteredChoicesFitWithoutStartingAnAction(largest: Bool) throws {
        let seasons = (1...24).map {
            season($0, count: 24, name: $0 == 18 ? "The Final Écho Arc" : $0 == 22 ? "An Island Arc" : nil)
        }
        let guide = EpisodeSeasonGuide(seasons: seasons, selectedNumber: 18)
        let width: CGFloat = largest ? 440 : 640
        let onSelect: (Int) -> Void = { _ in Issue.record("A render must not switch seasons") }
        let nav = EpisodeSeasonNavigator(seasons: seasons, selectedNumber: 18, accessibilityID: "episode.season", onSelect: onSelect)
        let rows = VStack(alignment: .leading, spacing: VPSpace.normal) {
            VPPageHeading(title: "Choose a Season")
            EpisodeSeasonPickerChoices(guide: guide, search: "Arc", accessibilityID: "episode.season", onSelect: onSelect)
        }
        try capture(nav, width: width, largest: largest, name: "prompt")
        try capture(rows, width: width, largest: largest, name: "filtered")
    }

    @MainActor
    private func capture(_ view: some View, width: CGFloat, largest: Bool, name: String) throws {
        let surface = view.padding(VPSpace.normal)
            .frame(width: width, alignment: .leading)
            .background(VPColor.abyss)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        let renderer = ImageRenderer(content: surface)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == width && image.size.height >= VPSpace.minTapTarget)
        if let dir = ProcessInfo.processInfo.environment["VPSTUDIO_SEASON_PICKER_RENDER"] {
            try #require(image.pngData()).write(to: URL(fileURLWithPath: dir)
                .appendingPathComponent("\(name)-\(largest ? "largest" : "standard").png"))
        }
    }
    #endif

    @Test @MainActor func playingSeasonAfterResumeCanBeSeenThenReturnFromAnotherSeason() async throws {
        let catalog = (1...27).map { season($0) }
        let actualEpisodeID = "show-s18e5"
        let position = WatchHistory(id: "saved", mediaId: "show", episodeId: actualEpisodeID, title: "Show",
                                    progress: 75, duration: 1800, watchedAt: .now, isCompleted: false)
        let model = PlayerEpisodeBrowserModel(preferredSeason: 1, currentEpisodeID: actualEpisodeID, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { selected in
                [Episode(id: "show-s\(selected)e5", mediaId: "show", seasonNumber: selected, episodeNumber: 5)]
            }, seasons: { catalog })
        }, loadHistory: { rows in rows.contains { $0.id == actualEpisodeID } ? [actualEpisodeID: position] : [:] })

        await model.load()
        let loaded = EpisodeSeasonGuide(seasons: model.seasons, selectedNumber: model.selectedSeason)
        #expect(loaded.selected?.seasonNumber == 18)
        #expect(loaded.presentation(atAccessibilitySize: false) == .picker)
        #expect(model.playingEpisode?.id == actualEpisodeID && model.watchStates[actualEpisodeID] == position)
        #expect(loaded.allowsSelection(23))
        await model.selectSeason(23)
        let browsed = EpisodeSeasonGuide(seasons: model.seasons, selectedNumber: model.selectedSeason)
        #expect(browsed.selected?.seasonNumber == 23)
        #expect(model.episodes.map(\.id) == ["show-s23e5"] && model.watchStates.isEmpty)
        #expect(model.confirmedPlayingEpisode?.id == actualEpisodeID && model.jumpToPlayingSeason == 18)
        let playing = try #require(model.jumpToPlayingSeason)
        #expect(browsed.allowsSelection(playing))
        await model.selectSeason(playing)
        #expect(model.episodes.map(\.id) == [actualEpisodeID])
        #expect(model.watchStates[actualEpisodeID] == position)
    }

}
