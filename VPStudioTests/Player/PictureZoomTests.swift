#if os(visionOS)
import RealityKit
import SwiftUI
import Observation
import Synchronization
import Testing
import UIKit
@testable import VPStudio

@Suite("Picture apertures and per-eye crops")
@MainActor
struct PictureZoomTests {
    typealias Frame = PlayerPictureFraming


    // MARK: Zoom crossed with AI upscaling and estimated depth

    /// Each test opens a session and mounts a window; never two at once.
    @Suite("Zoom with frame effects", .serialized) @MainActor
    struct EffectsHostCrossings {
        typealias Frame = PlayerPictureFraming

        @Observable @MainActor fileprivate final class ZoomChoice {
            var framing = Frame.fit
        }

        private struct EffectsSurface: View {
            let session: VPPlaybackSession
            let choice: ZoomChoice
            var body: some View {
                Color.black.frame(width: 640, height: 360)
                    .modifier(PlayerFrameEffectsHost(session: session, flat: true, inRoom: false,
                                                     framing: choice.framing, changed: {}, notify: { _ in }))
            }
        }

        /// A paused, video-only session under the production effects host, and
        /// the 200% zoom for its window. No player view, mirror or audio.
        private func mountedEffects(_ fixture: String = "NativeMediaAuthoredChapters.mkv") async throws
            -> (opened: VPSessionFixture.Opened, host: SwiftUIViewDiagnosticHost.LiveHost, choice: ZoomChoice, zoomed: Frame) {
            let stream = StreamInfo.nativeLocal(try NativeEngineFixtures.url(fixture))
            let opened = try await VPSessionFixture.openPaused(.init(stream: stream))
            let size = try #require(opened.session.displaySize)
            let stage = try #require(Frame.Stage(CGSize(width: 640, height: 360), ratio: size.width / size.height))
            var zoomed = Frame.fit
            while zoomed.scale(in: stage) < 2 { zoomed = zoomed.applying(.larger, in: stage) }
            try #require(zoomed.mode == .custom && zoomed.percent == 200)
            let choice = ZoomChoice()
            let host = SwiftUIViewDiagnosticHost.LiveHost(EffectsSurface(session: opened.session, choice: choice),
                                                          width: 640, height: 360)
            return (opened, host, choice, zoomed)
        }

        /// A zoomed picture shows fewer source pixels in the same window, so the
        /// upscaler is planned for the crop: 200% asks for twice the pixels per
        /// source pixel, and Fit returns to the uncropped request.
        @Test func zoomingTheWindowPictureRescalesWhatUpscalingIsAskedToFill() async throws {
            let (opened, host, choice, zoomed) = try await mountedEffects()
            defer { host.close(); opened.close() }
            let session = opened.session
            let size = try #require(session.displaySize)
            let effects = session.frameEffects
            try #require(await SwiftUIViewDiagnosticHost.waitUntil { effects.context.window.width > 0 })
            let fit = effects.context.window
            #expect(effects.context.flat && !effects.context.inRoom)
            #expect(fit.width > Int(size.width) && fit.height > Int(size.height))

            choice.framing = zoomed
            try #require(await SwiftUIViewDiagnosticHost.waitUntil { effects.context.window != fit })
            let cropped = effects.context.window
            #expect(abs(cropped.width - 2 * fit.width) <= 2 && abs(cropped.height - 2 * fit.height) <= 2)

            choice.framing = .fit
            try #require(await SwiftUIViewDiagnosticHost.waitUntil { effects.context.window != cropped })
            #expect(effects.context.window == fit)
            #expect(!effects.isActive && effects.notice == nil)
        }

