import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

@Suite("Finished watching presentation")
struct PlayerFinishedWatchingTests {
    private func visible(started: Bool = true, ended: Bool = true,
                         phase: PlayerPlaybackState = .playing, windowed: Bool = true,
                         transitioning: Bool = false, closing: Bool = false,
                         resume: Bool = false, next: Bool = false, resolving: Bool = false) -> Bool {
        PlayerFinishedWatchingPolicy.shouldShow(hasPlayedOnce: started, hasPlaybackEnded: ended,
            playbackState: phase, showsWindowedChrome: windowed,
            isTransitioning: transitioning, isClosing: closing, hasResumePrompt: resume,
            hasNextEpisodePrompt: next, isResolvingNextEpisode: resolving)
    }

    @Test func onlyAnActuallyCompletedMovieShowsTheCard() {
        #expect(visible())
        #expect(!visible(started: false))
        #expect(!visible(ended: false))
        for phase in [PlayerPlaybackState.preparing, .buffering, .failed] {
            #expect(!visible(phase: phase))
        }
    }

    @Test func nativeExpansionAndCloseNeverAcquireCustomFinishedChrome() {
        #expect(!visible(windowed: false))
        #expect(!visible(transitioning: true))
        #expect(!visible(closing: true))
        #expect(visible(windowed: true, transitioning: false))
    }

    @Test func resumeAndRealUpNextKeepPriority() {
        #expect(!visible(resume: true))
        #expect(!visible(next: true))
        #expect(!visible(resolving: true))
        #expect(visible(next: false, resolving: false))
    }

