#if os(visionOS)
import SwiftUI
import Testing
@testable import VPStudio

@MainActor @Suite("Picture shortcut and active player")
struct PlayerDockPicturePinTests {
    private func signal(_ engine: PlayerEngineKind, direct: Bool = false) -> PlayerPictureSignal {
        .init(activeEngine: engine, streamID: "episode",
              route: .init(streamID: "episode", playbackMode: direct ? .ksPlayerDirect : .apple,
                           orderedEngines: [engine]),
              nativeBridge: false, picture: .init(width: 3840, height: 1608))
    }

    private func context(_ signal: PlayerPictureSignal?, width: CGFloat = 760) throws -> PlayerDockPreviewContext {
        try #require(PlayerDockPreviewContext(size: .init(width: width, height: 412),
            reservesEpisodeSpace: true, hasNextEpisode: true, mediaTitle: "Harbor House", episodeTitle: "S2 E6",
            pictureSignal: signal, shortcuts: .init(episodes: true, audio: false, window: .auto,
                                                    versionsAvailable: true)))
    }

    @Test func pinSurvivesSavingButOnlyClaimsSpaceForALivePicture() throws {
        var prefs = PlayerControlPreferences.standard
        prefs.toggleDockShortcut(.picture)
        prefs.toggleDockShortcut(.versions)
        let saved = PlayerControlPreferences.decode(prefs.encoded)
        #expect(saved.dockPins == [.picture, .versions])
        let waiting = try context(nil)
        let pending = waiting.arrangement(for: saved, usesAccessibilityText: false)
        #expect(pending.plan.shortcuts == [.versions])
        #expect(PlayerDockOrder.Placement(.picture, in: waiting, plan: pending.plan) == .unavailable)
        for player: PlayerEngineKind in [.avPlayer, .ksPlayer] {
            let live = try context(signal(player))
            let layout = live.arrangement(for: saved, usesAccessibilityText: false)
            #expect(layout.plan.shortcuts == [.picture] && layout.plan.showsNextInRow)
            #expect(layout.plan.toolbarWidth == pending.plan.toolbarWidth && layout.width == pending.width)
            let moved = try #require(PlayerDockShortcutEdit(.later(.picture), in: saved).applying(to: saved))
            let narrow = live.arrangement(for: moved, usesAccessibilityText: false).plan
            #expect(narrow.shortcuts == [.versions])
            #expect(PlayerDockOrder.Placement(.picture, in: live, plan: narrow) == .crowded)
            let wide = try context(signal(player), width: 820).arrangement(for: moved, usesAccessibilityText: false)
            #expect(wide.plan.shortcuts == [.versions, .picture])
            #expect(!live.arrangement(for: .standard, usesAccessibilityText: false).plan.showsPicture)
        }
    }

    @Test func allNineFitWithNextAndTheSeekRailBeforeSpeedReturns() throws {
        var preferences = PlayerControlPreferences.standard
        preferences.layout = .compact
        let pins = PlayerControlPreferences.DockShortcut.allCases.filter { $0 != .automatic && $0 != .off }
        #expect(pins.count == 9)
        for pin in pins { preferences.toggleDockShortcut(pin) }
        for width: CGFloat in [1239, 1240, 1299, 1300, 1440] {
            let sample = try #require(PlayerDockPreviewContext(size: .init(width: width, height: 400),
                reservesEpisodeSpace: true, hasNextEpisode: true, mediaTitle: "Harbor House",
                episodeTitle: "S2 E6", pictureSignal: signal(.avPlayer)))
            let layout = sample.arrangement(for: preferences, usesAccessibilityText: false)
            #expect(layout.plan.showsNextInRow && layout.plan.showsSpeedInRow == (width >= 1300))
            #expect(layout.plan.shortcuts == Array(pins.prefix(width < 1240 ? 8 : 9)))
            let fixed = PlayerChromeLayoutPolicy.transportClusterWidth(includesNext: true) + 40
            #expect(layout.width - fixed - layout.plan.toolbarWidth == (width == 1440 ? 308 : 188))
            let preview = PlayerWindowDockPreview(preferences: preferences, context: sample).frame(width: width)
            try render(preview, name: "all-\(Int(width))")
        }
    }

    @Test func labelsUseTheActualPlayerAndKeepZoomSeparate() throws {
        let native = signal(.avPlayer)
        let fallback = signal(.ksPlayer)
        let direct = signal(.ksPlayer, direct: true)
        #expect(native.compactPicture == "3840×1608")
        #expect(native.summary == "Apple's player · 3840 × 1608 px")
        for invalid: CGSize? in [nil, .zero, CGSize(width: CGFloat.nan, height: 720)] {
            let missing = PlayerPictureSignal(activeEngine: .avPlayer, streamID: "fixture", route: nil,
                                              nativeBridge: false, picture: invalid)
            #expect(missing.picture == nil && missing.compactPicture == nil && missing.summary == "Apple's player")
        }
        var prefs = PlayerControlPreferences.decode(Data())
        prefs.dockShortcut = .picture
        for size in [DynamicTypeSize.large, .xxxLarge, .accessibility5] {
            let targets = HStack(spacing: 0) {
                PlayerDockPicturePinLabel(signal: native)
                PlayerDockPicturePinLabel(signal: fallback)
            }
            let face = try #require(ImageRenderer(content: targets.environment(\.dynamicTypeSize, size)).uiImage)
            #expect(face.size == CGSize(width: 120, height: 60))
            func menu(_ value: PlayerPictureSignal, technical: Bool, name: String) throws -> Data {
                let palette = PlayerToolsGroup(title: "Picture & View") {
                    Button { Issue.record("Unexpected Picture") } label: {
                        PlayerToolsPictureLabel(signal: value, showsTechnicalInfo: technical)
                    }
                    Button { Issue.record("Unexpected Versions") } label: {
                        PlayerToolsMenuRow(icon: "film.stack", title: "Versions", opensPage: true)
                    }
                    Button { Issue.record("Unexpected Zoom") } label: {
                        PlayerToolsMenuRow(icon: "crop", title: "Zoom", value: "125%")
                    }
                }.buttonStyle(.plain)
                return try render(palette.frame(width: 300).padding(12), size: size, name: "\(name)-\(size)")
            }
            let normal = try menu(native, technical: false, name: "native")
            let detailed = try menu(native, technical: true, name: "measured")
            let recovery = try menu(fallback, technical: false, name: "fallback")
            let chosen = try menu(direct, technical: false, name: "direct")
            #expect(normal != detailed && normal != recovery && chosen != recovery)
            let sample = try context(native, width: 960)
            for position in PlayerControlPreferences.Position.availableCases {
                prefs.position = position
                let preview = PlayerWindowDockPreview(preferences: prefs, context: sample)
                try render(preview.frame(width: 960), size: size, name: "\(position.rawValue)-\(size)")
            }
        }
    }

    @Test func directAndOverflowOpenPictureWithoutStartingAnotherEngine() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appending(path: "VPStudio/Views/Windows/Player/PlayerView.swift"),
                                encoding: .utf8)
        #expect(source.contains("presentDockPicture(signal, context: context, pinned: true)"))
        #expect(source.contains("presentDockPicture(signal, context: context, pinned: false)"))
        #expect(source.contains("PlayerToolsPictureLabel(signal: signal"))
        #expect(source.contains("player.tools.picture"))
        #expect(PlayerToolsMenuPlan(available: [.picture]).tools.contains(.picture))
        let start = try #require(source.range(of: "private func presentDockPicture("))
        let end = try #require(source.range(of: "private var compactNowPlaying:", range: start.upperBound..<source.endIndex))
        let body = source[start.lowerBound..<end.lowerBound]
        #expect(body.contains("pinned ? transportDockPlan.showsPicture : offersDockPicture"))
        #expect(body.contains("&& !transportDockPlan.showsPicture"))
        #expect(body.contains("ownsWindowedSource(context, failureOwner: nil)"))
        #expect(!body.contains("switchToStream(") && !body.contains("expandPlaybackView("))
    }

    @discardableResult
    private func render(_ content: some View, size: DynamicTypeSize = .large, name: String) throws -> Data {
        let view = content.background(VPColor.abyss).environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
        let data = try #require(ImageRenderer(content: view).uiImage?.pngData())
        if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_DOCK_OUT"] {
            try data.write(to: URL(fileURLWithPath: folder).appending(path: name + ".png"))
        }
        return data
    }
}
#endif
