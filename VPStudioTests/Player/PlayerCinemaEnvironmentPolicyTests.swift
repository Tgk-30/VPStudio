import Foundation
import Testing
#if os(visionOS)
import UIKit
#endif
@testable import VPStudio

@Suite("Player Cinema Environment Policy")
struct PlayerCinemaEnvironmentPolicyTests {
    #if os(visionOS)
    @MainActor @Test
    func onlyStereoOverlaysClearThePicturePlane() {
        #expect(PlayerCinemaEnvironmentPolicy.windowOverlayDepthMeters(hasStereoSurface: false) == 0)
        let depth = PlayerCinemaEnvironmentPolicy.windowOverlayDepthMeters(hasStereoSurface: true)
        #expect(abs(depth - CGFloat(StereoVideoSurface.depthOffset) - 0.002) < 0.00001)
    }

    @MainActor @Test
    func onlyTheCoveredHostingWindowStopsTakingHitsAndDetachingRestoresIt() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.session.role == .windowApplication })
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.isHidden = false
        defer { window.isHidden = true }
        let probe = RoomWindowInteraction.Probe()
        let point = CGPoint(x: window.bounds.midX, y: window.bounds.midY)
        window.addSubview(probe)
        #expect(window.hitTest(point, with: nil) != nil)
        probe.suppressed = true
        #expect(window.hitTest(point, with: nil) == nil)
        #expect(!window.isUserInteractionEnabled && window.accessibilityElementsHidden)
        probe.suppressed = false
        #expect(window.hitTest(point, with: nil) != nil)
        #expect(!window.accessibilityElementsHidden)
        probe.suppressed = true
        // A replacement can mount before SwiftUI dismantles the old tree.
        let replacement = RoomWindowInteraction.Probe()
        replacement.suppressed = true
        window.addSubview(replacement)
        probe.removeFromSuperview()
        #expect(!window.isUserInteractionEnabled && window.accessibilityElementsHidden)
        replacement.removeFromSuperview()
        #expect(window.isUserInteractionEnabled && !window.accessibilityElementsHidden)

        // AVKit or another owner can already have hidden this window.
        window.isUserInteractionEnabled = false
        window.accessibilityElementsHidden = true
        window.addSubview(probe)
        probe.removeFromSuperview()
        #expect(!window.isUserInteractionEnabled && window.accessibilityElementsHidden)
    }
    #endif

    @Test
    func roomInputSuppressionEndsOnEveryExitAndRecoveryPath() {
        func covered(open: Bool = true, state: PlayerPlaybackState = .playing, renderer: Bool = true,
                     closing: Bool = false, owns: Bool = true, reset: Bool = false, ended: Bool = false) -> Bool {
            let playing = PlayerCinemaEnvironmentPolicy.shouldSuppressWindowedPresentation(
                activeEnvironment: .customEnvironment, isImmersiveSpaceOpen: open, activeEngine: .ksPlayer,
                hasAVPlayer: false, playbackState: state, roomShowsPicture: renderer)
            return PlayerCinemaEnvironmentPolicy.hidesWindowChrome(suppressesWindow: playing, isClosing: closing,
                ownsSession: owns, isResetting: reset, isLeavingAtEnd: ended)
        }
        #expect(covered())
        #expect(covered(state: .buffering))
        #expect(!covered(open: false)) // Exit Room, Crown or system dismissal
        #expect(!covered(state: .failed))
        #expect(!covered(state: .preparing))
        #expect(!covered(renderer: false)) // renderer rebuild
        #expect(!covered(closing: true))
        #expect(!covered(owns: false)) // superseded session
        #expect(!covered(reset: true))
        #expect(!covered(ended: true))
    }

    @Test
    func nativeDockReplacesTheWindowOnlyInsideAnAppRoom() {
        for room: EnvironmentType in [.cinemaEnvironment, .customEnvironment, .hdriSkybox] {
            for state: PlayerPlaybackState in [.playing, .buffering] {
                // The app's mesh is disabled when AVKit owns the docked picture.
                let hidden = PlayerCinemaEnvironmentPolicy.shouldSuppressWindowedPresentation(
                    activeEnvironment: room, isImmersiveSpaceOpen: true, activeEngine: .avPlayer,
                    hasAVPlayer: true, playbackState: state, roomShowsPicture: false, isNativeExpanded: true)
                #expect(hidden)
                #expect(PlayerCinemaEnvironmentPolicy.hidesWindowChrome(suppressesWindow: hidden, isClosing: false))
            }
            #expect(!PlayerCinemaEnvironmentPolicy.shouldSuppressWindowedPresentation(
                activeEnvironment: room, isImmersiveSpaceOpen: false, activeEngine: .avPlayer,
                hasAVPlayer: true, playbackState: .playing, isNativeExpanded: true))
        }
        #expect(!PlayerCinemaEnvironmentPolicy.shouldSuppressWindowedPresentation(
            activeEnvironment: nil, isImmersiveSpaceOpen: true, activeEngine: .avPlayer,
            hasAVPlayer: true, playbackState: .playing, isNativeExpanded: true))
    }

    @Test
    func cinemaEnvironmentRequiresAVPlayerEngineAndInstance() {
        #expect(PlayerCinemaEnvironmentPolicy.canOpen(activeEngine: .avPlayer, hasAVPlayer: true))
        #expect(!PlayerCinemaEnvironmentPolicy.canOpen(activeEngine: .avPlayer, hasAVPlayer: false))
        #expect(PlayerCinemaEnvironmentPolicy.canOpen(activeEngine: .ksPlayer, hasAVPlayer: true))
        #expect(PlayerCinemaEnvironmentPolicy.canOpen(activeEngine: .ksPlayer, hasAVPlayer: false))
        #expect(!PlayerCinemaEnvironmentPolicy.canOpen(activeEngine: nil, hasAVPlayer: true))
    }

    @Test
    func windowedPresentationIsSuppressedOnlyWhileCinemaCanRenderTheVideo() {
        #expect(PlayerCinemaEnvironmentPolicy.shouldSuppressWindowedPresentation(
            activeEnvironment: .cinemaEnvironment,
            isImmersiveSpaceOpen: true,
            activeEngine: .avPlayer,
            hasAVPlayer: true,
            playbackState: .playing
        ))

        #expect(!PlayerCinemaEnvironmentPolicy.shouldSuppressWindowedPresentation(
            activeEnvironment: nil, isImmersiveSpaceOpen: true, activeEngine: .avPlayer, hasAVPlayer: true,
            playbackState: .playing, roomShowsPicture: true))
    }

    @Test
    func roomsWithTheirOwnScreenHideTheWindowWhileTheyShowTheMovie() {
        for environment: EnvironmentType in [.customEnvironment, .hdriSkybox] {
            for engine: PlayerEngineKind in [.avPlayer, .ksPlayer] {
                #expect(PlayerCinemaEnvironmentPolicy.shouldSuppressWindowedPresentation(
                    activeEnvironment: environment, isImmersiveSpaceOpen: true, activeEngine: engine, hasAVPlayer: true,
                    playbackState: .playing, roomShowsPicture: true), "\(environment) \(engine)")
                // Until the room's screen has the picture, the window keeps it.
                #expect(!PlayerCinemaEnvironmentPolicy.shouldSuppressWindowedPresentation(
                    activeEnvironment: environment, isImmersiveSpaceOpen: true, activeEngine: engine, hasAVPlayer: true,
                    playbackState: .playing, roomShowsPicture: false))
            }
        }
    }

    @Test
    func windowedPresentationReturnsWhenCinemaClosesFailsOrLosesItsPlayer() {
        #expect(!PlayerCinemaEnvironmentPolicy.shouldSuppressWindowedPresentation(
            activeEnvironment: .cinemaEnvironment,
            isImmersiveSpaceOpen: false,
            activeEngine: .avPlayer,
            hasAVPlayer: true,
            playbackState: .playing
        ))
        #expect(!PlayerCinemaEnvironmentPolicy.shouldSuppressWindowedPresentation(
            activeEnvironment: .cinemaEnvironment,
            isImmersiveSpaceOpen: true,
            activeEngine: .avPlayer,
            hasAVPlayer: false,
            playbackState: .playing
        ))
        #expect(!PlayerCinemaEnvironmentPolicy.shouldSuppressWindowedPresentation(
            activeEnvironment: .cinemaEnvironment,
            isImmersiveSpaceOpen: true,
            activeEngine: nil,
            hasAVPlayer: true,
            playbackState: .playing
        ))
        // KSPlayer's picture is mirrored onto the cinema screen, so its window
        // fades out too. The view stays mounted (opacity only) and keeps rendering.
        #expect(PlayerCinemaEnvironmentPolicy.shouldSuppressWindowedPresentation(
            activeEnvironment: .cinemaEnvironment,
            isImmersiveSpaceOpen: true,
            activeEngine: .ksPlayer,
            hasAVPlayer: false,
            playbackState: .playing
        ))
    }

    @Test
    func windowedRecoveryUIStaysAvailableWhenPlaybackFailsOrRestarts() {
        for state: PlayerPlaybackState in [.failed, .preparing] {
            #expect(!PlayerCinemaEnvironmentPolicy.shouldSuppressWindowedPresentation(
                activeEnvironment: .cinemaEnvironment,
                isImmersiveSpaceOpen: true,
                activeEngine: .avPlayer,
                hasAVPlayer: true,
                playbackState: state
            ))
        }
        #expect(PlayerCinemaEnvironmentPolicy.shouldSuppressWindowedPresentation(
            activeEnvironment: .cinemaEnvironment,
            isImmersiveSpaceOpen: true,
            activeEngine: .avPlayer,
            hasAVPlayer: true,
            playbackState: .buffering
        ))
    }

    @Test
    func cinemaEnvironmentUsesMenuDismissalDelayBeforeOpeningFromMenus() {
        #expect(PlayerCinemaEnvironmentPolicy.menuDismissalDelay == .milliseconds(180))
    }

    @Test
    func unavailableMessageStaysUserActionable() {
        #expect(PlayerCinemaEnvironmentPolicy.unavailableMessage == "Cinema Environment opens once the video has started.")
    }

    @Test
    func environmentAssetIconDistinguishesPanoramasFromModelAssets() {
        #expect(PlayerCinemaEnvironmentPolicy.iconName(forAssetPath: "/tmp/theater.hdr") == "pano")
        #expect(PlayerCinemaEnvironmentPolicy.iconName(forAssetPath: "/tmp/THEATER.EXR") == "pano")
        #expect(PlayerCinemaEnvironmentPolicy.iconName(forAssetPath: "/tmp/room.usdz") == "cube.transparent")
        #expect(PlayerCinemaEnvironmentPolicy.iconName(forAssetPath: "/tmp/environment") == "cube.transparent")
    }
}

