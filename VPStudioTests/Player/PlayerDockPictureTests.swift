#if os(visionOS)
import SwiftUI
import Testing
@testable import VPStudio

@MainActor @Suite("Picture in the windowed dock")
struct PlayerDockPictureTests {
    private let source = "active-source"

    private func signal(_ player: PlayerEngineKind, mode: PlayerPlaybackMode = .apple,
                        bridge: Bool = false, picture: CGSize? = nil) -> PlayerPictureSignal {
        .init(activeEngine: player, streamID: source,
              route: .init(streamID: source, playbackMode: mode, orderedEngines: [player]),
              nativeBridge: bridge, picture: picture)
    }

    @Test func onlyTheCurrentSourceAndPictureOwnerCanReportDimensions() throws {
        let owner = NSObject()
        let size = CGSize(width: 1920, height: 800)
        let measurement = try #require(PlayerPlaybackPicture(owner: owner, size: size))
        let route = PlayerPlaybackEngineRoute(streamID: source, playbackMode: .ksPlayerDirect, orderedEngines: [.avPlayer])
        func status(_ item: AnyObject?, id: String, player: PlayerEngineKind? = .avPlayer) -> PlayerPictureSignal? {
            .current(player: player, owner: item, streamID: id, route: route, nativeBridge: true, picture: measurement)
        }
        #expect(status(owner, id: source)?.summary == "Apple's player · 1920 × 800 px")
        #expect(status(NSObject(), id: source)?.summary == "Apple's player")
        #expect(status(nil, id: source) == nil)
        #expect(status(owner, id: "replacement") == nil)
        #expect(status(owner, id: source, player: nil) == nil)
        #expect(PlayerPictureSignal.current(player: .avPlayer, owner: owner, streamID: source,
            route: nil, nativeBridge: false, picture: measurement) == nil)
    }

    @Test func aDirectChoiceAndANativeRefusalAreDifferentStates() {
        let direct = signal(.ksPlayer, mode: .ksPlayerDirect)
        let recovery = signal(.ksPlayer)
        #expect(direct.engine == "VPStudio Player")
        #expect(direct.explanation?.contains("Playback settings") == true)
        #expect(recovery.engine == "VPStudio Player fallback")
        #expect(recovery.explanation?.contains("another version") == true)
        #expect(signal(.avPlayer).explanation == nil)
        #expect(signal(.avPlayer, bridge: true).explanation?.contains("Apple's player") == true)
    }

    @Test(arguments: [true, false])
    func largeTextKeepsACompletePlayerName(compact: Bool) async throws {
        let labels = VStack(spacing: 12) {
            ForEach([PlayerEngineKind.ksPlayer, .avPlayer], id: \.self) { kind in
                PlayerDockPictureLabel(signal: signal(kind), showsTechnicalInfo: false, compact: compact)
            }
        }
        .environment(\.dynamicTypeSize, .accessibility5)
        let host = SwiftUIViewDiagnosticHost.LiveHost(labels, width: 460, height: 300)
        defer { host.close() }
        let ready = await SwiftUIViewDiagnosticHost.waitUntil {
            let text = host.accessibleText()
            return text.contains("VPStudio") && text.contains("Apple's player")
        }
        #expect(ready, "\(host.accessibleText())")
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func pictureZoomButtonsFitAndOnlyEditTheCurrentSource(size: DynamicTypeSize) async throws {
        let picture = PlayerPicturePresentation()
        picture.windowStage = .init(CGSize(width: 960, height: 540), ratio: 16.0 / 9)
        let source = BindingBoxForZoom()
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            PlayerZoomChoice(picture: picture) { source.isCurrent }
                .environment(\.dynamicTypeSize, size), width: 368, height: 1_000)
        defer { host.close() }
        func button(_ name: String) -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                $0.accessibilityLabel == name && $0.accessibilityTraits.contains(.button)
            }
        }
        let ready = await SwiftUIViewDiagnosticHost.waitUntil { button("Custom") != nil }
        try #require(ready)
        for mode in PlayerPictureFraming.Mode.allCases {
            let frame = try #require(button(mode.rawValue)).accessibilityFrame
            #expect(frame.height >= 60 && frame.width >= 60 && frame.width <= 368)
        }
        try #require(host.activate("Custom"))
        let expanded = await SwiftUIViewDiagnosticHost.waitUntil {
            picture.framing.mode == .custom && button("Zoom in") != nil
        }
        try #require(expanded)
        for name in ["Zoom in", "Zoom out", "Move picture left", "Move picture right", "Move picture up", "Move picture down"] {
            let frame = try #require(button(name)).accessibilityFrame
            #expect(frame.height >= 60 && frame.width >= 60)
        }
        try #require(host.activate("Zoom in"))
        let changed = await SwiftUIViewDiagnosticHost.waitUntil { picture.framing.percent > 100 }
        try #require(changed)
        let edited = picture.framing
        source.isCurrent = false
        try #require(host.activate("Fit"))
        try #require(host.activate("Zoom in"))
        #expect(picture.framing == edited)
        source.isCurrent = true
        try #require(host.activate("Fit"))
        #expect(picture.framing == .fit)
    }

    private final class BindingBoxForZoom { var isCurrent = true }

    @Test func theTitleKeepsItsSpaceInNarrowWindows() {
        for large in [true, false] {
            let threshold: CGFloat = large ? 660 : 520
            #expect(PlayerDockPictureLabel.fits(width: threshold, accessibility: large))
            for width in [threshold - 0.5, 0, .infinity, .nan] {
                #expect(!PlayerDockPictureLabel.fits(width: width, accessibility: large))
            }
        }
    }

    @Test func guideInTheHeaderLeavesRoomForCurrentEpisodeAndTitle() throws {
        let value = signal(.ksPlayer)
        for size in [DynamicTypeSize.large, .xxxLarge, .accessibility5] {
            let large = size.isAccessibilitySize
            let minWidth: CGFloat = large ? 660 : 520
            let fullWidth: CGFloat = large ? 824 : 640
            #expect(!PlayerDockPictureLabel.usesCompactLabel(width: fullWidth, accessibility: large, besideGuide: true))
            let compact = PlayerDockPictureLabel.usesCompactLabel(width: minWidth, accessibility: large, besideGuide: true)
            #expect(compact)
            let header = HStack(spacing: 12) {
                PlayerCompactNowPlayingLabel(title: "Harbor House", coordinate: .init(season: 12, episode: 126),
                    episodeTitle: "The Lantern", warnings: [])
                PlayerEpisodeGuideLabel(showsLabel: true).fixedSize()
                Spacer(minLength: 0)
                PlayerDockPictureLabel(signal: value, showsTechnicalInfo: false, compact: compact)
            }
            .padding(.horizontal, 16).frame(width: minWidth)
            .background(VPColor.abyss)
            .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
            let image = try #require(ImageRenderer(content: header).uiImage)
            #expect(image.size.width == minWidth && image.size.height >= VPSpace.minTapTarget)
            try save(image, name: "guide-\(size)")
        }
    }

    @Test func engineAndDetailsFitOneTargetWithoutAdvertisingAnUnmeasuredSize() throws {
        let high = signal(.avPlayer, picture: CGSize(width: 3840, height: 2160))
        let direct = signal(.ksPlayer, mode: .ksPlayerDirect, picture: CGSize(width: 1920, height: 800))
        let fallback = signal(.ksPlayer)
        for size in [DynamicTypeSize.large, .xxxLarge, .accessibility5] {
            func button(_ value: PlayerPictureSignal, _ technical: Bool) throws -> UIImage {
                let button = PlayerDockPictureButton(signal: value, showsTechnicalInfo: technical) {
                    Issue.record("Rendering must not open Picture")
                }
                .environment(\.dynamicTypeSize, size)
                .environment(\.colorScheme, .dark)
                let image = try #require(ImageRenderer(content: button).uiImage)
                #expect(image.size.height == VPSpace.minTapTarget)
                #expect(image.size.width == (size.isAccessibilitySize ? 226 : 196))
                return image
            }
            let normal = try button(high, false)
            let technical = try button(high, true)
            let noSize = try button(signal(.avPlayer), true)
            #expect(normal.pngData() == noSize.pngData())
            if size == .large { #expect(technical.pngData() != noSize.pngData()) }
            let ks = try button(direct, false)
            #expect(ks.pngData() != normal.pngData())
            let examples = VStack(alignment: .leading, spacing: 12) {
                ForEach([high, direct, fallback].indices, id: \.self) { i in
                    let value = [high, direct, fallback][i]
                    PlayerDockPictureLabel(signal: value, showsTechnicalInfo: false)
                    PlayerDockPictureLabel(signal: value, showsTechnicalInfo: true)
                    PlayerPictureSignalRow(signal: value)
                        .frame(width: 320, alignment: .leading).padding(.bottom, 12)
                }
            }
            .padding(16).background(VPColor.abyss)
            .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
            try save(try #require(ImageRenderer(content: examples).uiImage), name: "signals-\(size)")
        }
    }

    @Test func previewKeepsTheSignalBelowTheMovieAndNeverAddsATransportSlot() throws {
        // A private store: the argument domain is shared by every UserDefaults in
        // the process, so a value put there leaks into suites running alongside.
        let defaultsName = "dock-preview.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: defaultsName))
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        let signal = signal(.avPlayer, bridge: true, picture: .init(width: 1920, height: 1080))
        for width in [CGFloat(960), 700, 560, 559] {
            for size in [DynamicTypeSize.large, .accessibility5] {
                for detached in [true, false] {
                    let prefs = detached ? PlayerControlPreset.pictureFirst.applying(to: .standard) : .standard
                    defaults.set(prefs.encoded, forKey: PlayerControlPreferences.storageKey)
                    func render(_ value: PlayerPictureSignal?) throws -> UIImage {
                        let sample = try #require(PlayerDockPreviewContext(size: .init(width: width, height: 540),
                            reservesEpisodeSpace: true, hasNextEpisode: true, mediaTitle: "Harbor House",
                            episodeTitle: "S2 · E6 · The Lantern", pictureSignal: value))
                        let panel = PlayerWindowDockPreview(preferences: prefs, context: sample)
                            .defaultAppStorage(defaults)
                            .frame(width: width).background(VPColor.abyss)
                            .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
                        return try #require(ImageRenderer(content: panel).uiImage)
                    }
                    let shown = try render(signal)
                    let base = try render(nil)
                    let visible = detached && width >= (size.isAccessibilitySize ? 700 : 560)
                    #expect(shown.size == base.size && shown.size.width == width)
                    let shownImage = try #require(shown.cgImage)
                    let shownBytes = try TestBitmap.rgba(shownImage)
                    let baseImage = try #require(base.cgImage)
                    try #require(shownImage.width == baseImage.width && shownImage.height == baseImage.height)
                    let baseBytes = try TestBitmap.rgba(baseImage)
                    let delta = pixelDelta(shownBytes, baseBytes, width: shownImage.width, height: shownImage.height)
                    let context = "width=\(width) size=\(size) detached=\(detached) pixels=\(delta.pixels) bounds=\(delta.bounds) peak=\(delta.peak)"
                    // A fresh render can dither a couple of edge pixels by one level.
                    // Keep raw inequality for visible controls and require a clear signal.
                    let changed = delta.pixels > 4
                    if visible {
                        #expect(shownBytes != baseBytes)
                        #expect(delta.pixels > 100 && delta.peak > 20, "\(context)")
                        print("DOCK_PICTURE_SIGNAL \(context)")
                    }
                    #expect(changed == visible, "\(context)")
                    if changed != visible {
                        let id = UUID().uuidString
                        let folder = URL.cachesDirectory.appending(path: "DockPictureQA/\(id)", directoryHint: .isDirectory)
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        try #require(shown.pngData()).write(to: folder.appending(path: "shown.png"))
                        try #require(base.pngData()).write(to: folder.appending(path: "base.png"))
                        print("DOCK_PICTURE_MISMATCH id=\(id) \(context)")
                        let sameShown = try render(signal)
                        let sameBase = try render(nil)
                        let nextShown = try TestBitmap.rgba(#require(sameShown.cgImage))
                        let nextBase = try TestBitmap.rgba(#require(sameBase.cgImage))
                        print("DOCK_PICTURE_CONTROLS id=\(id) shownStable=\(shownBytes == nextShown) baseStable=\(baseBytes == nextBase) controlsEqual=\(nextShown == nextBase)")
                    }
                    if detached { try save(shown, name: "header-\(Int(width))-\(size)") }
                }
            }
        }
    }

    @Test func directEntryRechecksOwnershipAndReusesTheGuardedQualityPage() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let player = try String(contentsOf: root.appending(path: "VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        func section(_ from: String, _ to: String) throws -> Substring {
            let start = try #require(player.range(of: from))
            let end = try #require(player.range(of: to, range: start.upperBound..<player.endIndex))
            return player[start.upperBound..<end.lowerBound]
        }
        let header = try section("private var titleMetadataBlock:", "private var compactNowPlaying:")
        for guardText in ["titleUsesDetachedDock && showsTransportDeck", "!windowedNextEpisodeUsesDock",
                          "ownsWindowedSource(context, failureOwner: nil)", "activePictureSignal?.player == signal.player",
                          // The dock panel rule since 2026-12-23: the Picture page and the guide take a
                          // press while another dock panel is open, and refuse under a sheet as before.
                          "acceptsDockPanelPress", "dockPage = .picture(context)"] {
            #expect(header.contains(guardText))
        }
        #expect(!header.contains("switchToStream(") && !header.contains("loadChoices("))
        #expect(player.contains("case .picture: AnyView(playbackPictureOptions)"))
        let page = try section("private var playbackPictureOptions:", "private var playbackControlOptions:")
        #expect(page.contains("PlayerPictureSignalRow(signal: signal)"))
        #expect(page.contains("if let item = streamingQualityItem, !item.choices.isEmpty"))
        #expect(page.contains("canMutateSharedPlayerState && streamingQualityItem === item"))
        #expect(page.contains("player.picture.versions"))
    }

    private func pixelDelta(_ a: Data, _ b: Data, width: Int, height: Int)
        -> (pixels: Int, peak: Int, bounds: String) {
        guard a != b else { return (0, 0, "none") }
        var count = 0, peak = 0, x0 = width, y0 = height, x1 = -1, y1 = -1
        a.withUnsafeBytes { (left: UnsafeRawBufferPointer) in
            b.withUnsafeBytes { (right: UnsafeRawBufferPointer) in
                for pixel in 0..<(width * height) {
                    let start = pixel * 4
                    var change = 0
                    for index in start..<(start + 4) {
                        change = max(change, abs(Int(left[index]) - Int(right[index])))
                    }
                    peak = max(peak, change)
                    guard change > 1 else { continue }
                    count += 1
                    let x = pixel % width, y = pixel / width
                    x0 = min(x0, x); x1 = max(x1, x)
                    y0 = min(y0, y); y1 = max(y1, y)
                }
            }
        }
        let bounds = count == 0 ? "none" : "\(x0),\(y0)–\(x1),\(y1)"
        return (count, peak, bounds)
    }

    private func save(_ image: UIImage, name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["VPSTUDIO_DOCK_OUT"] else { return }
        try #require(image.pngData()).write(to: URL(fileURLWithPath: directory).appending(path: "\(name).png"))
    }
}
#endif
