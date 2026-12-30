import SwiftUI
import Testing
@testable import VPStudio

@MainActor
@Suite("Expand recovery after a source fails")
struct PlayerExpandSourceRecoveryTests {
    private typealias Policy = PlayerAppleTheaterPolicy

    @Test func anUnplayableNativeCopyLeavesAUsefulViewingAction() async throws {
        #if VPSTUDIO_EXPAND_FAILURE_BASELINE
        let readiness = Policy.expansionReadiness(activeEngine: .avPlayer, isPreparing: true, hasNativePlayer: true,
            hasDecodedStartup: false, hasMountedPlayer: true, hasWindow: true, requiresCustomStereo: false, hasFailed: true)
        #else
        let readiness = Policy.expansionReadiness(activeEngine: .avPlayer, isPreparing: true, hasNativePlayer: true,
            hasDecodedStartup: false, hasMountedPlayer: true, hasWindow: true, requiresCustomStereo: false, hasFailed: true,
            canChooseFailureSource: true)
        #endif
        let dock = Policy.primaryControl(readiness: readiness, canQueueNative: true, pending: false, transitioning: false)
        let viewing = Policy.viewingOffer(readiness: readiness, activeEngine: .avPlayer,
            savedMode: .apple, isPreparing: true, sourceAdmitsAVPlayer: true, canQueueNative: true)
        #expect(dock == .viewingOptions)
        #expect(!readiness.canRequestExpansion(confirmedNativeRoute: true))
        #expect(viewing.action == .sourcesForExpansion)
        #expect(!viewing.accepts(.expand) && !viewing.accepts(.restartInAVPlayer))
        #expect(viewing.status == "This source isn’t playable")
        let feedback = await Policy.expansionMessage(for: readiness, sourceAdmitsAVPlayer: true,
            readSavedMode: { Issue.record("Terminal source feedback must not wait on Settings"); return .apple },
            isCurrent: { true })
        #expect(feedback?.contains("choose another version") == true)
        #if os(visionOS)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_EXPAND_FAILURE_RENDER"] {
            for (profile, width, size) in [("standard", 590.0, DynamicTypeSize.large), ("largest", 420.0, .accessibility5)] {
                let content = PlayerViewingContent(offer: viewing, canOpenCinema: false,
                    isCinemaSelected: false, isMovieWindowSelected: true,
                    onPrimary: { _ in Issue.record("Render must not navigate") }, onSources: {},
                    onCinema: {}, onWindow: {}) {
                        Label("Default Player", systemImage: "slider.horizontal.3")
                    } importedEnvironmentAction: {
                        EmptyView()
                    }
                    .padding(16).frame(width: width).background(VPColor.abyss)
                    .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size)
                let renderer = ImageRenderer(content: content)
                renderer.scale = 2
                let image = try #require(renderer.uiImage)
                let pixels = try #require(image.cgImage)
                #expect(pixels.width == Int(width * 2))
                try #require(image.pngData()).write(to: URL(fileURLWithPath: output).appending(path: "\(profile).png"))
            }
        }
        #endif
    }

    #if !VPSTUDIO_EXPAND_FAILURE_BASELINE
    @Test func noAvailableRecoveryDoesNotTurnExpandIntoASourcePicker() {
        let blocked = Policy.expansionReadiness(activeEngine: nil, isPreparing: false, hasNativePlayer: false,
            hasDecodedStartup: false, hasMountedPlayer: false, hasWindow: true, requiresCustomStereo: false,
            hasFailed: true, canChooseFailureSource: false)
        #expect(blocked == .unavailable)
        #expect(Policy.primaryControl(readiness: blocked, canQueueNative: false, pending: false,
            transitioning: false) == .unavailable)
        let direct = Policy.viewingOffer(readiness: .sourceFailed, activeEngine: .ksPlayer, savedMode: .ksPlayerDirect,
            isPreparing: false, sourceAdmitsAVPlayer: true)
        #expect(direct.action == .sources && direct.explanation.contains("VPStudio Player"))
        #expect(!direct.accepts(.sourcesForExpansion) && !direct.offersNativeExpansion)
    }

    @Test func productionOffersRecoveryOnlyWhenTheFailureAllowsSourceSelection() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appending(path: "VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        #expect(source.contains("canChooseFailureSource: playbackState == .failed && !startupResumeCheckpointUnavailable\n                && failureSourcePanelCandidate != nil"))
        let start = try #require(source.range(of: "private func expandPlaybackView()"))
        let end = try #require(source.range(of: "private var showsViewingTool:", range: start.upperBound..<source.endIndex))
        let handler = source[start.lowerBound..<end.lowerBound]
        #expect(handler.contains("case .viewingOptions:\n            requestEnvironmentPicker()"))
        #expect(!handler.contains("startPlaybackPreparation(") && !handler.contains("switchToStream("))
    }
    #endif
}
