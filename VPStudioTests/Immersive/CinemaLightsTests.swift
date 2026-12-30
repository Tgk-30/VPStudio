#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

@Suite("Cinema · House Lights")
@MainActor
struct CinemaLightsTests {
    private func isolated(_ check: (UserDefaults) throws -> Void) throws {
        let name = "CinemaLightsTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try check(defaults)
    }

    @Test func existingToggleKeepsItsMeaningAndManualModesReopen() throws {
        try isolated { defaults in
            let key = SettingsKeys.cinemaAutoDimOnPlay
            let fresh = CinemaSettings(defaults: defaults)
            #expect(fresh.lightMode == .automatic && fresh.dimAmount == 1)
            #expect(defaults.object(forKey: key) == nil)
            for automatic in [false, true] {
                defaults.set(automatic, forKey: key)
                let loaded = CinemaSettings(defaults: defaults)
                #expect(loaded.lightMode == (automatic ? .automatic : .raised))
            }
            let panel = CinemaLightPanel(settings: fresh)
            for mode in [CinemaLightMode.dimmed, .softPause, .raised, .dimmed, .automatic] {
                panel.select(mode)
                #expect(CinemaSettings(defaults: defaults).lightMode == mode)
                #expect(defaults.bool(forKey: key) == (mode == .automatic || mode == .softPause))
            }
            fresh.autoDimOnPlay = false
            #expect(CinemaSettings(defaults: defaults).lightMode == .raised)
        }
    }

    @Test func dimmerEditsDoNotRewriteTheSeatAndRetiredControlsCannotEditTheNextSession() throws {
        try isolated { defaults in
            var ownsPanel = true
            let settings = CinemaSettings(videoAspectRatio: 2.39, defaults: defaults)
            settings.applySeating(.backRow)
            let panel = CinemaLightPanel(settings: settings, canEdit: { ownsPanel })
            panel.select(.dimmed)
            // Simulate a second, newer write to a different room preference.
            defaults.set(0.44, forKey: "CinemaEnvironment.ambientLighting")
            let slider = panel.amount
            slider.wrappedValue = 0.65
            #expect(defaults.double(forKey: "CinemaEnvironment.ambientLighting") == 0.44)
            ownsPanel = false
            slider.wrappedValue = 0.4
            panel.select(.raised)
            let restored = CinemaSettings(defaults: defaults)
            #expect(restored.lightMode == .dimmed && restored.dimAmount == 0.65)
            #expect(restored.activeSeatingPreset == .backRow && restored.videoAspectRatio == 2.39)
            let newPanel = CinemaLightPanel(settings: restored)
            newPanel.select(.raised)
            newPanel.amount.wrappedValue = 0.9
            #expect(restored.dimAmount == 0.65)
            newPanel.select(.automatic)
            #expect(newPanel.amount.wrappedValue == 0.65)
        }
    }

    @Test func everyDimmerMarkAndBothEndButtonsUseTheSameFivePercentSteps() throws {
        try isolated { defaults in
            let settings = CinemaSettings(defaults: defaults)
            let panel = CinemaLightPanel(settings: settings)
            let control = CinemaDimmer(value: panel.amount)
            for width: CGFloat in [224, 320, 540] {
                for mirrored in [false, true] {
                    for mark in 0..<19 {
                        let center = (CGFloat(mark) + 0.5) * width / 19
                        control.choose(x: mirrored ? width - center : center, width: width, mirrored: mirrored)
                        #expect(settings.dimAmount == Double(mark + 2) / 20)
                        control.nudge(-1)
                        #expect(settings.dimAmount == Double(max(2, mark + 1)) / 20)
                        control.nudge(1)
                        #expect(settings.dimAmount == Double(max(3, mark + 2)) / 20)
                    }
                }
            }
            control.nudge(1)
            #expect(settings.dimAmount == 1)
            control.choose(x: -66, width: 320, mirrored: false)
            control.choose(x: .infinity, width: 320, mirrored: false)
            control.choose(x: 1, width: 0, mirrored: false)
            #expect(settings.dimAmount == 0.1)
            control.choose(x: -4, width: 320, mirrored: true)
            #expect(settings.dimAmount == 1)
            panel.select(.raised)
            control.nudge(-1)
            control.choose(x: 10, width: 320, mirrored: false)
            #expect(settings.dimAmount == 1)
        }
    }

    @Test func automaticAndHeldLightsRespectEndFailureAndReducedMotion() throws {
        try isolated { defaults in
            let settings = CinemaSettings(defaults: defaults)
            for mode in CinemaLightMode.allCases {
                settings.lightMode = mode
                for request in [true, false] {
                    let expected = mode == .dimmed || ((mode == .automatic || mode == .softPause) && request)
                    let normal = settings.movieLighting(requested: request, ended: false, failed: false, reduceMotion: false)
                    #expect(normal.lowered == expected && normal.animate)
                    let reduced = settings.movieLighting(requested: request, ended: false, failed: false, reduceMotion: true)
                    #expect(reduced.level(from: 0.5, elapsed: 0) == (expected ? 1 : 0))
                    for failed in [false, true] {
                        let finished = settings.movieLighting(requested: request, ended: !failed, failed: failed, reduceMotion: false)
                        #expect(!finished.lowered)
                    }
                }
                for preview in [false, true] {
                    settings.previewLightsDimmed = preview
                    #expect(settings.previewLighting(reduceMotion: false).lowered == preview)
                    #expect(CinemaSettings(defaults: defaults).lightMode == mode)
                }
            }
        }
    }

