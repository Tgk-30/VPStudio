import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

@MainActor
@Suite("Compact episode guide chrome")
struct PlayerEpisodeGuideChromeTests {
    @Test func compactControlsLeaveRoomForEpisodesAtLargestText() throws {
        var selections: [PlayerEpisodeWorkspace] = []
        let old = try render(LegacyPinnedControls(), width: 420, size: .accessibility5, name: "previous-pinned-largest")
        for workspace in PlayerEpisodeWorkspace.allCases {
            let control = PlayerEpisodeWorkspaceControl(workspace: workspace, prefersCompact: true) { selections.append($0) }
                .padding(.horizontal, 22).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
            let name = workspace == .catalog ? "new-catalog-largest" : "new-downloads-largest"
            let current = try render(control, width: 420, size: .accessibility5, name: name)
            #expect(current.width == old.width)
            #expect(current.height >= 76 && current.height <= 130)
            #expect(old.height - current.height >= 90)
            print("QA_GUIDE_CHROME workspace=\(workspace.rawValue) previous=\(old.height) current=\(current.height)")
        }
        #expect(selections.isEmpty)
    }

    @Test func regularControlAndScrollableExplanationsRenderSeparately() throws {
        let regular = PlayerEpisodeWorkspaceControl(workspace: .catalog, prefersCompact: false) { _ in }
        let full = try render(regular, width: 660, size: .large, name: "wide-workspaces")
        let offline = PlayerEpisodeGuideContext(displaysExpandedNotice: true, isDownloadsOnly: true, versionTitle: nil)
        let versions = PlayerEpisodeGuideContext(displaysExpandedNotice: true, isDownloadsOnly: false,
            versionTitle: "S02E04 – The Long Road Through the Mountains")
        let offlineSize = try render(offline, width: 390, size: .accessibility5, name: "inline-downloads-only")
        let versionSize = try render(versions, width: 390, size: .accessibility5, name: "inline-choice-version")
        #expect(full.width == 660 && full.height >= 60)
        #expect(offlineSize.height > 130 && versionSize.height > 130)
    }