        /// Zooming in and out and changing brightness while estimated depth is on
        /// keep depth on at the viewer's strength. Only upscaling re-plans for a
        /// new window; neither edit may silently switch the 3D picture off.
        @Test func zoomAndBrightnessWhileEstimatedDepthIsOnKeepDepthAtTheChosenStrength() async throws {
            // The confirmed-SDR, video-only file the picture-adjustment tests use.
            let (opened, host, choice, zoomed) = try await mountedEffects("NativeSeekAnamorphicVP9Clock.mkv")
            defer { host.close(); opened.close() }
            let session = opened.session
            let effects = session.frameEffects
            defer { effects.close() }
            try #require(await SwiftUIViewDiagnosticHost.waitUntil { effects.context.flat && effects.context.window.width > 0 })
            // The picture sliders' own reason. This file declares BT.709 SDR;
            // an undeclared-colour file is refused by design (.colour).
            try #require(await SwiftUIViewDiagnosticHost.waitUntil { session.pictureAdjustmentSource.reason == nil },
                         "picture adjustments unavailable: \(session.pictureAdjustmentSource.reason ?? "none")")
            let fit = effects.context.window
            let signal = try #require(session.frameSignal)
            effects.enable(.depth, signal: signal, acceptingWarning: true, thermal: .nominal)
            try #require(effects.showsDepth)
            effects.strength = 0.6

            choice.framing = zoomed
            try #require(await SwiftUIViewDiagnosticHost.waitUntil { effects.context.window != fit })
            #expect(effects.showsDepth && effects.strength == 0.6 && effects.notice == nil)

            // Depth on and zoomed: the sliders still offer the picture.
            #expect(await SwiftUIViewDiagnosticHost.waitUntil { session.pictureAdjustmentSource.reason == nil },
                    "with depth on: \(session.pictureAdjustmentSource.reason ?? "none")")
            session.pictureAdjustments.apply(.init(brightness: 0.1), source: session.pictureAdjustmentSource, in: effects)
            #expect(session.pictureAdjustments.levels.brightness == 0.1 && session.pictureAdjustments.notice == nil)
            #expect(effects.showsDepth && effects.strength == 0.6 && effects.notice == nil)