@Suite("Player Apple Environment Expansion Policy")
struct PlayerAppleEnvironmentExpansionPolicyTests {
    @Test
    func expansionRequiresAppleEnvironmentModeAndAWindowSceneOnly() {
        #expect(PlayerAppleEnvironmentExpansionPolicy.canExpand(
            usesAppleEnvironmentMode: true,
            hasPlayerWindowScene: true
        ))
        #expect(!PlayerAppleEnvironmentExpansionPolicy.canExpand(
            usesAppleEnvironmentMode: true,
            hasPlayerWindowScene: false
        ))
        #expect(!PlayerAppleEnvironmentExpansionPolicy.canExpand(
            usesAppleEnvironmentMode: false,
            hasPlayerWindowScene: true
        ))
    }

    @Test
    func expandedChromeRequiresAnAcceptedExpansionRequest() {
        #expect(PlayerAppleEnvironmentExpansionPolicy.usesExpandedChrome(
            usesAppleEnvironmentMode: true,
            didExpandWindow: true,
            hasPlayerWindowScene: true
        ))
        #expect(!PlayerAppleEnvironmentExpansionPolicy.usesExpandedChrome(
            usesAppleEnvironmentMode: true,
            didExpandWindow: false,
            hasPlayerWindowScene: true
        ))
        #expect(!PlayerAppleEnvironmentExpansionPolicy.usesExpandedChrome(
            usesAppleEnvironmentMode: true,
            didExpandWindow: true,
            hasPlayerWindowScene: false
        ))
    }

    @Test
    func expansionCompletesOnlyAfterTheObservedWindowReachesTheTarget() {
        let target = CGSize(width: 2400, height: 1350)
        #expect(!PlayerAppleEnvironmentExpansionPolicy.hasReachedExpandedSize(
            observedSize: CGSize(width: 1800, height: 1100),
            targetSize: target
        ))
        #expect(PlayerAppleEnvironmentExpansionPolicy.hasReachedExpandedSize(
            observedSize: CGSize(width: 2352, height: 1302),
            targetSize: target
        ))
        #expect(!PlayerAppleEnvironmentExpansionPolicy.hasReachedExpandedSize(
            observedSize: .zero,
            targetSize: target
        ))
    }

    @Test
    func expansionObservationBudgetAllowsSlowVisionGeometryNegotiation() {
        #expect(PlayerAppleEnvironmentExpansionPolicy.observationAttempts == 160)
        #expect(PlayerAppleEnvironmentExpansionPolicy.observationInterval == .milliseconds(50))
    }
}
