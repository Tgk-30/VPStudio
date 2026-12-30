import Foundation
import SwiftUI
import Testing
#if os(visionOS)
import UIKit
#endif
@testable import VPStudio

@MainActor
@Suite("Reveal the verified next-season premiere")
struct PlayerNextSeasonGuideTests {
    private let playing = Episode(id: "show-s2e2", mediaId: "show", seasonNumber: 2, episodeNumber: 2, title: "The Finale")
    private let premiere = Episode(id: "premiere-opaque", mediaId: "show", seasonNumber: 3, episodeNumber: 1,
                                   title: "The Long Road Back to the Observatory")

    @Test func explicitRevealUsesTheExactPremiereAndDoesNotOpenPlayback() async throws {
        let guide = model()
        let candidate = PlayerSessionRequest.NextEpisodeCandidate(episode: premiere)
        #expect(guide.nextSeasonTarget(for: candidate) == nil)
        await guide.load()
        #expect(guide.selectedSeason == 2)
        #expect(guide.catalogScrollEpisodeID(for: .opening, controlsScrollWithList: false, isFiltering: false) == playing.id)
        let target = try #require(guide.nextSeasonTarget(for: candidate))
        #expect(target.episodeID == premiere.id && target.shortLabel == "S03E01" && target.title == premiere.displayTitle)
        var scroll = PlayerEpisodeCatalogScroll()
        scroll.navigate(to: .nextSeason(target), season: target.coordinate.season)
        #expect(scroll.pendingCommand(in: guide, controlsScrollWithList: false, isFinding: false) == nil)
        await guide.selectSeason(target.coordinate.season)
        #expect(guide.playingSeason == 2)
        #expect(guide.selectedSeason == 3)
        #expect(guide.playingEpisode == nil)
        let command = try #require(scroll.pendingCommand(in: guide, controlsScrollWithList: false, isFinding: false))
        #expect(command.anchor == .episode(premiere.id))
        #expect(scroll.pendingCommand(in: guide, controlsScrollWithList: true, isFinding: true) == nil)
        let consumed = scroll.consume(command)
        #expect(consumed)
        #expect(scroll.pendingCommand(in: guide, controlsScrollWithList: true, isFinding: false) == nil)
    }

    @Test(arguments: ["other-identity", "other-show", "other-number"])
    func mismatchedPremiereDoesNotAnchorToAnotherEpisode(mismatch: String) async throws {
        var row = premiere
        switch mismatch {
        case "other-identity": row.id = "different-catalog-row"
        case "other-show": row.mediaId = "other-show"
        default: row.episodeNumber = 2
        }
        let guide = model(nextSeason: [row])
        await guide.load()
        let target = try #require(guide.nextSeasonTarget(for: .init(episode: premiere)))
        var scroll = PlayerEpisodeCatalogScroll()
        scroll.navigate(to: .nextSeason(target), season: 3)
        await guide.selectSeason(3)
        #expect(guide.episodeID(for: target) == nil)
        #expect(scroll.pendingCommand(in: guide, controlsScrollWithList: false, isFinding: false)?.anchor == .start)
    }

    @Test func aKnownNextCandidateDoesNotOverrideAGapOrAChangedGuide() async {
        let valid = model()
        await valid.load()
        #expect(valid.nextSeasonTarget(for: nil) == nil)
        #expect(valid.nextSeasonTarget(for: .init(episodeId: "show-s3e2", seasonNumber: 3, episodeNumber: 1, title: "Wrong")) == nil)
        #expect(valid.nextSeasonTarget(for: .init(episodeId: "show-s4e1", seasonNumber: 4, episodeNumber: 1, title: "Too far")) == nil)
        await valid.selectSeason(3)
        #expect(valid.nextSeasonTarget(for: .init(episode: premiere)) == nil)

        let sparse = model(currentSeasonCount: 4, extraCurrentEpisode: .init(id: "show-s2e4", mediaId: "show",
            seasonNumber: 2, episodeNumber: 4, title: "Not a verified finale"))
        await sparse.load()
        #expect(sparse.nextSeasonTarget(for: .init(episode: premiere)) == nil)
    }