    @Test func changingAmountPreservesFadeProgressAndAllFiveLightingZones() throws {
        try isolated { defaults in
            let settings = CinemaSettings(environmentDarkness: 0.6, defaults: defaults)
            settings.lightMode = .dimmed
            @MainActor func cue() -> AsterLighting {
                settings.movieLighting(requested: false, ended: false, failed: false, reduceMotion: false)
            }
            let full = cue()
            settings.setDimAmount(0.5)
            let half = cue()
            #expect(abs(settings.backdropDarkness(for: half) - 0.7) < 0.00001)
            #expect(half.duration == full.duration)
            for zone in AsterLighting.Zone.allCases {
                for time in [0.0, 0.45, 0.85, 1.65, 3.0] {
                    let progress = full.level(from: 0, elapsed: time)
                    #expect(progress == half.level(from: 0, elapsed: time))
                    // Half the dimmer strength, not halfway through this
                    // circuit's staggered transition.
                    let expected = (full.tint(zone, at: 0) + full.tint(zone, at: progress)) / 2
                    let difference = half.tint(zone, at: progress) - expected
                    #expect(abs(difference.x) < 0.00001 && abs(difference.y) < 0.00001 && abs(difference.z) < 0.00001)
                }
            }
        }
    }

    @Test func amountIsBoundedAndBothResetPathsRespectPersistence() throws {
        try isolated { defaults in
            defaults.set(Double.nan, forKey: "CinemaEnvironment.dimAmount")
            let settings = CinemaSettings(defaults: defaults)
            #expect(settings.dimAmount == 1)
            settings.setDimAmount(-1)
            settings.setDimAmount(.nan)
            settings.setDimAmount(.infinity)
            #expect(settings.dimAmount == 0.1)
            settings.setDimAmount(6)
            #expect(settings.dimAmount == 1)
            settings.lightMode = .dimmed
            settings.setDimAmount(0.35)
            settings.restoreViewingDefaults()
            let restored = CinemaSettings(defaults: defaults)
            #expect(restored.lightMode == .automatic && restored.dimAmount == 1)
            settings.lightMode = .dimmed
            settings.setDimAmount(0.55)
            settings.resetToDefaults()
            #expect(settings.lightMode == .automatic && settings.dimAmount == 1)
            let untouched = CinemaSettings(defaults: defaults)
            #expect(untouched.lightMode == .dimmed && untouched.dimAmount == 0.55)
        }
    }

    @Test func houseLightsAreDirectlyReachableAndUseTheSharedCinemaSettings() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("VPStudio/Views/Immersive")
        let scene = try String(contentsOf: root.appendingPathComponent("Cinema/CinemaImmersiveContent.swift"), encoding: .utf8)
        let surface = try String(contentsOf: root.appendingPathComponent("ImmersivePlayerControlsView.swift"), encoding: .utf8)
        #expect(scene.contains(".environment(settings)"))
        #expect(scene.contains("settings.movieLighting(requested: engine.isPlaybackRequested"))
        #expect(scene.contains("settings.backdropDarkness(for: lights)"))
        let start = try #require(surface.range(of: "private var transportPanel: some View"))
        let end = try #require(surface.range(of: "ImmersivePlayerTimeline(engine:", range: start.upperBound..<surface.endIndex))
        let header = surface[start.lowerBound..<end.lowerBound]
        #expect(header.contains("if showsCinemaSeatControl, let cinemaSettings"))
        #expect(header.contains("CinemaLightsButton("))
        #expect(header.contains("lightsPanelID = engine.openImmersiveRoomTools(source: source)"))
        #expect(surface.contains("canEdit: { engine.immersiveRoomToolsID == id }"))
    }

    @Test func houseLightOptionsAtBothDeckWidthsAndLargestText() throws {
        try isolated { defaults in
            let settings = CinemaSettings(defaults: defaults)
            for mode in CinemaLightMode.allCases {
                settings.lightMode = mode
                settings.setDimAmount(mode == .automatic ? 1 : 0.65)
                for (label, width, size) in [("compact", 464, DynamicTypeSize.large),
                                             ("wide", 704, .large), ("largest", 464, .accessibility5)] {
                    let view = CinemaLightPanel(settings: settings, onBack: {})
                        .frame(width: CGFloat(width)).padding(20)
                        .background(Color(red: 0.07, green: 0.08, blue: 0.11))
                        .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
                    let image = try #require(ImageRenderer(content: view).cgImage)
                    #expect(image.width == width + 40 && image.height > 160)
                    if let path = ProcessInfo.processInfo.environment["VPSTUDIO_CINEMA_LIGHTS_OUT"] {
                        let file = "lights-\(mode.rawValue)-\(label).png"
                        try #require(UIImage(cgImage: image).pngData()).write(
                            to: URL(fileURLWithPath: path).appendingPathComponent(file))
                    }
                }
            }
            if let path = ProcessInfo.processInfo.environment["VPSTUDIO_CINEMA_LIGHTS_OUT"] {
                let buttons = HStack {
                    CinemaLightsButton(mode: .automatic, lowered: false) {}
                    CinemaLightsButton(mode: .dimmed, lowered: true) {}
                }
                .padding(12).background(Color.black).environment(\.colorScheme, .dark)
                let pair = try #require(ImageRenderer(content: buttons).uiImage?.pngData())
                try pair.write(to: URL(fileURLWithPath: path).appendingPathComponent("lamp.png"))
            }
        }
    }
}
#endif