    @Test func contextualCopyDoesNotTakeSpaceAboveEitherEpisodeScrollView() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = root.appendingPathComponent("VPStudio/Views/Windows/Player", isDirectory: true)
        let episodes = try String(contentsOf: source.appendingPathComponent("PlayerEpisodesSheet.swift"), encoding: .utf8)
        let saved = try String(contentsOf: source.appendingPathComponent("PlayerSavedEpisodesView.swift"), encoding: .utf8)
        let browser = try #require(episodes.range(of: "struct PlayerEpisodesSheet: View"))
        let content = try #require(episodes.range(of: "    var body: some View", range: browser.upperBound..<episodes.endIndex))
        let chrome = try #require(episodes.range(of: "                if showsSavedEpisodes {", range: content.upperBound..<episodes.endIndex))
        let pinned = episodes[content.lowerBound..<chrome.lowerBound]
        #expect(pinned.contains("PlayerEpisodeWorkspaceControl"))
        #expect(!pinned.contains("PlayerExpandedEpisodeNotice()") && !pinned.contains("PlayerDownloadsOnlyNotice()"))
        #expect(episodes.contains("coordinate: downloadVersionTarget?.downloadCoordinate, guideContext: savedGuideContext"))
        let catalogScroll = try #require(episodes.range(of: "            ScrollViewReader { reader in"))
        let catalogRows = try #require(episodes.range(of: "                        episodeList(", range: catalogScroll.upperBound..<episodes.endIndex))
        #expect(episodes[catalogScroll.lowerBound..<catalogRows.lowerBound].contains("PlayerExpandedEpisodeNotice()"))
        let savedShelf = try #require(saved.range(of: "struct PlayerSavedEpisodesShelf: View"))
        #expect(saved[savedShelf.lowerBound...].contains("ScrollView {\n                LazyVStack(alignment: .leading, spacing: 16) {\n                    if let guideContext { guideContext }"))
    }

    @Test func workspaceSwitchRetiresPlaybackActionsButKeepsFindAndTheWatchedFilter() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerEpisodesSheet.swift"),
                                encoding: .utf8)
        let start = try #require(source.range(of: "private func selectWorkspace("))
        let end = try #require(source.range(of: "private func header(", range: start.upperBound..<source.endIndex))
        let switcher = source[start.lowerBound..<end.lowerBound]
        #expect(switcher.contains("cancelSelection()") && switcher.contains("model.suspendCatalog()"))
        #expect(!switcher.contains("closeFinder()") && !switcher.contains("hidingWatchedSeason = nil"))
        let taskStart = try #require(source.range(of: ".task(id: CatalogTaskID("))
        let taskEnd = try #require(source.range(of: ".task(id: progressRetry)", range: taskStart.upperBound..<source.endIndex))
        let task = String(source[taskStart.lowerBound..<taskEnd.lowerBound])
        #expect(task.contains("if showsSavedEpisodes {"))
        #expect(task.contains("if downloadVersionTarget == nil { model.identifyPlayingEpisodeIfNeeded() }"))
        #expect(task.contains("return\n            }\n            await model.resumeCatalog()"))
        #expect(source.contains(".onChange(of: includesProgress) { _, value in\n            hidingWatchedSeason = nil"))
    }

    @Test(arguments: [false, true])
    func retainedFindAndWatchedRecoveryFitTheGuide(largest: Bool) throws {
        var actions = 0
        let width: CGFloat = largest ? 420 : 620
        let stack = VStack(alignment: .leading, spacing: VPSpace.normal) {
            PlayerEpisodeFinder(text: .constant("S02E05"), seasonLabel: "Season 2", matchCount: nil,
                suggestedSeason: nil, onShowSeason: { _ in actions += 1 }, onClose: { actions += 1 })
            PlayerEpisodeWatchFilterEmpty(isFinding: true, onShowWatched: { actions += 1 })
        }
        .padding(22)
        let size = try render(stack, width: width, size: largest ? .accessibility5 : .large,
                              name: "retained-episode-find-\(largest ? "largest" : "standard")")
        #expect(actions == 0 && size.width == width && size.height > 150)
    }

    @Test(arguments: [false, true], [false, true])
    func watchedRecoveryUsesACompactNoticeAtBothTextSizes(largest: Bool, finding: Bool) throws {
        var taps = 0
        let width: CGFloat = largest ? 380 : 620
        let view = PlayerEpisodeWatchFilterEmpty(isFinding: finding) { taps += 1 }
        let state = finding ? "matches" : "season"
        let font = largest ? "largest" : "standard"
        let size = try render(view, width: width, size: largest ? .accessibility5 : .large,
                              name: "watched-recovery-\(state)-\(font)")
        print("QA_WATCHED_RECOVERY state=\(state) text=\(font) width=\(size.width) height=\(size.height)")
        #expect(size.width == width && size.height >= VPSpace.minTapTarget && taps == 0)
        #expect(size.height <= (largest ? 235 : 125))
    }

    @Test func onlyTheResultsOwnShowWatchedWhenEveryMatchIsHidden() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerEpisodesSheet.swift"),
                                encoding: .utf8)
        let first = try #require(source.range(of: "private var catalogBrowser: some View"))
        let last = try #require(source.range(of: "@ViewBuilder private var catalogStatus", range: first.upperBound..<source.endIndex))
        let browser = source[first.lowerBound..<last.lowerBound]
        #expect(browser.components(separatedBy: "header(find: find, matches: matches, suggestedSeason: suggestedSeason)").count == 3)
        let h = try #require(source.range(of: "private func header("))
        let end = try #require(source.range(of: "private var openFinderButton", range: h.upperBound..<source.endIndex))
        let header = source[h.lowerBound..<end.lowerBound]
        #expect(header.contains("let showsWatchFilter = !matches.hasOnlyHiddenWatchedMatches"))
        #expect(header.components(separatedBy: "watchFilterButton").count == 4)
        #expect(header.components(separatedBy: "if showsWatchFilter { watchFilterButton }").count == 4)
        #expect(source.contains("if matches.hasOnlyHiddenWatchedMatches {\n                PlayerEpisodeWatchFilterEmpty(isFinding: find.isActive, onShowWatched: revealWatched)"))
        let notice = try #require(source.range(of: "struct PlayerEpisodeWatchFilterEmpty: View"))
        let sheet = try #require(source.range(of: "struct PlayerEpisodesSheet: View", range: notice.upperBound..<source.endIndex))
        #expect(source[notice.lowerBound..<sheet.lowerBound].contains(
            "PlayerEpisodeWatchFilterButton(isHidingWatched: true, onToggle: onShowWatched)"))
    }

    /// Reproduces the old pinned region from PlayerEpisodesSheet: the same
    /// expanded notice, two controls and the vertical fit fallback.
    private struct LegacyPinnedControls: View {
        var body: some View {
            VStack(spacing: 0) {
                PlayerExpandedEpisodeNotice().padding(.horizontal, 22).padding(.vertical, 10)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { buttons }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 6) { buttons }
                }
                .padding(.horizontal, 22).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }

        private var buttons: some View {
            ForEach(PlayerEpisodeWorkspace.allCases) { workspace in
                Button {} label: {
                    Label(workspace.rawValue, systemImage: workspace == .catalog ? "rectangle.stack" : "arrow.down.circle")
                        .frame(minHeight: VPSpace.minTapTarget)
                }
                .buttonStyle(VPButtonStyle(kind: workspace == .catalog ? .primary : .secondary))
            }
        }
    }

    private func render(_ body: some View, width: CGFloat, size: DynamicTypeSize, name: String) throws -> CGSize {
        let renderer = ImageRenderer(content: body.frame(width: width)
            .background(Color(red: 0.08, green: 0.13, blue: 0.19))
            .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size))
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        #if canImport(UIKit)
        if let root = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_EPISODE_CHROME_OUTPUT"] {
            let directory = URL(fileURLWithPath: root, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try #require(UIImage(cgImage: image).pngData()).write(to: directory.appending(path: name + ".png"))
        }
        #endif
        return CGSize(width: CGFloat(image.width) / renderer.scale, height: CGFloat(image.height) / renderer.scale)
    }
}
