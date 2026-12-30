#if os(visionOS)
import SwiftUI
import simd
import Testing
import UIKit
@testable import VPStudio

@MainActor
@Suite("Aster · Movie reflections")
struct AsterBounceTests {
    private func isolated(_ check: (UserDefaults) throws -> Void) throws {
        let name = "AsterBounceTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try check(defaults)
    }

    @Test func theFootprintFollowsThePictureRatherThanTheEnclosingDock() throws {
        let full = try #require(AsterBounce(picture: AsterSeat.opening))
        let tall = try #require(AsterBounce(picture: AsterSeat.pictureSize(video: CGSize(width: 9, height: 16))))
        #expect(tall.moment == full.moment && tall.variance == full.variance)
        #expect(tall.gain < full.gain && full.gain <= 0.24)
        #expect(abs(tall.footprint.x) > abs(full.footprint.x))

        for ratio: CGFloat in [0.56, 1, 1.43, 1.90, 2.39, 3.2] {
            let picture = AsterSeat.pictureSize(video: CGSize(width: ratio, height: 1))
            let projection = try #require(AsterBounce(picture: picture))
            for x: Float in [-7.2, -5, 0, 5, 7.2] {
                for y: Float in [-2.24, 0, 2.8, 5, 7] {
                    for z: Float in [-5, -3, 0, 2, 4, 6, 8.6] {
                        let ray = AsterSeat.screenCenter - SIMD3(x, y, z)
                        let uv = SIMD2<Float>(repeating: 0.5) + SIMD2(ray.x, ray.y) * projection.moment
                            / (projection.variance + SIMD2(repeating: simd_length_squared(ray)))
                        let mask = SIMD2<Float>(0.5, 0.903) + SIMD2(ray.x, ray.z) * projection.footprint
                        #expect(uv.min() > 0 && uv.max() < 1)
                        #expect(mask.min() > 0 && mask.max() < 1)
                        #expect((uv.x > 0.5) == (x > 0))
                        #expect((uv.y > 0.5) == (y > AsterSeat.screenCenter.y))
                    }
                }
            }
        }
        for size in [CGSize.zero, CGSize(width: -3, height: 4), CGSize(width: CGFloat.nan, height: 3),
                     CGSize(width: 4, height: CGFloat.infinity), CGSize(width: 11, height: 7)] {
            #expect(AsterBounce(picture: size) == nil)
        }
    }

    @Test func reflectionsAreIndependentOfTheHouseLightsAndRetiredPanels() throws {
        try isolated { defaults in
            let settings = CinemaSettings(defaults: defaults)
            var open = true
            let panel = CinemaLightPanel(settings: settings, canEdit: { open })
            let choice = panel.reflections(dimFlashingLights: false)
            #expect(choice.wrappedValue)
            settings.setDimAmount(0.55)
            panel.select(.raised)
            choice.wrappedValue = false
            _ = settings.chooseSeat(.backRow)
            let saved = CinemaSettings(defaults: defaults)
            #expect(!saved.movieReflections && saved.lightMode == .raised && saved.dimAmount == 0.55)
            open = false
            choice.wrappedValue = true
            #expect(!settings.movieReflections)
            #expect(!CinemaSettings(defaults: defaults).movieReflections)
            settings.resetToDefaults()
            #expect(settings.movieReflections)
            #expect(!CinemaSettings(defaults: defaults).movieReflections)
            settings.restoreViewingDefaults()
            #expect(CinemaSettings(defaults: defaults).movieReflections)
        }
    }

    @Test func dimFlashingLightsSuppressesReflectionsWithoutOverwritingTheChoice() throws {
        try isolated { defaults in
            let settings = CinemaSettings(defaults: defaults)
            let panel = CinemaLightPanel(settings: settings)
            let restricted = panel.reflections(dimFlashingLights: true)
            #expect(!restricted.wrappedValue)
            restricted.wrappedValue = false
            #expect(settings.movieReflections)
            #expect(panel.reflections(dimFlashingLights: false).wrappedValue)
            #expect(CinemaSettings(defaults: defaults).movieReflections)
        }
    }

    @Test func reflectionChoiceAtBothTextSizes() throws {
        try isolated { defaults in
            let settings = CinemaSettings(defaults: defaults)
            for enabled in [true, false] {
                settings.movieReflections = enabled
                for (label, size) in [("standard", DynamicTypeSize.large), ("largest", .accessibility5)] {
                    let panel = CinemaLightPanel(settings: settings, onBack: {})
                        .frame(width: 464).padding(20).background(.black)
                        .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size)
                    let image = try #require(ImageRenderer(content: panel).uiImage)
                    #expect(image.size.width == 504)
                    if let path = ProcessInfo.processInfo.environment["VPSTUDIO_CINEMA_LIGHTS_OUT"] {
                        let png = try #require(image.pngData())
                        try png.write(to: URL(fileURLWithPath: path)
                            .appendingPathComponent("reflection-\(enabled)-\(label).png"))
                    }
                }
            }
        }
    }
}
#endif