    @Test func manualScrollOrNewSeasonSelectionRetiresAQueuedReveal() async throws {
        let guide = model()
        await guide.load()
        let target = try #require(guide.nextSeasonTarget(for: .init(episode: premiere)))
        var scroll = PlayerEpisodeCatalogScroll()
        scroll.navigate(to: .nextSeason(target), season: 3)
        scroll.takeControl()
        await guide.selectSeason(3)
        #expect(scroll.pendingCommand(in: guide, controlsScrollWithList: true, isFinding: false) == nil)

        scroll.navigate(to: .nextSeason(target), season: 3)
        let command = try #require(scroll.pendingCommand(in: guide, controlsScrollWithList: true, isFinding: false))
        scroll.navigate(to: .seasonBeginning, season: 2)
        let stale = scroll.consume(command)
        #expect(!stale)
        await guide.selectSeason(2)
        #expect(scroll.pendingCommand(in: guide, controlsScrollWithList: true, isFinding: false)?.anchor == .start)
    }

    #if os(visionOS)
    @Test func rendersTheEpisodeTitleAndNonPlaybackActionAtBothTextSizes() async throws {
        let path = ProcessInfo.processInfo.environment["VPSTUDIO_TEST_NEXT_SEASON_RENDER"]
        let guide = model()
        await guide.load()
        let target = try #require(guide.nextSeasonTarget(for: .init(episode: premiere)))
        let sizes: [(String, DynamicTypeSize, CGFloat)] = [("standard", .large, 570), ("largest", .accessibility5, 410)]
        for (name, textSize, width) in sizes {
            var reveals = 0
            let card = PlayerEpisodeNextSeasonCard(target: target) { reveals += 1 }
                .frame(width: width)
                .padding(14)
                .background(Color(red: 0.075, green: 0.080, blue: 0.105))
                .environment(\.dynamicTypeSize, textSize)
                .environment(\.colorScheme, .dark)
            let host = SwiftUIViewDiagnosticHost.LiveHost(card)
            defer { host.close() }
            let text = host.accessibleText()
            #expect(text.contains(target.title), "\(text)")
            #expect(host.activate("Show S03E01 in the episode guide"))
            #expect(reveals == 1 && guide.playingSeason == 2)
            guard let path else { continue }
            let renderer = ImageRenderer(content: card)
            renderer.scale = 2
            let png = try #require(renderer.uiImage?.pngData())
            try png.write(to: URL(fileURLWithPath: path).appending(path: "premiere-\(name).png"))
        }
    }

    @Test func rendersTheMissingOpenerCheckAndInlineFailureAtBothTextSizes() throws {
        guard let path = ProcessInfo.processInfo.environment["VPSTUDIO_TEST_NEXT_SEASON_RENDER"] else { return }
        let sizes: [(String, DynamicTypeSize, CGFloat)] = [("standard", .large, 570), ("largest", .accessibility5, 410)]
        let stages: [(String, PlayerEpisodeBrowserModel.SeasonRefresh)] = [
            ("missing", .idle), ("failed", .failed("The episode guide took too long to respond. Try again."))
        ]
        var checks = 0
        for (name, textSize, width) in sizes {
            for (stage, refresh) in stages {
                let card = PlayerEpisodeNextSeasonRefreshNotice(label: "S03E01", refresh: refresh) { checks += 1 }
                    .padding(16)
                    .frame(width: width, alignment: .leading)
                    .background(Color(red: 0.075, green: 0.080, blue: 0.105))
                    .environment(\.dynamicTypeSize, textSize)
                    .environment(\.colorScheme, .dark)
                let renderer = ImageRenderer(content: card)
                renderer.scale = 2
                let image = try #require(renderer.uiImage)
                #expect(image.cgImage?.width == Int(width * 2))
                try #require(image.pngData()).write(to: URL(fileURLWithPath: path).appending(path: "opener-\(stage)-\(name).png"))
            }
        }
        #expect(checks == 0)
    }
    #endif

    private func model(nextSeason: [Episode]? = nil, currentSeasonCount: Int = 2,
                       extraCurrentEpisode: Episode? = nil) -> PlayerEpisodeBrowserModel {
        let current = [Episode(id: "show-s2e1", mediaId: "show", seasonNumber: 2, episodeNumber: 1)] + [playing]
            + [extraCurrentEpisode].compactMap { $0 }
        let next = nextSeason ?? [premiere, Episode(id: "show-s3e2", mediaId: "show", seasonNumber: 3, episodeNumber: 2)]
        return PlayerEpisodeBrowserModel(preferredSeason: 2, currentEpisodeID: playing.id, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { $0 == 2 ? current : next }, seasons: {
                [Season(id: 2, seasonNumber: 2, name: "Season 2", episodeCount: currentSeasonCount),
                 Season(id: 3, seasonNumber: 3, name: "Season 3", episodeCount: 2)]
            })
        }, loadHistory: { _ in [:] })
    }
}
