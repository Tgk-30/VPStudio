import SwiftUI
import Testing
@testable import VPStudio

#if os(visionOS)
import UIKit

@MainActor
@Suite("Windowed Up Next card fit")
struct WindowedUpNextCardVisualTests {
    @Test func rendersExistingUpNextCardForThePictureFirstComparison() throws {
        let episode = PlayerSessionRequest.NextEpisodeCandidate(episodeId: "s3e12", seasonNumber: 3,
            episodeNumber: 12, title: "The Last Signal Before the Winter Solstice")
        for largest in [false, true] {
            let width: CGFloat = largest ? 390 : 440
            var actions = 0
            let card = PlayerAutoPlayNextPromptView(nextEpisode: episode, remainingSeconds: 7, isResolving: false,
                maximumHeight: largest ? 270 : 220, onPlayNow: { actions += 1 }, onCancel: { actions += 1 })
                .frame(width: width)
                .background(Color.black)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
            let picture = try capture(card, file: "up-next-card-\(largest ? "largest" : "standard")")
            #expect(picture.size.width == width && picture.size.height > 90)
            #expect(actions == 0)
        }
    }

    @Test func dockedUpNextKeepsActionsAndCaptionAreaSeparate() throws {
        var normalHeights: [CGFloat] = []
        for state in ["countdown", "held", "largest-download", "largest-failure"] {
            let largest = state.hasPrefix("largest")
            let failure = state.hasSuffix("failure")
            let download = state.hasSuffix("download")
            let width: CGFloat = largest ? 410 : 680
            var episode = PlayerSessionRequest.NextEpisodeCandidate(episodeId: "s3e12", seasonNumber: 3,
                episodeNumber: 12, title: "The Last Signal Before the Winter Solstice")
            episode.requiresDownloadChoice = download
            var activations = 0
            let prompt = PlayerAutoPlayNextPromptView(nextEpisode: episode, remainingSeconds: 7,
                isResolving: false, countdownEnabled: !download && !failure,
                failureMessage: failure ? "The ready link expired. Your episode hasn’t changed." : nil,
                onPlayNow: { activations += 1 }, onCancel: { activations += 1 },
                recoveryAction: failure ? .sources : nil, onRecover: { _ in activations += 1 },
                presentedWidth: width, hasFinishedEpisode: download,
                isCountdownHeld: state == "held", isInTransportDock: true)
            let dock = PlayerTransportDeck(plan: .init(showsNextInRow: false, showsSpeedInRow: false,
                showsInlineVolume: false, layout: .compact),
                timeline: AnyView(HStack(spacing: 8) {
                    Text("18:42").monospacedDigit()
                    Capsule().fill(Color.white.opacity(0.3)).frame(height: 4)
                    Text("−02:11").monospacedDigit()
                }),
                transport: AnyView(dockSymbols(["gobackward.10", "play.fill", "goforward.10"])),
                toolbar: AnyView(dockSymbols(["captions.bubble", "ellipsis", "arrow.up.left.and.arrow.down.right"])),
                floatsAgainstEnvironment: true, nowPlaying: AnyView(prompt))
            let component = VStack(spacing: PlayerChromeLayoutPolicy.detachedDockGap) {
                Color(red: 0.08, green: 0.16, blue: 0.22)
                    .frame(width: width, height: largest ? 156 : 228)
                    .overlay(alignment: .bottom) {
                        Text("We have to keep the signal alive.").font(.caption)
                            .foregroundStyle(.white).multilineTextAlignment(.center).padding(12)
                    }
                dock.frame(width: width)
            }
            .background(Color.black)
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
            let picture = try capture(component, file: "up-next-dock-\(state)")
            #expect(picture.size.width == width && picture.size.height > (largest ? 250 : 350))
            if largest { #expect(picture.size.height <= (failure ? 680 : 600)) }
            if !largest { normalHeights.append(picture.size.height) }
            #expect(activations == 0)
            print("UP_NEXT_DOCK_SIZE state=\(state) size=\(picture.size)")
        }
        #expect(normalHeights.count == 2 && normalHeights[0] == normalHeights[1])
    }

    private func dockSymbols(_ symbols: [String]) -> some View {
        HStack(spacing: PlayerChromeLayoutPolicy.transportButtonSpacing) {
            ForEach(symbols, id: \.self) { symbol in
                Image(systemName: symbol)
                    .font(.system(size: 19, weight: .semibold))
                    .frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
            }
        }
    }

    @Test(arguments: ["countdown", "failure", "resolving", "download", "wide-failure", "held",
                      "large-held", "large-countdown", "ended-held", "ended-countdown"])
    func promptFitsARestrictedWindowWithoutCroppingTheActions(mode: String) throws {
        let ended = mode.hasPrefix("ended-")
        var episode = PlayerSessionRequest.NextEpisodeCandidate(
            episodeId: ended ? "s12e115" : "s3e12", seasonNumber: ended ? 12 : 3,
            episodeNumber: ended ? 115 : 12,
            title: "The Last Signal Before the Winter Solstice")
        if mode == "download" { episode.requiresDownloadChoice = true }
        var actions = 0
        let held = mode.hasSuffix("held")
        let width: CGFloat = ["countdown", "held", "wide-failure"].contains(mode) ? 440 : 390
        let height: CGFloat = mode == "countdown" || mode == "held" ? 200 : 224
        let fails = mode.hasSuffix("failure")
        let view = PlayerAutoPlayNextPromptView(nextEpisode: episode, remainingSeconds: 7,
            isResolving: mode == "resolving", countdownEnabled: mode.hasSuffix("countdown") || held,
            failureMessage: fails
                ? "This saved source expired before playback could begin. Find another copy of this episode or keep watching." : nil,
            maximumHeight: height, onPlayNow: { actions += 1 }, onCancel: { actions += 1 },
            recoveryAction: fails ? .sources : nil, onRecover: { _ in actions += 1 },
            hasFinishedEpisode: ended, isCountdownHeld: held)
            .frame(width: width, alignment: .topTrailing)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, width == 440 ? .large : .accessibility5)
        let picture = try capture(view, file: "up-next-\(mode)")
        print("UP_NEXT_SIZE mode=\(mode) width=\(picture.size.width) height=\(picture.size.height) budget=\(height)")
        #expect(picture.size.width == width && picture.size.height <= height)
        #expect(actions == 0)
    }

    @Test func recoveryContentShowsTheExactEpisodeAndItsCompleteFailureExplanation() throws {
        var actions = 0
        let view = PlayerUpNextRecoveryContent(title: "The Last Signal Before the Winter Solstice",
            season: 3, episode: 12, message: "This saved source expired before playback could begin. Find another copy of this episode or keep watching.",
            canRetry: true, recovery: .sources, onRetry: { actions += 1 }, onRecover: { _ in actions += 1 })
            .padding(24)
            .frame(width: 520)
            .background(Color.black)
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, .accessibility5)
        let picture = try capture(view, file: "up-next-recovery")
        #expect(picture.size.width == 520 && picture.size.height > 224)
        #expect(actions == 0)
    }

    private func capture(_ view: some View, file: String) throws -> UIImage {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let picture = try #require(renderer.uiImage)
        if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
            let png = try #require(picture.pngData())
            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(file).png"))
        }
        return picture
    }
}
#endif