    @Test func replayAndBackwardSeekCanRemoveTheCardWithoutHidingTransport() {
        #expect(visible(ended: true))
        #expect(!visible(ended: false))
        #expect(PlayerViewStatePolicy.shouldShowTransportDock(playbackState: .playing,
            hasPlayedOnce: true, isPlaybackRequested: false))
    }

    @Test func onlyTheVisibleBelowPictureDockOwnsCompletion() {
        for dock in [PlayerChromeLayoutPolicy.DockPresentation.hidden, .overPicture, .belowPicture] {
            #expect(!PlayerFinishedWatchingPolicy.usesDock(visible: visible(ended: false), dock: dock))
            #expect(!PlayerFinishedWatchingPolicy.usesDock(visible: visible(next: true), dock: dock))
            #expect(!PlayerFinishedWatchingPolicy.usesDock(visible: visible(transitioning: true), dock: dock))
            #expect(PlayerFinishedWatchingPolicy.usesDock(visible: visible(), dock: dock) == (dock == .belowPicture))
        }
    }

    @Test func tallWindowsKeepCompletionBetweenTheMeasuredTitleAndTransport() {
        let placement = PlayerFinishedWatchingPolicy.placement(container: CGSize(width: 900, height: 540),
            titleChromeHeight: 96, deckHeight: 110, dockPadding: 20,
            reservesOverlayDock: true, accessibility: false, canDetach: true)
        #expect(placement.topInset == 104)
        #expect(placement.bottomInset == 146)
        #expect(placement.maximumHeight == 290)
        #expect(placement.width == 620)
        #expect(!placement.isDetached)
    }

    @Test func shortWindowsDetachCompletionWithoutMovingTheTransport() {
        let container = CGSize(width: 640, height: 360)
        let placement = PlayerFinishedWatchingPolicy.placement(container: container,
            titleChromeHeight: 140, deckHeight: 215, dockPadding: 20,
            reservesOverlayDock: true, accessibility: true, canDetach: true)
        #expect(placement.isDetached)
        #expect(placement.width == 592)
        #expect(placement.maximumHeight >= 300)
        let detachedTransport = PlayerFinishedWatchingPolicy.placement(container: container,
            titleChromeHeight: 62, deckHeight: 215, dockPadding: 20,
            reservesOverlayDock: false, accessibility: false, canDetach: true)
        #expect(!detachedTransport.isDetached)
        #expect(detachedTransport.bottomInset == 16)
        #expect(detachedTransport.maximumHeight == 264)
    }

    @Test func nonSpatialPlayerReturnsOnlyInlineSpace() {
        let placement = PlayerFinishedWatchingPolicy.placement(container: CGSize(width: 960, height: 540),
            titleChromeHeight: 141, deckHeight: 212, dockPadding: 20,
            reservesOverlayDock: true, accessibility: true, canDetach: false)
        #expect(!placement.isDetached)
        #expect(placement.maximumHeight == 143)
    }

    /// Acceptance Turn X: at the largest size the card sat above the window. Without detaching
    /// it stays inside the window: top inset, card and bottom inset fit the height.
    @Test func withoutDetachingTheCardStaysInsideTheWindow() {
        for (container, accessibility) in [(CGSize(width: 640, height: 360), true), (CGSize(width: 960, height: 540), true),
                                           (CGSize(width: 640, height: 360), false)] {
            let placement = PlayerFinishedWatchingPolicy.placement(container: container,
                titleChromeHeight: 140, deckHeight: 215, dockPadding: 20,
                reservesOverlayDock: true, accessibility: accessibility, canDetach: false)
            #expect(!placement.isDetached)
            #expect(placement.topInset >= 16 && placement.topInset + placement.maximumHeight + placement.bottomInset <= container.height + 0.5,
                    "\(container) \(accessibility): \(placement)")
            #expect(placement.maximumHeight >= 60, "no room for the card: \(placement)")
        }
    }

    @Test func preMeasurementAndNonFiniteGeometryRemainBounded() {
        #expect(PlayerFinishedWatchingPolicy.bottomInset(deckHeight: 0, dockPadding: .nan) == 152)
        #expect(PlayerFinishedWatchingPolicy.bottomInset(deckHeight: .infinity, dockPadding: -10) == 136)
        let placement = PlayerFinishedWatchingPolicy.placement(container: CGSize(width: CGFloat.nan, height: .infinity),
            titleChromeHeight: .nan, deckHeight: .infinity, dockPadding: .nan,
            reservesOverlayDock: true, accessibility: false, canDetach: true)
        #expect(placement.maximumHeight == 308)
        #expect(placement.width == 592)
    }

    @Test @MainActor func movieAndEpisodeLayoutsFitAtNormalAndAccessibilitySizes() {
        for size in [DynamicTypeSize.large, .accessibility5] {
            for episode in [String?.none, "Season 2, Episode 1 · A new chapter"] {
                let view = PlayerFinishedWatchingView(title: "The actual title", episodeTitle: episode,
                    posterURL: nil, maximumHeight: 280, onReplay: {}, onClose: {},
                    onBrowseEpisodes: episode == nil ? nil : {})
                #if canImport(UIKit)
                let host = UIHostingController(rootView: view.environment(\.dynamicTypeSize, size))
                host.view.frame = CGRect(x: 0, y: 0, width: 620, height: 280)
                host.view.layoutIfNeeded()
                let fitted = host.sizeThatFits(in: CGSize(width: 620, height: 280))
                #expect(fitted.width > 0 && fitted.width <= 620)
                #expect(fitted.height > 0 && fitted.height <= 280)
                #else
                _ = view.body
                #endif
            }
        }
    }

    @Test func productionWiringUsesExistingTransportAndEpisodeHandlers() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "private var finishedWatchingOverlay:"))
        let end = try #require(source.range(of: "private var controlsOverlay:", range: start.upperBound..<source.endIndex))
        let overlay = String(source[start.lowerBound..<end.lowerBound])
        #expect(overlay.contains("onReplay: { if ownsCard() { togglePlayPause() } }"))
        #expect(overlay.contains("onClose: { if ownsCard() { closePlayer() } }"))
        #expect(overlay.contains("guard ownsCard() else { return }"))
        #expect(overlay.contains("else { presentEpisodeBrowser() }"))
        #expect(overlay.contains("if ownsCard() && nextEpisodeLookupFailed { retryFollowingEpisodeLookup() }"))
        #expect(overlay.contains("currentStream.id == sourceID && showsFinishedWatching"))
        #expect(overlay.contains("scopedPosterPath"))
        #expect(overlay.contains("activeEpisodeDisplayTitle"))
        #expect(!overlay.contains("seek(to:"))
        #expect(source.contains("if showsFinishedWatching, !showsDockedFinishedWatching, !finishedWatchingPlacement.isDetached"))
        #expect(source.contains("showsFinishedWatching && !showsDockedFinishedWatching && finishedWatchingPlacement.isDetached"))
        #expect(source.contains("} else if showsDetachedFinishedWatching {"))
        let sheetStart = try #require(source.range(of: ".sheet(isPresented: $isShowingEpisodeBrowser)"))
        let sheetEnd = try #require(source.range(of: ".onChange(of: isShowingEpisodeBrowser)", range: sheetStart.upperBound..<source.endIndex))
        let sheet = source[sheetStart.lowerBound..<sheetEnd.lowerBound]
        #expect(sheet.contains(".presentationBackground(.black.opacity(0.88))"))
        #expect(sheet.contains(".preferredColorScheme(.dark)"))
    }

    @Test @MainActor func finishedDockHeaderFitsMovieAndRetryingSeries() {
        for size in [DynamicTypeSize.large, .accessibility5] {
            for episode in [String?.none, "Season 2, Episode 1 · The Left Hand of Darkness"] {
                let view = PlayerFinishedWatchingDockHeader(title: "A very long title that can wrap across two lines",
                    episodeTitle: episode, onClose: {}, onBrowseEpisodes: episode == nil ? nil : {},
                    onRetryNextLookup: episode == nil ? nil : {})
                #if canImport(UIKit)
                let host = UIHostingController(rootView: view.environment(\.dynamicTypeSize, size))
                let proposed = CGSize(width: 550, height: 420)
                host.view.frame = CGRect(origin: .zero, size: proposed)
                host.view.layoutIfNeeded()
                let fitted = host.sizeThatFits(in: proposed)
                #expect(fitted.width > 0 && fitted.width <= proposed.width)
                #expect(fitted.height >= VPSpace.minTapTarget && fitted.height <= proposed.height)
                #else
                _ = view.body
                #endif
            }
        }
    }

    @Test func completionReplacesOnlyTheHeaderAndRetainsEscapeAndEpisodeActions() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
        let player = root.appendingPathComponent("VPStudio/Views/Windows/Player")
        let source = try String(contentsOf: player.appendingPathComponent("PlayerView.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "private var dockedFinishedWatchingHeader:"))
        let end = try #require(source.range(of: "private var controlsOverlay:", range: start.upperBound..<source.endIndex))
        let header = source[start.upperBound..<end.lowerBound]
        #expect(header.contains("scrubSourceRevision == revision && showsDockedFinishedWatching"))
        #expect(header.contains("if ownsHeader() { closePlayer() }"))
        #expect(header.contains("guard ownsHeader() else { return }"))
        #expect(header.contains("else { presentEpisodeBrowser() }"))
        #expect(header.contains("if ownsHeader() && nextEpisodeLookupFailed { retryFollowingEpisodeLookup() }"))
        #expect(source.contains("header = showsDockedFinishedWatching ? AnyView(dockedFinishedWatchingHeader)"))
        #expect(source.contains("plan: plan, timeline: AnyView(playerTimeline)"))
        #expect(source.contains("transport: AnyView(transportControlsRow)"))
        let view = try String(contentsOf: player.appendingPathComponent("PlayerFinishedWatchingView.swift"), encoding: .utf8)
        let dockStart = try #require(view.range(of: "struct PlayerFinishedWatchingDockHeader"))
        let dockEnd = try #require(view.range(of: "private struct PlayerFinishedWatchingLookupStatus"))
        let dock = view[dockStart.lowerBound..<dockEnd.lowerBound]
        #expect(!dock.contains("onReplay"))
        #expect(dock.contains(".keyboardShortcut(.cancelAction)"))
    }

    @Test func onlyMetadataCanScrollAwayFromTheFinishedActions() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerFinishedWatchingView.swift"), encoding: .utf8)
        #expect(source.contains("ViewThatFits(in: .vertical)"))
        let start = try #require(source.range(of: "ScrollView {"))
        let end = try #require(source.range(of: ".scrollBounceBehavior", range: start.upperBound..<source.endIndex))
        let scroll = source[start.lowerBound..<end.lowerBound]
        #expect(scroll.contains("metadata(showsPoster: false, compact: false)"))
        #expect(!scroll.contains("actions"))
        #expect(source.contains("actions.layoutPriority(1)"))
        #expect(source.contains("actionRow.labelStyle(.titleOnly)"))
        #expect(source.contains("VPSpace.minTapTarget"))
        #expect(source.contains("maximumPixelSize: 256"))
        #expect(source.contains(".fill(.black.opacity(0.80))"))
        #expect(source.contains(".foregroundStyle(.black)"))
        // The app's one pill silhouette: it follows the corner preference like every other button.
        #expect(source.contains(".background(.white, in: VPPillShape())"))
    }

    @Test func checkingDownloadsOnlyPublishesAManualOffer() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "private func performFinishedDownloadCheck("))
        let end = try #require(source.range(of: "private func applyAutoPlayNextPromptState(", range: start.upperBound..<source.endIndex))
        let check = source[start.lowerBound..<end.lowerBound]
        #expect(check.contains("recheckFinishedDownloadSuccessor("))
        #expect(check.contains("guard ownsCheck() else { return }"))
        #expect(check.contains("autoPlayNextCountdownEnabled = false"))
        #expect(check.contains("stateAfterPresentingCountdown(from: state)"))
        #expect(!check.contains("startAutoPlayNextResolution("))
        #expect(!check.contains("playNextEpisodeNow()"))
        #expect(!check.contains("startPlaybackPreparation("))
    }

    #if os(visionOS)
    @Test(arguments: [DynamicTypeSize.large, .accessibility5]) @MainActor
    func finishedDownloadCheckRendersBothSurfacesWithoutOpeningAnything(size: DynamicTypeSize) throws {
        let width: CGFloat = 590
        let variant = size.isAccessibilitySize ? "largest" : "standard"
        var opens = 0
        let card = PlayerFinishedWatchingView(title: "Harbor Hour", episodeTitle: "Season 1 · Episode 8",
            posterURL: nil, maximumHeight: 420, onReplay: { opens += 1 }, onClose: { opens += 1 },
            onBrowseEpisodes: { opens += 1 }, downloadCheck: .noDownload, onCheckDownloads: { opens += 1 })
        let dock = PlayerFinishedWatchingDockHeader(title: "Harbor Hour", episodeTitle: "Season 1 · Episode 8",
            onClose: { opens += 1 }, onBrowseEpisodes: { opens += 1 }, downloadCheck: .checking,
            onCheckDownloads: { opens += 1 })
        try capture(card, name: "finished-download-card-\(variant)")
        try capture(dock, name: "finished-download-dock-\(variant)")
        #expect(opens == 0)

        func capture<V: View>(_ view: V, name: String) throws {
            let renderer = ImageRenderer(content: view.frame(width: width, alignment: .leading).padding(16)
                .background(VPColor.abyss).environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size))
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            let bitmap = try #require(image.cgImage)
            #expect(bitmap.width == Int((width + 32) * 2) && bitmap.height > 80)
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_FINISHED_DOWNLOAD_RENDER"] {
                try #require(image.pngData()).write(to: URL(fileURLWithPath: output).appending(path: "\(name).png"))
            }
        }
    }
    #endif
}
