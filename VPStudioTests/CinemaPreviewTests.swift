#if os(visionOS)
import RealityKit
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

@Suite("Cinema preview · no movie required")
@MainActor
struct CinemaPreviewTests {
    @Test func previewDoesNotPublishAPictureOrInterceptInput() throws {
        let scene = CinemaSceneEntities()
        let anchor = Entity()
        let dock = ImmersiveVideoDock.make()
        anchor.addChild(dock)
        scene.videoDock = dock
        let picture = ModelEntity()
        let back = ModelEntity()
        let frame = ModelEntity()
        let tap = Entity()
        let captions = Entity()
        let deck = Entity()
        scene.screenEntity = picture
        scene.screenBackplateEntity = back
        scene.screenFrameEntities = [frame]
        scene.tapCatcher = tap
        scene.subtitleEntity = captions
        scene.controlsAnchor = deck
        let layers: [Entity] = [picture, back, frame, tap, captions]
        let size = AsterSeat.pictureSize(video: .init(width: 190, height: 100))
        let preview = CinemaPresentation(hasSession: false, hasSource: false, expanded: false)
        let preparing = CinemaPresentation(hasSession: true, hasSource: false, expanded: false)
        let app = CinemaPresentation(hasSession: true, hasSource: true, expanded: false)
        let system = CinemaPresentation(hasSession: true, hasSource: true, expanded: true)
        #expect(preview == .preview)
        #expect(preparing == .preparing)
        #expect(app == .appPicture)
        #expect(system == .systemPicture)
        #expect(CinemaPresentation(hasSession: false, hasSource: true, expanded: false) == .preview)
        #expect(CinemaPresentation(hasSession: false, hasSource: false, expanded: true) == .systemPicture)

        scene.applyPresentation(preview, screenSize: size)
        #expect(layers.allSatisfy { !$0.isEnabled })
        #expect(!deck.isEnabled && !dock.isEnabled)
        #expect(dock.components[DockingRegionComponent.self] == nil)
        scene.applyPresentation(preparing, screenSize: size)
        #expect(dock.components[DockingRegionComponent.self] == nil)
        for mode in [preparing, app, system, app, preparing, app, preview, system, preview] {
            scene.applyPresentation(mode, screenSize: size)
            #expect(layers.allSatisfy { $0.isEnabled == (mode == .appPicture) })
            #expect(deck.isEnabled == (mode != .preview))
            #expect(dock.isEnabled == (mode == .appPicture || mode == .systemPicture))
            if dock.isEnabled {
                let width = try #require(dock.components[DockingRegionComponent.self]?.width)
                #expect(width >= Float(size.width))
            }
        }
    }

    @Test func previewLightsAreTemporaryButSeatsSurviveReopening() throws {
        let domain = "CinemaPreview.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = CinemaSettings(environmentDarkness: 0.62, ambientLighting: 0.36,
                                      autoDimOnPlay: false, videoAspectRatio: 2.2,
                                      loadPersisted: false, defaults: defaults)
        #expect(CinemaPreset.selectablePresets.map { AsterSeat($0).row } == [0, 1, 2, 4])
        let initial = settings.previewLighting(reduceMotion: false)
        #expect(!initial.lowered)
        settings.previewLightsDimmed = true
        let dark = settings.previewLighting(reduceMotion: false)
        #expect(dark.lowered && dark.animate)
        #expect(!settings.previewLighting(reduceMotion: true).animate)
        for seat in CinemaPreset.selectablePresets {
            settings.applySeating(seat)
            #expect(settings.previewLighting(reduceMotion: false) == dark)
            let restored = CinemaSettings(defaults: defaults)
            #expect(restored.activeSeatingPreset == seat)
            #expect(!restored.previewLightsDimmed && !restored.autoDimOnPlay)
            #expect(restored.previewLighting(reduceMotion: false) == initial)
            #expect(restored.videoAspectRatio == 2.2)
        }
        settings.restoreViewingDefaults()
        #expect(!settings.previewLightsDimmed)
        settings.previewLightsDimmed = true
        settings.resetToDefaults()
        #expect(!settings.previewLightsDimmed)
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func roomCardSetupAndPreviewRenderFromTheShippedBundle(size: DynamicTypeSize) throws {
        let env = ProcessInfo.processInfo.environment
        let bundle: Bundle
        if let path = env["VPSTUDIO_CINEMA_PREVIEW_BUNDLE"] {
            bundle = try #require(Bundle(path: path))
        } else {
            bundle = .main
        }
        let seats = try #require(UIImage(named: "AsterCinemaSeats.jpg", in: bundle, compatibleWith: nil))
        #expect(seats.cgImage?.width == 960)
        #expect(seats.cgImage?.height == 540)
        #expect(bundle.url(forResource: "AsterCinema", withExtension: "usdz") != nil)

        let domain = "CinemaPreviewRender.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = CinemaSettings(loadPersisted: false, defaults: defaults)
        let large = size.isAccessibilitySize
        let width: CGFloat = large ? 440 : 1030
        settings.applySeating(large ? .backRow : .default)
        settings.previewLightsDimmed = large
        settings.autoDimOnPlay = !large
        let status: EnvironmentPreviewCardStatus = large ? .active : .inactive
        let surfaces = VStack(alignment: .leading, spacing: 20) {
            CinemaEnvironmentPreviewCard(status: status, artworkBundle: bundle, onSelect: {})
            CinemaSetupRow(settings: settings, status: status, artworkBundle: bundle)
            CinemaPreviewControls(settings: settings)
                .environment(\.cinemaSeatPreview, .init(bundle: bundle))
        }
        let renderer = ImageRenderer(content: surfaces
            .padding(20).frame(width: width).background(VPColor.abyss)
            .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size))
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        #expect(image.width == Int(width))
        #expect(image.height > (large ? 650 : 350))
        if let output = env["VPSTUDIO_CINEMA_PREVIEW_OUT"] {
            let folder = URL(fileURLWithPath: output, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let data = try #require(UIImage(cgImage: image).pngData())
            try data.write(to: folder.appending(path: large ? "preview-largest.png" : "preview-standard.png"))
        }
    }
}
#endif
