import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

@MainActor
@Suite("Episode guide shown resume")
struct PlayerEpisodeShownResumeTests {
    private let episode = Episode(id: "episode-omdb-tt7654321", mediaId: "series-omdb-tt7654320",
        seasonNumber: 2, episodeNumber: 3, title: "The next stop")

    @Test func combinedFileShowsEpisodeTimeWithoutChangingItsSavedSourceTime() {
        let history = checkpoint(at: 462)
        #expect(WatchProgressResumePolicy.resumeTime(for: history) == 462)
        #expect(PlayerEpisodeBrowserModel.status(history) == "Resume from 1:12")
        #expect(PlayerEpisodeBrowserModel.status(history, lastChecked: true) == "Last known position: 1:12")
    }

    @Test func catalogPlaybackUsesTheDisplayedCheckpointEvenIfTheModelRefreshesBeforeTheTap() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let ui = root.appendingPathComponent("VPStudio/Views/Windows/Player", isDirectory: true)
        let sheet = try String(contentsOf: ui.appendingPathComponent("PlayerEpisodesSheet.swift"), encoding: .utf8)
        let player = try String(contentsOf: ui.appendingPathComponent("PlayerView.swift"), encoding: .utf8)
        #expect(sheet.contains("onPlay: { select(.init(episode: episode, choice: choice, shownHistory: history)) }"))
        #expect(sheet.contains("activateOpeningShortcut(episode, choice: choice, shownHistory: history)"))
        #expect(sheet.contains(".catalog(shownHistory: selection.shownHistory)"))
        #expect(sheet.contains("onRetry: { select(failed) }"))
        let selection = try #require(player.range(of: "case .catalog(let shownHistory):"))
        let next = try #require(player.range(of: "try Task.checkCancellation()", range: selection.upperBound..<player.endIndex))
        let catalog = player[selection.lowerBound..<next.lowerBound]
        #expect(catalog.contains("shownHistory: includesProgress ? shownHistory : nil"))
        #expect(!catalog.contains("model.watchStates[episode.id]"))
    }

    @Test func compactBookmarkRecoveryScrollsIntoViewInsteadOfTakingOverTheGuide() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerEpisodesSheet.swift")
        let sheet = try String(contentsOf: url, encoding: .utf8)
        let owner = try #require(sheet.range(of: "private var inlinePositionRecoveryID:"))
        let workspace = try #require(sheet.range(of: "private var savedGuideContext:", range: owner.upperBound..<sheet.endIndex))
        let scope = sheet[owner.lowerBound..<workspace.lowerBound]
        #expect(scope.contains("controlsScrollWithList, case .changedPosition = selectionFailure"))
        #expect(scope.contains("return selectionID"))
        let browser = try #require(sheet.range(of: "private var catalogBrowser: some View"))
        let scroll = try #require(sheet.range(of: "ScrollView {", range: browser.upperBound..<sheet.endIndex))
        let inline = try #require(sheet.range(of: ".id(PlayerEpisodeCatalogScroll.Anchor.positionRecovery)",
                                              range: scroll.upperBound..<sheet.endIndex))
        let task = try #require(sheet.range(of: ".task(id: inlineRecoveryID)", range: inline.upperBound..<sheet.endIndex))
        let footer = try #require(sheet.range(of: "if inlineRecoveryID == nil, resolvingEpisode != nil || selectionFailure != nil",
                                              range: task.upperBound..<sheet.endIndex))
        #expect(sheet[scroll.lowerBound..<inline.upperBound].contains("if inlineRecoveryID != nil"))
        #expect(sheet[task.lowerBound..<footer.lowerBound].contains("inlinePositionRecoveryID == inlineRecoveryID"))
        #expect(sheet[task.lowerBound..<footer.lowerBound].contains("scrollTo(PlayerEpisodeCatalogScroll.Anchor.positionRecovery"))
    }

    #if !QA_BEFORE_EPISODE_SHOWN_RESUME
    @Test func refreshedChoiceOwnsOnlyTheSameEpisodeAndConfirmedCurrentHistory() async throws {
        let target = episode
        var current: WatchHistory? = checkpoint(at: 462)
        var fails = false
        let model = PlayerEpisodeBrowserModel(preferredSeason: 2, makeCatalog: {
            PlayerEpisodeCatalog(episodes: { _ in [target] },
                seasons: { [Season(id: 2, seasonNumber: 2, name: "Season 2", episodeCount: 3)] })
        }, loadHistory: { _ in
            guard !fails else { throw URLError(.cannotOpenFile) }
            return current.map { [target.id: $0] } ?? [:]
        })
        #expect(model.reviewedSelection(for: target) == nil)
        await model.load()
        let shown = try #require(model.reviewedSelection(for: target))
        #expect(shown.actionTitle == "Resume from 1:12")

        current = checkpoint(at: 513)
        await model.refreshHistory()
        let updated = try #require(model.reviewedSelection(for: target))
        #expect(updated.actionTitle == "Resume from 2:03")
        #expect(updated.shownHistory?.progress == 513 && shown.shownHistory?.progress == 462)

        let reusedID = Episode(id: target.id, mediaId: target.mediaId, seasonNumber: 3, episodeNumber: 3)
        #expect(model.reviewedSelection(for: reusedID) == nil)
        fails = true
        await model.refreshHistory()
        #expect(model.reviewedSelection(for: target) == nil)
        #expect(model.watchStates[target.id]?.progress == 513)
        fails = false
        current = nil
        await model.retryHistory()
        let fresh = try #require(model.reviewedSelection(for: target))
        #expect(fresh.actionTitle == "Play" && fresh.shownHistory == nil)
        current = checkpoint(at: 513, completed: true)
        await model.refreshHistory()
        let replay = try #require(model.reviewedSelection(for: target))
        #expect(replay.actionTitle == "Play Again" && replay.choice == .startOver)
        model.setIncludesProgress(false)
        #expect(model.reviewedSelection(for: target) == nil)
    }

    @Test(arguments: [false, true])
    func updatedPositionNoticeShowsTheNewActionAtStandardAndLargestText(largest: Bool) throws {
        let width: CGFloat = largest ? 390 : 600
        let title = PlayerEpisodeCatalogSelection(episode: episode, choice: .resume,
            shownHistory: checkpoint(at: 513)).actionTitle
        #expect(title == "Resume from 2:03")
        var invocations = 0
        for updated in [false, true] {
            let notice = PlayerEpisodePositionChangedNotice(episodeLabel: episode.shortLabel,
                actionTitle: updated ? title : nil) { invocations += 1 }
            let renderer = ImageRenderer(content: notice.padding(.horizontal, 22).padding(.vertical, 10)
                .frame(width: width)
                .background(Color(red: 0.08, green: 0.13, blue: 0.19))
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large))
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            let height = CGFloat(image.height) / renderer.scale
            #expect(CGFloat(image.width) / renderer.scale == width && height >= 50)
            #expect(height <= (largest ? 350 : 180) && invocations == 0)
            #if canImport(UIKit)
            if let root = ProcessInfo.processInfo.environment["VPSTUDIO_EPISODE_RECOVERY_RENDER"] {
                let dir = URL(fileURLWithPath: root, isDirectory: true)
                let name = (updated ? "updated-" : "without-confirmed-position-") + (largest ? "largest" : "standard")
                try #require(UIImage(cgImage: image).pngData()).write(to: dir.appendingPathComponent(name + ".png"))
            }
            #endif
            print("QA_EPISODE_RESUME_RECOVERY largest=\(largest) confirmed=\(updated) width=\(width) height=\(height)")
        }
    }
    #endif

    private func checkpoint(at time: TimeInterval, completed: Bool = false) -> WatchHistory {
        .init(id: "resume-s02e03", mediaId: episode.mediaId, episodeId: episode.id, title: "Night Shift",
            progress: time, duration: 900, watchedAt: Date(timeIntervalSinceReferenceDate: time),
            isCompleted: completed, episodeInterval: 390..<900)
    }
}