            choice.framing = .fit
            try #require(await SwiftUIViewDiagnosticHost.waitUntil { effects.context.window == fit })
            #expect(effects.showsDepth && effects.strength == 0.6 && effects.notice == nil)
            #expect(session.pictureAdjustments.levels.brightness == 0.1 && effects.needsWindowMirror)
        }
    }
    @Test func everyShapeUsesTheLargestCenteredApertureAndCropsWithoutStretch() throws {
        #expect(Frame.Mode.allCases.count == 8)
        for ratio: CGFloat in [0.75, 4 / 3, 16 / 9, 2.39, 3] {
            for size in [CGSize(width: 1024, height: 540), CGSize(width: 480, height: 640)] {
                let stage = try #require(Frame.Stage(size, ratio: ratio))
                for mode in Frame.Mode.allCases {
                    let framing = Frame(mode)
                    let map = framing.mapping(in: stage)
                    let output = map.visible, cut = map.source
                    let expected: CGFloat
                    switch mode {
                    case .classic: expected = 4 / 3
                    case .widescreen: expected = 16 / 9
                    case .flat: expected = 1.85
                    case .scope: expected = 2.39
                    case .stretch, .fill: expected = size.width / size.height
                    case .custom, .fit: expected = ratio
                    }
                    #expect(abs(output.width / output.height - expected) < 0.0001)
                    #expect(abs(output.midX - size.width / 2) < 0.001)
                    #expect(abs(output.midY - size.height / 2) < 0.001)
                    #expect(min(abs(output.width - size.width), abs(output.height - size.height)) < 0.001)
                    #expect(abs(cut.midX - 0.5) < 0.001 && abs(cut.midY - 0.5) < 0.001)
                    #expect(abs(cut.width - (mode == .stretch ? 1 : min(1, expected / ratio))) < 0.0001)
                    #expect(abs(cut.height - (mode == .stretch ? 1 : min(1, ratio / expected))) < 0.0001)
                }
            }
        }
    }

    @Test func roomAndWindowUseIdenticalPanAndCrop() throws {
        let stage = try #require(Frame.Stage(CGSize(width: 800, height: 450), ratio: 2))
        let picture = PlayerPicturePresentation()
        let custom = Frame(.custom).applying(.larger, in: stage).applying(.right, in: stage)
        for framing in Frame.Mode.allCases.map(Frame.init) + [custom] {
            picture.choose(framing)
            let mesh = RoomPictureSurface(face: [8, 4.5], aspect: 2, picture: picture)
            let window = framing.mapping(in: stage)
            #expect(mesh.source == window.source)
            #expect(abs(CGFloat(mesh.size.x) * 100 - window.visible.width) < 0.001)
            #expect(abs(CGFloat(mesh.size.y) * 100 - window.visible.height) < 0.001)
            let leftTop = mesh.textureCoordinate([0, 0]), rightBottom = mesh.textureCoordinate([1, 1])
            #expect(abs(leftTop.x - Float(window.source.minX)) < 0.001)
            #expect(abs(rightBottom.y - Float(1 - window.source.maxY)) < 0.001)
            #expect(leftTop.y > rightBottom.y && leftTop.x < rightBottom.x)
        }
        #expect(custom.mapping(in: stage).source.midX < 0.5)
    }

    @Test func dialogueAndTiledBitmapsStayInsideTheCut() throws {
        let size = CGSize(width: 720, height: 480)
        let stage = try #require(Frame.Stage(size, ratio: 1.5))
        for mode in Frame.Mode.allCases {
            let frame = Frame(mode)
            let visible = frame.mapping(in: stage).visible
            let canvas = try #require(NativeWindowCaptionGeometry.Canvas(stage: size, videoAspectRatio: 1.5,
                topInset: 24, bottomInset: 48, pictureFraming: frame))
            #expect(canvas.visiblePicture == visible)
            #expect(visible.contains(canvas.dialogueFrame(size: CGSize(width: 640, height: 40))))
            let tiles = [CGRect(x: 5, y: 420, width: 340, height: 50), CGRect(x: 345, y: 420, width: 360, height: 50)]
            let moved = BitmapCaptionPlacement.reframed(tiles, stage: size, videoAspectRatio: 1.5, framing: frame)
            #expect(moved.allSatisfy { visible.insetBy(dx: -0.001, dy: -0.001).contains($0) })
            #expect(abs(moved[0].maxX - moved[1].minX) < 0.001)
        }
    }

    @Test func renderedDialogueAndAuthoredUpperRightSignRespectTheAperture() throws {
        let size = CGSize(width: 720, height: 540)
        let stage = try #require(Frame.Stage(size, ratio: 2))
        for mode in Frame.Mode.allCases {
            let framing = Frame(mode)
            let ink = try renderedInk(framing, stage: stage)
            let visible = framing.mapping(in: stage).visible
            #expect(visible.insetBy(dx: -1, dy: -1).contains(ink), "Dialogue outside \(mode)")
            #expect(ink.midY > visible.midY)
        }
        var sign = VPTextPosition.standard
        sign.vertical = .top
        sign.horizontal = .trailing
        let scope = Frame(.scope)
        let visible = scope.mapping(in: stage).visible
        let ink = try renderedInk(scope, stage: stage, position: sign)
        #expect(visible.contains(ink))
        #expect(ink.midX > visible.maxX - visible.width / 3)
        #expect(ink.midY < visible.minY + visible.height / 3)
        #expect(MemoryLayout<PlayerZoomChoice.Body>.stride <= 8_192)
    }

    private func renderedInk(_ framing: Frame, stage: Frame.Stage, position: VPTextPosition? = nil) throws -> CGRect {
        let part = VPSubtitlePart(start: 0, end: 3, text: NSAttributedString(string: "TURN"),
                                  textPosition: position)
        let view = EmbeddedSubtitleOverlay(parts: [part], fontSize: 28, topInset: 0, bottomInset: 0,
            videoAspectRatio: stage.ratio, fillsVideoSurface: false, pictureFraming: framing)
            .frame(width: stage.size.width, height: stage.size.height).background(Color.black)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(image, in: CGRect(origin: .zero, size: stage.size))
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        var ink = CGRect.null
        for y in 0..<image.height {
            for x in 0..<image.width where pixels[y * context.bytesPerRow + x] > 220 {
                ink = ink.union(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        try #require(!ink.isNull)
        return ink
    }

    @Test func rebuildingTheSameSurfaceDoesNotInvalidateTheZoomControls() throws {
        let domain = "zoom-observation-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let picture = PlayerPicturePresentation(defaults: defaults)
        let wide = try #require(Frame.Stage(CGSize(width: 960, height: 360), ratio: 2))
        let square = try #require(Frame.Stage(CGSize(width: 600, height: 600), ratio: 2))
        picture.choose(Frame(.custom))
        for key in [\PlayerPicturePresentation.windowStage, \.roomStage] {
            picture[keyPath: key] = wide
            picture.adjust(.larger)
            let changes = Mutex(0)
            let allowed = withObservationTracking {
                picture.canAdjust(.right)
            } onChange: {
                changes.withLock { $0 += 1 }
            }
            #expect(!allowed)
            for _ in 0..<5 { picture[keyPath: key] = wide }
            let unchanged = changes.withLock { $0 }
            #expect(unchanged == 0)
            picture[keyPath: key] = square
            let changed = changes.withLock { $0 }
            #expect(changed == 1 && picture.canAdjust(.right))
            picture[keyPath: key] = nil
        }
    }

    @Test(arguments: [Frame.Mode.fill, .custom])
    func panOnlyMovesTheAxisCroppedByTheCurrentScreen(mode: Frame.Mode) throws {
        let domain = "zoom-stage-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let picture = PlayerPicturePresentation(defaults: defaults)
        let window = try #require(Frame.Stage(CGSize(width: 960, height: 360), ratio: 2))
        let room = try #require(Frame.Stage(CGSize(width: 600, height: 600), ratio: 2))
        picture.windowStage = window
        picture.roomStage = room
        picture.choose(Frame(mode))
        if mode == .custom { picture.adjust(.larger) }
        let centered = picture.framing.mapping(in: room).source
        #expect(picture.canAdjust(.right) && !picture.canAdjust(.down))
        picture.adjust(.right)
        let moved = picture.framing.mapping(in: room).source
        #expect(moved.minX < centered.minX && moved.minY == centered.minY)
        picture.roomStage = nil
        #expect(!picture.canAdjust(.right) && picture.canAdjust(.down))
        let before = picture.framing.mapping(in: window).source
        picture.adjust(.down)
        let after = picture.framing.mapping(in: window).source
        #expect(after.minY < before.minY && before.minX == 0 && after.minX == 0)
    }

    @Test func aReplacedDockCannotOverwriteTheRoomOrCommitAnotherEdit() throws {
        let state = PlayerPicturePresentation()
        let stage = try #require(Frame.Stage(CGSize(width: 640, height: 360), ratio: 2.4))
        state.window.begin()
        let editor = try #require(state.window.editor)
        state.adjust(.larger, in: stage, editor: editor)
        #expect(state.framing.percent == 105 && state.editRevision == 1)
        state.window.finish()
        state.choose(Frame(.classic))
        state.adjust(.fit, in: stage, editor: editor)
        #expect(state.framing.mode == .classic && state.editRevision == 2)
    }

    @Test func titleRoundTripRetainsCustomPanButNeverSeedsAnotherEpisode() throws {
        let value = PlayerPicturePresentation()
        value.windowStage = Frame.Stage(CGSize(width: 640, height: 360), ratio: 2.4)
        value.choose(Frame(.custom))
        value.adjust(.larger)
        value.adjust(.right)
        let saved = PlayerTitlePreferences(framing: value.framing)
        let decoded = PlayerTitlePreferences.decode(saved.encoded)
        #expect(decoded.framing == value.framing)
        #expect(decoded.forEpisodeContinuation == .empty)
        #expect(decoded.merging(.init(framing: .fit)).framing == .fit)
        let revision = value.editRevision
        value.restore(nil)
        #expect(value.framing == .fit)
        value.restore(decoded.framing)
        #expect(value.framing.percent == 105 && value.editRevision == revision)
        #expect(PlayerTitlePreferences.decode("{}").framing == nil)
    }
}
#endif
