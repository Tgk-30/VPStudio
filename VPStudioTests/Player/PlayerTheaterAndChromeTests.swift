import Foundation
import Testing
#if os(visionOS)
import AVKit
import SwiftUI
#endif
@testable import VPStudio

@Suite("Shared player chrome and Apple Theater")
struct PlayerTheaterAndChromeTests {
    @Test func topSignAndDialogueFollowThePictureUntilTheyReachTheTitleAndDock() throws {
        let stage = CGSize(width: 960, height: 640)
        let sign = try #require(NativeWindowCaptionContent.Placement(
            settings: "line:0%,start position:25%,center align:center"))
        let size = CGSize(width: 140, height: 44)
        for fill in [false, true] {
            for shown in [false, true] {
                let dock = PlayerChromeLayoutPolicy.captionInset(controlsVisible: shown,
                    dockBottomPadding: 24, deckHeight: 184)
                let canvas = try #require(NativeWindowCaptionGeometry.Canvas(stage: stage, videoAspectRatio: 2,
                    topInset: shown ? 144 : 0, bottomInset: dock, fillsVideoSurface: fill))
                let dialogue = canvas.dialogueFrame(size: size)
                let signs = try #require(canvas.signFrames(for: [(sign, size)], above: dialogue))
                let frame = try #require(signs.first)
                // Fit shows the 960 x 480 movie; Fill crops 160 points from each side.
                #expect(frame.midX == (fill ? 160 : 240))
                #expect(dialogue.midX == stage.width / 2)
                #expect(frame.maxY < dialogue.minY)
                if shown {
                    #expect(frame.minY == 144)
                    #expect(dialogue.maxY < stage.height - 24 - 184)
                } else if fill {
                    #expect(frame.minY < 80 && dialogue.maxY > 560)
                } else {
                    #expect(frame.minY >= 80 && dialogue.maxY <= 560)
                }
            }
        }
    }

    #if os(visionOS)
    @MainActor @Test func loadedCaptionsClearWindowControlsAndReturnOnReplayWithoutReselection() async throws {
        let source = """
            WEBVTT

            00:00.250 --> 00:02.000 line:0%,start position:25%,center align:center
            North Gate

            00:00.500 --> 00:02.000
            Wait for me.
            """
        let item = Subtitle(id: "gate", language: "en", fileName: "gate.vtt", url: "", format: .vtt)
        let engine = VPPlayerEngine()
        engine.currentTime = 1
        engine.duration = 2
        engine.installPreparedExternalSubtitle(try PreparedExternalSubtitle.parseBody(Data(source.utf8), source: item))
        engine.updateSubtitleText(at: 1)
        try #require(engine.currentSubtitleFormatting?.positioned.count == 1)
        let stream = StreamInfo(streamURL: URL(fileURLWithPath: "/no-such-movie.mp4"), quality: .hd1080p,
            codec: .h265, audio: .unknown, source: .webDL, hdr: .hdr10, fileName: "Gate.mp4",
            sizeBytes: nil, debridService: "fixture")
        let request = PlayerSessionRequest(stream: stream, availableStreams: [stream],
            mediaTitle: "Station", mediaId: "tt1234567")
        let app = IsolatedAppState.make()
        app.activePlayerSession = request
        let name = "window-captions.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(PlayerControlPreferences.standard.encoded, forKey: PlayerControlPreferences.storageKey)
        let cinema = CinemaSettings(loadPersisted: false, defaults: defaults)
        func mount(controls: Bool, failed: Bool = false) -> SwiftUIViewDiagnosticHost.LiveHost {
            let view = PlayerView(stream: stream, availableStreams: [stream], mediaTitle: request.mediaTitle,
                mediaId: request.mediaId, sessionID: request.id, sessionRequest: request,
                initialPlaybackState: failed ? .failed : .playing, initialPlaybackError: failed ? "Interrupted" : nil,
                initialActiveEngine: .ksPlayer, initialIsPlayerSurfaceReadyForDisplay: !failed,
                initialIsShowingControls: controls, disablesAutomaticTasks: true)
                .environment(app).environment(engine).environment(cinema).defaultAppStorage(defaults)
                .environment(\.artworkDemandSuspended, true).environment(\.dynamicTypeSize, .large)
                .frame(width: 1_100, height: 680)
            return SwiftUIViewDiagnosticHost.LiveHost(view, width: 1_100, height: 680)
        }

        func frames(_ host: SwiftUIViewDiagnosticHost.LiveHost) -> [String: CGRect] {
            var result: [String: CGRect] = [:]
            for element in SwiftUIViewDiagnosticHost.elements(host.rootView) {
                guard let label = element.accessibilityLabel,
                      ["North Gate", "Wait for me.", "Close player", "Player Tools"].contains(label),
                      !element.accessibilityFrame.isEmpty else { continue }
                // The idle dock stays mounted. The recursive host can find its
                // disabled descendants; only an enabled button identifies live tools.
                if label == "Player Tools" {
                    guard element.accessibilityTraits.contains(.button),
                          !element.accessibilityTraits.contains(.notEnabled) else { continue }
                }
                result[label] = element.accessibilityFrame
            }
            return result
        }
        func hasCue(_ host: SwiftUIViewDiagnosticHost.LiveHost) -> Bool {
            host.accessibleText().contains { $0.contains("North Gate") || $0.contains("Wait for me.") }
        }

        let hidden = mount(controls: false)
        let bare = await SwiftUIViewDiagnosticHost.waitUntil {
            let f = frames(hidden)
            return f["North Gate"] != nil && f["Wait for me."] != nil
        }
        let picture = frames(hidden)
        hidden.close()
        try #require(bare, "Missing separate sign and dialogue: \(picture)")
        let upper = try #require(picture["North Gate"])
        let lower = try #require(picture["Wait for me."])
        #expect(picture["Close player"] == nil && picture["Player Tools"] == nil)

        do {
            let host = mount(controls: true)
            defer { host.close() }
            // The first layout pass has not yet measured the title and deck.
            let ready = await SwiftUIViewDiagnosticHost.waitUntil {
                let f = frames(host)
                guard let title = f["Close player"], let tools = f["Player Tools"],
                      let sign = f["North Gate"], let dialogue = f["Wait for me."] else { return false }
                return title.maxY <= sign.minY && dialogue.maxY <= tools.minY
            }
            let f = frames(host)
            try #require(ready, "Caption clearance: \(f)")
            let sign = try #require(f["North Gate"])
            let dialogue = try #require(f["Wait for me."])
            #expect(upper.minY < sign.minY && lower.maxY > dialogue.maxY)
            #expect(sign.midX < dialogue.midX && sign.maxY < dialogue.minY)
            engine.markPlaybackEnded(at: 2)
            try #require(await SwiftUIViewDiagnosticHost.waitUntil {
                host.rootView.window != nil && !hasCue(host) && frames(host)["Player Tools"] != nil
            })
            #expect(engine.subtitlesEnabled && engine.selectedSubtitleTrack == 0)
            engine.hasPlaybackEnded = false
            try #require(await SwiftUIViewDiagnosticHost.waitUntil {
                let restored = frames(host)
                return restored["North Gate"] != nil && restored["Wait for me."] != nil
            })
        }
        let failed = mount(controls: true, failed: true)
        defer { failed.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { failed.accessibleText().contains("Try Again") })
        #expect(!hasCue(failed))
        #expect(engine.subtitlesEnabled && engine.selectedSubtitleTrack == 0)
    }
    #endif

    @Test func sameMovieRemuxHandoffOwnsItsEndpointAndAwaitsTeardownBeforeAnotherSource() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let player = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let engine = try String(contentsOf: root.appendingPathComponent("VPStudio/Services/Player/Engines/AVPlayerEngine.swift"), encoding: .utf8)
        #expect(player.contains("remuxMatroska: remux"))
        #expect(player.contains("sourceTime: exactChapterTarget ?? pendingAppleTheaterHandoff?.resumeTarget ?? recoveryContext?.resumeTarget ?? resumeTarget ?? 0"))
        let normalizedEngine = engine.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        #expect(normalizedEngine.contains("session.start(preparingSourceTime: sourceTime, episodeStart: sourceTime == 0 ? episodeStart : nil)"))
        #expect(player.contains("retained: retainedPlaybackMode, preferenceRevision: { playbackModeRevision }"))
        #expect(player.contains("nativeBridgeSupported: canAttemptNativeBridge"))
        let expansionStart = try #require(player.range(of: "private func openAppleEnvironmentFromSystemPicker("))
        let expansionEnd = try #require(player.range(of: "private var nativeTheaterAlternative:", range: expansionStart.upperBound..<player.endIndex))
        let expansion = player[expansionStart.lowerBound..<expansionEnd.lowerBound]
        #expect(!expansion.contains("startPlaybackPreparation("))
        #expect(!expansion.contains("switchToStream("))
        #expect(!expansion.contains("pendingAppleTheaterHandoff ="))
        #expect(player.contains("startsPaused: !handoff.requestsPlayback"))
        #expect(player.contains("await nativeMediaTeardownTask?.value"))
        #expect(player.contains("await AVPlayerEngine.discardPreparedSession(prepared)"))
        #expect(player.contains("owner.stop()") && player.contains("await owner.shutdown()"))
        let factoryStart = try #require(engine.range(of: "static func makeBridge(url: URL, session: NativeMediaVODSession)"))
        let factoryEnd = try #require(engine.range(of: "struct AVPlayerEngine: PlayerEngine",
            range: factoryStart.upperBound..<engine.endIndex))
        let factory = engine[factoryStart.lowerBound..<factoryEnd.lowerBound]
        #expect(engine.contains("item = try await AVPlayerItemPreparation.makeBridge(url: url, session: session)"))
        #expect(factory.contains("let asset = AVURLAsset(url: url)"))
        #expect(factory.contains("return NativeMediaVODPlayerItem(asset: asset, session: session)"))
        #expect(factory.contains("onCancel: { session.stop() }"))
        #expect(engine.contains("await session.shutdown()"))
        #expect(!engine.contains("markingTrustedConfiguredServerURL"))
    }

    @Test func progressiveCaptionAdaptationIsLimitedToEligibleNativeISOResumes() {
        let url = "https://93.184.216.34/delivery"
        let movie = Fixtures.stream(url: url, codec: .h264, fileName: "Movie.h264.mp4")
        #expect(NativeMediaVODSession.canAttemptProgressiveCaptionResume(movie, sourceTime: 52.75))
        for time in [0, 14.99, -1, .infinity, .nan] as [Double] {
            #expect(!NativeMediaVODSession.canAttemptProgressiveCaptionResume(movie, sourceTime: time))
        }
        let otherFormats = [
            Fixtures.stream(url: url, codec: .h264, fileName: "Movie.h264.mkv"),
            Fixtures.stream(url: url, codec: .h264, fileName: "Movie.h264.3D.SBS.mp4"),
            Fixtures.stream(url: url, codec: .h264, hdr: .hdr10, fileName: "Movie.h264.mp4"),
            Fixtures.stream(url: url, codec: .h265, hdr: .dolbyVision, fileName: "Movie.h265.mp4"),
            Fixtures.stream(url: url, codec: .h265, hdr: .hdr10Plus, fileName: "Movie.h265.mp4"),
        ]
        for stream in otherFormats {
            #expect(!NativeMediaVODSession.canAttemptProgressiveCaptionResume(stream, sourceTime: 52.75))
        }
        for hdr: HDRFormat in [.sdr, .hdr10, .hlg] {
            let hevc = Fixtures.stream(url: url, codec: .h265, hdr: hdr, fileName: "Movie.hevc.mp4")
            #expect(NativeMediaVODSession.canAttemptProgressiveCaptionResume(hevc, sourceTime: 52.75))
            #expect(!NativeMediaVODSession.canAttemptProgressiveCaptionResume(hevc, sourceTime: 0))
        }
    }

    @Test func expandIsAnUnconditionalPrimaryButtonWithItsOwnTargetAndSharedAction() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let player = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let start = try #require(player.range(of: "private var playerPrimaryTools: some View"))
        let end = try #require(player.range(of: "private func expandPlaybackView()", range: start.upperBound..<player.endIndex))
        let primary = player[start.lowerBound..<end.lowerBound]
        #expect(primary.contains("expandPlaybackView()"))
        #expect(primary.contains("guard renderedControl == primaryViewingControl, renderedControl.isEnabled"))
        #expect(primary.contains("player.primary.expand"))
        #expect(primary.contains("arrow.up.left.and.arrow.down.right"))
        #expect(primary.contains("Expand view"))
        #expect(!primary.contains("showsEnvironmentShortcut"))
        #expect(primary.contains("playbackOptionsMenu"))
        #expect(player.contains("case .expandViewing:\n            expandPlaybackView()"))
        #expect(player.contains("case \"expand\":\n                expandPlaybackView()"))
        #expect(PlayerChromeLayoutPolicy.primaryToolbarWidth(includesSpeed: false) == VPSpace.minTapTarget * 3)
        let deck = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerTransportDeck.swift"), encoding: .utf8)
        let type = try #require(deck.range(of: "struct PlayerTransportDeck: View"))
        let endOfDeck = try #require(deck.range(of: "struct PlayerPictureTitlePlate", range: type.upperBound..<deck.endIndex))
        let shared = deck[type.upperBound..<endOfDeck.lowerBound]
        let layout = try #require(shared.range(of: "dockLayout {"))
        let endOfChildren = try #require(shared.range(of: ".padding(.horizontal, PlayerChromeLayoutPolicy.horizontalPadding)",
            range: layout.upperBound..<shared.endIndex))
        let children = String(shared[layout.upperBound..<endOfChildren.lowerBound])
            .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        #expect(children.contains("timeline stableTransport HStack(spacing: 0) { if plan.layout == .compact { if let leading { leading.frame(width: plan.volume.compactWidth, alignment: .leading) } shortcuts } toolbar.frame(width: plan.primaryWidth)"))
        let full = PlayerChromeLayoutPolicy.dockPlan(width: 840, hasEpisodes: false, preferences: .standard,
            shortcuts: .init(episodes: false, audio: true, window: .auto))
        #expect(full.showsAudio && full.showsShape && full.toolbarWidth == VPSpace.minTapTarget * 6)
        let expand = try #require(primary.range(of: "private var playerExpandControl:"))
        let shortcuts = primary[..<expand.lowerBound]
        #expect(!shortcuts.contains("arrow.up.left.and.arrow.down.right"))
        #expect(shortcuts.contains("openNowPlayingEpisodeGuide(guide)"))
        #expect(shortcuts.contains("requestEnvironmentPicker()"))
        #expect(shortcuts.contains("deckToolLabel(availability.windowSymbol, title: availability.windowAction, ready:"))
        #expect(!shortcuts.contains("expandPlaybackView()"))
        #expect(children.contains("if plan.layout == .comfortable, leading != nil || shortcuts != nil"))
        #expect(children.contains("if let leading { leading.frame(width: PlayerChromeLayoutPolicy.inlineVolumeWidth, alignment: .leading) } shortcuts"))
        #expect(shared.contains("case .compact: AnyLayout(PlayerCompactTransportLayout(allowsOneRow: !typeSize.isAccessibilitySize))"))
        #expect(shared.contains("case .comfortable: AnyLayout(PlayerComfortableTransportLayout())"))
    }

    @Test func viewingNavigatesDirectlyToTheProductionSourceList() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let viewing = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerViewingSheet.swift"), encoding: .utf8)
        let player = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        #expect(viewing.contains("NavigationStack(path: $path)"))
        #expect(viewing.contains(".navigationDestination(for: Destination.self)"))
        #expect(viewing.contains("playbackSources(onlyExpandedCandidates)"))
        #expect(viewing.contains("path.append(.sources(onlyExpandedCandidates: onlyExpandedCandidates))"))
        #expect(!viewing.contains("onChooseSource"))
        #expect(player.contains("playbackSourceOptions(fromViewing: true, onlyExpandedCandidates: onlyExpandedCandidates)"))
        let start = try #require(player.range(of: "private func playbackSourceOptions(fromViewing: Bool,"))
        let nativeList = try #require(player.range(of: "playerSourceChoiceList(fromViewing: fromViewing,",
            range: start.upperBound..<player.endIndex))
        let macBranch = try #require(player.range(of: "#else", range: nativeList.upperBound..<player.endIndex))
        #expect(player[nativeList.upperBound..<macBranch.lowerBound].contains(
            "onClose: { dismissPlaybackSourcePage(fromViewing: fromViewing) }"))
        #expect(player.contains("if fromViewing { isShowingEnvironmentPicker = false }"))
        #expect(player.contains("String(stream.fileName.prefix(180))"))
        #expect(player.contains("scheduleDeferredEnvironmentMenuAction"))
    }

    #if os(visionOS)
    @MainActor @Test func subtitlePagesKeepEveryRowDarkOverWhiteVideo() throws {
        for page in PlayerSubtitleSheetPage.allCases {
            // Sample both margins at the top, middle and bottom of the page.
            // Rendering over white catches transparent backgrounds and seams.
            let rows = VStack(spacing: 0) {
                ForEach(0..<3) { _ in
                    Color.clear.frame(width: 240, height: 60)
                        .overlay { Text("English").foregroundStyle(.white) }
                }
            }
            .modifier(page)
            .background(.white)
            let renderer = ImageRenderer(content: rows)
            renderer.scale = 1
            let image = try #require(renderer.cgImage)
            for y in [30, 90, 150] {
                for x in [12, 228] {
                    let sample = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
                    var pixel = [UInt8](repeating: 0, count: 4)
                    try pixel.withUnsafeMutableBytes { buffer in
                        let context = try #require(CGContext(data: buffer.baseAddress, width: 1, height: 1,
                            bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
                        context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                    }
                    #expect(pixel[3] == 255 && pixel.prefix(3).allSatisfy { $0 < 112 },
                            "\(page) at \(x),\(y): \(pixel)")
                }
            }
        }
    }

    /// The Audio sheet's own surface and its groups of rows, over a white picture and in a light
    /// window: opaque and dark behind the white text, in every theme.
    @MainActor @Test func theAudioSheetsPageAndRowsStayDarkOverWhiteVideo() throws {
        for theme in VPInterfaceTheme.allCases {
            let image = try VPColor.$themeOverride.withValue(theme) {
                let page = VStack(spacing: 0) {
                    Color.clear.frame(width: 80, height: 40)
                    PlayerPanelSurface.row.frame(width: 80, height: 40)
                }
                let renderer = ImageRenderer(content: page.playerPanelPage()
                    .background(.white).environment(\.colorScheme, .light))
                renderer.scale = 1
                return try #require(renderer.cgImage)
            }
            for (part, y) in [("page", 20), ("row", 60)] {
                let sample = try #require(image.cropping(to: CGRect(x: 40, y: y, width: 1, height: 1)))
                var pixel = [UInt8](repeating: 0, count: 4)
                try pixel.withUnsafeMutableBytes { buffer in
                    let context = try #require(CGContext(data: buffer.baseAddress, width: 1, height: 1,
                        bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
                    context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                }
                #expect(pixel[3] == 255 && pixel.prefix(3).allSatisfy { $0 < 112 }, "\(theme) \(part): \(pixel)")
            }
        }
    }
    #endif

    @Test func trackSheetsStayLegibleOverBrightVideo() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let management = try String(contentsOf: root.appendingPathComponent(
            "VPStudio/Views/Windows/Player/PlayerSubtitleFileImportSection.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "private var subtitlePickerSheet: some View {"))
        let end = try #require(source.range(of: "private var playPausePresentation:", range: start.upperBound..<source.endIndex))
        let sheets = source[start.lowerBound..<end.lowerBound]
        let catalog = try #require(sheets.range(of: "private func windowSubtitleCatalogPage("))
        let endCatalog = try #require(sheets.range(of: "private func showSubtitleTiming()"))
        let loadedTracks = try #require(sheets.range(of: "private var manageLoadedSubtitleTracks: some View"))
        let audio = try #require(sheets.range(of: "private var audioPickerSheet: some View"))
        let darkSurface = ".background(.black.opacity(0.88))"
        let managementStart = try #require(management.range(of: "struct PlayerLoadedSubtitleLibraryView: View"))
        let managementEnd = try #require(management.range(of: "struct PlayerLoadedSubtitleRemovalReview: View"))
        #expect(sheets[catalog.lowerBound..<endCatalog.lowerBound].contains(".scrollContentBackground(.hidden)\n        \(darkSurface)"))
        #expect(sheets[loadedTracks.lowerBound..<audio.lowerBound].contains("return PlayerLoadedSubtitleLibraryView("))
        let loadedLibrary = management[managementStart.lowerBound..<managementEnd.lowerBound]
        #expect(loadedLibrary.contains(".scrollContentBackground(.hidden)\n        \(darkSurface)"))
        #expect(loadedLibrary.contains("\(darkSurface)\n            .navigationTitle(\"Review Removal\")"))
        // The Audio sheet and its timing page sit on the panels' shared solid surface, not on 88%
        // black; that surface is measured in theAudioSheetsPageAndRowsStayDarkOverWhiteVideo.
        let audioSheet = sheets[audio.lowerBound...]
        #expect(audioSheet.contains("PlayerPanelList {"))
        #expect(audioSheet.components(separatedBy: ".playerPanelPage()").count == 3)
        #expect(audioSheet.components(separatedBy: ".presentationBackground(PlayerPanelSurface.fill)").count == 2)
        #expect(sheets.components(separatedBy: ".presentationBackground(.black.opacity(0.88))").count == 2)
        #expect(sheets.components(separatedBy: ".preferredColorScheme(.dark)").count == 3)
    }

    @Test func bothWindowedEnginesUseTheSameChromeButSystemExpansionDoesNot() {
        #expect(PlayerChromeLayoutPolicy.showsAppChrome(usesNativeSurface: true, isNativeExpanded: false))
        #expect(PlayerChromeLayoutPolicy.showsAppChrome(usesNativeSurface: false, isNativeExpanded: false))
        #expect(!PlayerChromeLayoutPolicy.showsAppChrome(usesNativeSurface: true, isNativeExpanded: true))
    }

    @Test func deckFitsRealWindowWidthsWithoutImposingAClippingMinimum() {
        var noSlider = PlayerControlPreferences.standard
        noSlider.prefersVolumeInDock = false
        for width: CGFloat in [320, 640, 780, 1_024, 1_366, 2_048] {
            let regular = PlayerChromeLayoutPolicy.deckWidth(containerWidth: width, compactPreference: false)
            let compact = PlayerChromeLayoutPolicy.deckWidth(containerWidth: width, compactPreference: true)
            #expect(regular <= width - 40)
            #expect(regular <= 840)
            #expect(compact == (width >= 1_004 ? 964 : min(800, width - 40)))
            let smaller = PlayerChromeLayoutPolicy.deckWidth(containerWidth: width, compactPreference: true, preferences: noSlider)
            #expect(smaller <= regular && smaller == min(800, width - 40))
        }
        #expect(PlayerChromeLayoutPolicy.deckWidth(containerWidth: 0, compactPreference: false) == 840)
        #expect(PlayerChromeLayoutPolicy.deckWidth(containerWidth: .nan, compactPreference: false) == 840)
    }

    @Test func captionsUseMeasuredDeckHeightInsteadOfAnOldFixedOffset() {
        #expect(PlayerChromeLayoutPolicy.captionInset(controlsVisible: true, dockBottomPadding: 18, deckHeight: 300) == 336)
        #expect(PlayerChromeLayoutPolicy.captionInset(controlsVisible: true, dockBottomPadding: -10, deckHeight: 224) == 242)
        #expect(PlayerChromeLayoutPolicy.captionInset(controlsVisible: true, dockBottomPadding: .nan, deckHeight: .nan) == 162)
        #expect(PlayerChromeLayoutPolicy.captionInset(controlsVisible: false, dockBottomPadding: 18, deckHeight: 300) == 36)
    }

    @Test func belowPictureDockDoesNotRaiseCaptionsOrCoverSystemPlayback() {
        func placement(_ position: PlayerControlPreferences.Position, shown: Bool = true,
                       covered: Bool = false, switching: Bool = false) -> PlayerChromeLayoutPolicy.DockPresentation {
            PlayerChromeLayoutPolicy.dockPresentation(position: position, showsDock: shown,
                isWindowCovered: covered, isSwitchingToSystemPlayer: switching)
        }
        #expect(placement(.bottom) == .overPicture)
        #expect(placement(.raised) == .overPicture)
        #expect(placement(.belowPicture) == .belowPicture)
        #expect(placement(.belowPicture, shown: false) == .hidden)
        #expect(placement(.belowPicture, covered: true) == .hidden)
        #expect(placement(.belowPicture, switching: true) == .hidden)
        let detached = placement(.belowPicture)
        #expect(PlayerChromeLayoutPolicy.captionInset(controlsVisible: detached == .overPicture,
            dockBottomPadding: 18, deckHeight: 300) == 36)
    }

    @Test func belowPicturePositionRoundTripsWithoutChangingLayoutOrOtherControls() {
        var saved = PlayerControlPreferences.focused
        saved.position = .belowPicture
        saved.seekInterval = 30
        #if os(visionOS)
        #expect(PlayerControlPreferences.Position.availableCases.contains(.belowPicture))
        #expect(PlayerControlPreferences.decode(saved.encoded) == saved)
        #else
        #expect(!PlayerControlPreferences.Position.availableCases.contains(.belowPicture))
        #expect(PlayerControlPreferences.decode(saved.encoded).position == .bottom)
        #endif
        #expect(PlayerControlPreferences.decode(saved.encoded).seekInterval == 30)
        #expect(PlayerControlPreferences.decode(saved.encoded).layout == .compact)
    }

    @Test func unmuteRestoresTheListenersVolumeInsteadOfJumpingToFull() {
        #expect(PlayerVolumePolicy.restoredVolume(lastAudibleVolume: 0.35) == 0.35)
        #expect(PlayerVolumePolicy.restoredVolume(lastAudibleVolume: 2) == 1)
        for volume: Float in [0, -1, .nan, .infinity] {
            #expect(PlayerVolumePolicy.restoredVolume(lastAudibleVolume: volume) == 1)
        }
    }

    @Test func savedMuteKeepsItsAudibleLevelForANewPlayer() {
        let quiet = PlayerOutputPreference.standard.settingVolume(0.35)
        let muted = quiet.togglingMute()
        let restored = PlayerOutputPreference.decode(muted.encoded)
        #expect(restored.isMuted && restored.outputVolume == 0)
        #expect(restored.togglingMute() == quiet)
        #expect(PlayerOutputPreference.decode(quiet.settingVolume(0).encoded).togglingMute().outputVolume == 0.35)
        #expect(PlayerOutputPreference.decode(Data()) == .standard)
        #expect(muted.settingVolume(.nan) == muted)
        #expect(muted.settingVolume(.infinity) == muted)
        #expect(muted.settingVolume(3).outputVolume == 1)
    }

    @Test func languageOnlyNamesAreReadableWithoutDiscardingExplicitTrackDescriptions() {
        let locale = Locale(identifier: "en_US")
        #expect(PlayerTrackNamePolicy.displayName("eng", language: "eng", locale: locale) == "English")
        #expect(PlayerTrackNamePolicy.displayName("FRA", language: "fra", locale: locale) == "French")
        #expect(PlayerTrackNamePolicy.displayName("", language: "fr", locale: locale) == "French")
        #expect(PlayerTrackNamePolicy.displayName("English Commentary 5.1", language: "eng", locale: locale) == "English Commentary 5.1")
        #expect(PlayerTrackNamePolicy.displayName("Signs & Songs", language: "ja", locale: locale) == "Signs & Songs")
        #expect(PlayerTrackNamePolicy.displayName("Track 2", language: nil, locale: locale) == "Track 2")
    }

    @Test func measuredCaptionClearanceAndSpeedMenuLifecycleAreWired() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let deckStart = try #require(source.range(of: "private var transportBar: some View"))
        let deckEnd = try #require(source.range(of: "private var playerTimeline:", range: deckStart.upperBound..<source.endIndex))
        let transport = source[deckStart.upperBound..<deckEnd.lowerBound]
        #expect(transport.contains(".onGeometryChange(for: CGFloat.self) { $0.size.height }"))
        #expect(source.contains("max(pictureInset, sharedCaptionBottomInset)"))
        #expect(source.contains("PlayerBoundMenu(isPresented: $isShowingPlaybackSpeedPopover"))
        #expect(source.contains("isShowingPlaybackOptionsPopover || isShowingPlaybackSpeedPopover"))
        #expect(source.contains(".onChange(of: isShowingPlaybackSpeedPopover)"))
        #expect(source.contains("isShowingPlaybackOptionsPopover = false\n        isShowingPlaybackSpeedPopover = false"))
        #expect(source.contains("setPlayerOutput(PlayerOutputPreference.decode(outputPreferenceData).togglingMute())"))
        #expect(source.contains("engine.volume = PlayerOutputPreference.decode(outputPreferenceData).outputVolume"))
        let deck = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerTransportDeck.swift"), encoding: .utf8)
        #expect(deck.contains(".frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .leading)"))
        // The seek-preview clock and timeline clocks have constrained-width
        // fallbacks. Chapter names and interactive labels must still reflow.
        let previewClock = try #require(deck.range(of: "Text(PlayerScrubPolicy.previewLabel(for: time))"))
        let previewClockEnd = try #require(deck.range(of: "if let chapter {", range: previewClock.upperBound..<deck.endIndex))
        let clockText = try #require(deck.range(of: "private func clockText("))
        let tools = try #require(deck.range(of: "enum PlayerQuickTool", range: clockText.upperBound..<deck.endIndex))
        #expect(deck[previewClock.upperBound..<previewClockEnd.lowerBound].contains(".minimumScaleFactor"))
        #expect(!deck[previewClockEnd.lowerBound..<clockText.lowerBound].contains(".minimumScaleFactor"))
        #expect(deck[clockText.upperBound..<tools.lowerBound].contains(".minimumScaleFactor"))
        #expect(!deck[tools.lowerBound...].contains(".minimumScaleFactor"))
    }

    @Test func windowedCaptionClearanceAndDockVisibilityCommitWithoutInterpolating() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let captionsStart = try #require(source.range(of: "private var compatibilityCaptionOverlay: some View"))
        let nativeStart = try #require(source.range(of: "private var windowedNativeCaptionOverlay: some View",
            range: captionsStart.upperBound..<source.endIndex))
        let captionsEnd = try #require(source.range(of: "\n    #endif",
            range: nativeStart.upperBound..<source.endIndex))
        let captions = source[captionsStart.lowerBound..<captionsEnd.lowerBound]
        let compatibility = source[captionsStart.lowerBound..<nativeStart.lowerBound]
        let native = source[nativeStart.lowerBound..<captionsEnd.lowerBound]
        #expect(compatibility.contains("topInset: sharedCaptionTopInset"))
        #expect(native.contains("topInset: sharedCaptionTopInset"))
        #expect(captions.components(separatedBy: ".animation(nil, value: sharedCaptionTopInset)").count == 3)
        #expect(captions.components(separatedBy: ".animation(nil, value: sharedCaptionBottomInset)").count == 3)
        let topStart = try #require(source.range(of: "private var sharedCaptionTopInset:"))
        let topEnd = try #require(source.range(of: "private var sharedCaptionBottomInset:",
            range: topStart.upperBound..<source.endIndex))
        #expect(source[topStart.upperBound..<topEnd.lowerBound].contains(
            "showsWindowedChrome && showsSharedPlayerChrome && !dockPanelIsOpen ? measuredTopChromeHeight : 0"))
        #expect(source.contains("PlayerChromeLayoutPolicy.captionInset(controlsVisible: showsTransportOverPicture,"))
        #expect(source.contains(".modifier(PlayerDetachedTransportOrnament(engine: engine, showsTransport: transportDockPresentation == .belowPicture,"))
        #expect(source.contains("isWindowCovered: suppressesWindowedPlayerPresentation,"))
        let dockStart = try #require(source.range(of: "private var controlsOverlay: some View"))
        let dockEnd = try #require(source.range(of: "private var topControlsOverlay: some View"))
        let dock = source[dockStart.lowerBound..<dockEnd.lowerBound]
        #expect(dock.contains(".animation(nil, value: showsTransportOverPicture)"))
        #expect(dock.contains(".transition(.identity)"))
        #expect(!dock.contains(".transition(.opacity)"))
    }

    @Test func nativeSubtitleSheetHasACancelRouteWithoutChangingTheSelection() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "private var subtitlePickerSheet: some View"))
        let end = try #require(source.range(of: "private var audioPickerSheet:", range: start.upperBound..<source.endIndex))
        let sheet = source[start.lowerBound..<end.lowerBound]
        let cancellation = try #require(sheet.range(of: "ToolbarItem(placement: .cancellationAction)"))
        let nextItem = try #require(sheet.range(of: "ToolbarItem(placement: .primaryAction)", range: cancellation.upperBound..<sheet.endIndex))
        let cancelAction = sheet[cancellation.lowerBound..<nextItem.lowerBound]
        #expect(cancelAction.contains("Button(action: closeSubtitlePicker)"))
        #expect(cancelAction.contains("Text(\"Done\")"))
        #expect(cancelAction.contains(".accessibilityHint(\"Returns to the video without changing the selected subtitle.\")"))
        #expect(sheet.contains("if isShowingSubtitlePicker"))
        #expect(!sheet.contains("if !usesNativePlayerSurface"))

        let closeStart = try #require(source.range(of: "private func closeSubtitlePicker()"))
        let close = source[closeStart.lowerBound..<start.lowerBound]
        #expect(close.contains("cancelSubtitleCatalogRefresh()"))
        #expect(close.contains("cancelSubtitleDownloadTask()"))
        #expect(close.contains("isShowingSubtitlePicker = false"))
        #expect(!close.contains("selectSubtitlesOff"))
        #expect(!close.contains("selectedSubtitle"))
    }

    @Test func surfaceInputPlaneStaysMountedAndYieldsToNativeExperiences() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "private struct PlayerSurfaceTapGestures: ViewModifier"))
        let end = try #require(source.range(of: "private struct PlayerSurfaceFeedbackOverlay", range: start.upperBound..<source.endIndex))
        let gestures = source[start.lowerBound..<end.lowerBound]
        #expect(gestures.contains(".overlay {"))
        #expect(gestures.contains(".contentShape(Rectangle())"))
        #expect(gestures.contains(".allowsHitTesting(isEnabled)"))
        #expect(!gestures.contains("if isEnabled"))
        #expect(gestures.components(separatedBy: "including: isEnabled ? .all : .subviews").count == 3)
        #expect(source.contains("isTransitioning: nativeApplePlayer.isTransitioning"))
        #expect(source.contains("&& !(usesNativePlayerSurface && isShowingAutoPlayNextPrompt)"))
    }

    @Test func systemTheaterOnlyLeavesAnAppOwnedSpace() {
        #expect(PlayerAppleTheaterPolicy.leavesAppSpaceBeforeSystemTheater(isAppSpaceOpen: true))
        #expect(!PlayerAppleTheaterPolicy.leavesAppSpaceBeforeSystemTheater(isAppSpaceOpen: false))
    }

    @Test func alternateSourceUsesReleaseMetadataNotAnOpaqueDeliveryExtension() {
        let current = stream("movie.hevc.mkv", codec: .h265)
        let wrongContainer = stream("other.hevc.mkv", codec: .h265, url: "https://8.8.8.8/wrong.mp4")
        let compatible = stream("movie.h264.mp4", codec: .h264, url: "https://8.8.8.8/opaque")
        let alternate = PlayerAppleTheaterPolicy.nativeAlternative(to: current, in: [current, wrongContainer, compatible])
        #expect(alternate?.id == compatible.id)
        #expect(alternate?.streamURL == compatible.streamURL)
    }

    @Test func unknownOrUnsupportedSourcesAreNotAdvertisedAsTheaterReady() {
        let current = stream("movie.hevc.mkv", codec: .h265)
        let options = [stream("unknown.mp4", codec: .unknown), stream("movie.av1.mp4", codec: .av1),
                       stream("movie.webm", codec: .h265), stream("movie.avi", codec: .xvid)]
        #expect(PlayerAppleTheaterPolicy.nativeAlternative(to: current, in: options) == nil)
    }

    @Test func nativeH265AndHLSAlternativesKeepTheOriginalBytes() {
        let current = stream("movie.hevc.mkv", codec: .h265)
        for name in ["movie.hevc.mp4", "movie.hevc.mov", "movie.m3u8"] {
            let candidate = stream(name, codec: .h265)
            #expect(PlayerAppleTheaterPolicy.nativeAlternative(to: current, in: [candidate])?.id == candidate.id)
            #expect(DirectPlayPolicy.isDirectPlay(candidate))
        }
    }

    @Test func silentPrerollReplayDoesNotChangeNormalPlaybackOrAnUnreadySource() {
        func replay(requests: Bool = false, paused: Bool = true, ready: Bool = true, decoded: Bool = false) -> Bool {
            PlayerAppleTheaterPolicy.shouldRestartSilentPreroll(requestsPlayback: requests,
                transportPaused: paused, itemReady: ready, decodedStartup: decoded)
        }
        #expect(replay())
        #expect(!replay(requests: true) && !replay(paused: false) && !replay(ready: false) && !replay(decoded: true))
    }

    @Test func handoffPreservesPauseIntentAndRejectsInvalidResumeTimes() {
        let paused = PlayerAppleTheaterHandoff(streamID: "next", resumeTarget: 52.25, requestsPlayback: false)
        #expect(paused.resumeTarget == 52.25)
        #expect(!paused.requestsPlayback)
        for target: TimeInterval in [-1, .nan, .infinity] {
            #expect(PlayerAppleTheaterHandoff(streamID: "next", resumeTarget: target, requestsPlayback: true).resumeTarget == 0)
        }
    }

    @Test func toolsRowsHandOffAudioViewingAndSheetsThroughTheLiveDispatcher() {
        typealias Tool = PlayerToolsMenuPlan.Tool
        #expect(Tool.audio.quickTool == .audio)
        #expect(Tool.viewing.quickTool == .viewing)
        #expect(Tool.episodes.quickTool == .episodes)
        #expect(Tool.customize.quickTool == .customize)
        #expect(Tool.surroundings.quickTool == .surroundings)
        // Pages open in place; transport and picture actions act directly.
        for tool in [Tool.versions, .picture, .chapters, .settings, .information, .jump, .zoom, .volume] {
            #expect(tool.quickTool == nil)
        }
        // Audio stays reachable whatever the dock shows; Viewing whenever it's offered.
        #expect(PlayerToolsMenuPlan(available: []).tools.contains(.audio))
        #expect(PlayerToolsMenuPlan(available: [.viewing]).tools.contains(.viewing))
    }

    @Test func appleTheaterHandoffKeepsVolumeAndPausedPosition() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        #expect(source.contains("avPlayer?.volume = keepNativePrerollSilent ? 0 : volume"))
        #expect(source.contains("playbackSession?.volume = volume"))
        #expect(source.contains("pendingAppleTheaterHandoff == theaterHandoff"))
        let handoffStart = try #require(source.range(of: "private func completeAppleTheaterHandoff("))
        let handoffEnd = try #require(source.range(of: "private func clearEnvironmentSelection()", range: handoffStart.upperBound..<source.endIndex))
        let handoff = String(source[handoffStart.lowerBound..<handoffEnd.lowerBound])
        let wait = try #require(handoff.range(of: "await PlayerAppleTheaterStartupWaiter.waitUntilReady"))
        let pause = try #require(handoff.range(of: "pausePlaybackFromUser()"))
        #expect(wait.lowerBound < pause.lowerBound)
        #expect(handoff.contains("AVPlayerSeekRequest(player: player, to: handoff.resumeTarget, refreshesPausedRendering: true)"))
        #expect(source.contains("if warmsUpPausedTheater || isPausedSeekRecovery { player.automaticallyWaitsToMinimizeStalling = false }"))
        #expect(handoff.contains("AVPlayerEngine.shouldMinimizeStalls("))
        #expect(handoff.contains("remuxMatroska: player.currentItem is NativeMediaVODPlayerItem"))

        let restored = try #require(handoff.range(of: "ready = await request.wait() == .completed"))
        let presentation = try #require(handoff.range(of: "await openAppleEnvironmentFromSystemPicker()"))
        let acceptance = handoff[restored.upperBound..<presentation.lowerBound]
        #expect(acceptance.contains("guard ready"))
        #expect(acceptance.contains("pendingAppleTheaterHandoff == handoff"))
        #expect(acceptance.contains("player.pause()"))
        #expect(acceptance.contains("refreshCaptionsAfterRenderingReset(for: item)"))
    }

    @Test func finishedPlaybackHidesEveryAppCaptionLayerWithoutClearingItsTrack() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "private var playerCore: some View"))
        let end = try #require(source.range(of: "startupStateOverlay", range: start.upperBound..<source.endIndex))
        let layers = source[start.lowerBound..<end.lowerBound]
        #expect(layers.contains("compatibilityCaptionOverlay"))
        #expect(layers.contains("windowedNativeCaptionOverlay"))
        let compatibilityStart = try #require(source.range(of: "private var compatibilityCaptionOverlay: some View"))
        let nativeStart = try #require(source.range(of: "private var windowedNativeCaptionOverlay: some View"))
        let captionsEnd = try #require(source.range(of: "\n    #endif",
            range: nativeStart.upperBound..<source.endIndex))
        let captions = source[compatibilityStart.lowerBound..<nativeStart.lowerBound]
        #expect(captions.contains("if !engine.hasPlaybackEnded, playbackState != .failed {"))
        #expect(captions.contains("SessionSubtitleOverlay("))
        let nativeCaptions = source[nativeStart.lowerBound..<captionsEnd.lowerBound]
        #expect(nativeCaptions.contains("if usesNativePlayerSurface, let avPlayer, nativeApplePlayer.showsEmbeddedCaptions, !engine.hasPlaybackEnded {"))
        for layer in [layers, captions, nativeCaptions] {
            #expect(!layer.contains("engine.isPlaying"))
            #expect(!layer.contains("selectSubtitle"))
            #expect(!layer.contains("refreshCurrentCaption"))
        }
        for path in ["Cinema/CinemaImmersiveContent.swift", "HDRISkyboxEnvironment.swift", "CustomEnvironmentView.swift"] {
            let immersive = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Immersive/" + path), encoding: .utf8)
            #expect(immersive.contains("ImmersiveScreenCaptions("))
        }
        let ribbon = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Immersive/ImmersiveSubtitleRenderer.swift"), encoding: .utf8)
        #expect(ribbon.contains("hasPlaybackEnded: engine.hasPlaybackEnded"))
        let native = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/NativeApplePlayerPresentation.swift"), encoding: .utf8)
        let overlay = try #require(native.range(of: "struct NativeAppleSubtitleOverlay"))
        let condition = try #require(native.range(of: "if presentation.isPresented,", range: overlay.upperBound..<native.endIndex))
        let rendering = try #require(native.range(of: "NativeWindowCaptionLayer.dialogueText", range: condition.upperBound..<native.endIndex))
        let visibility = native[condition.lowerBound..<rendering.lowerBound]
        #expect(visibility.contains("!presentation.routesLoadedTextNatively"))
        #expect(visibility.contains("let text = engine.currentSubtitleText, engine.subtitlesEnabled, !engine.hasPlaybackEnded {"))
    }

    @Test func sourceClockCollapseQAIsBoundedAndUsesTheProductionDismissPath() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "private func runQASourceClockCollapseIfRequested"))
        let guardStart = try #require(source.range(of: "#if DEBUG && targetEnvironment(simulator) && os(visionOS)",
            options: .backwards, range: source.startIndex..<start.lowerBound))
        #expect(!source[guardStart.upperBound..<start.lowerBound].contains("#endif"))
        let end = try #require(source.range(of: "#endif", range: start.upperBound..<source.endIndex))
        let helper = source[start.lowerBound..<end.lowerBound]
        for guardText in ["FunctionalSimulatorQA.isEnabled", "target.isFinite", "(0...86_400).contains(target)",
                          "0..<2_400", "!Task.isCancelled", "acceptsPlayerLifecycleCallbacks",
                          "currentStream.id == sourceID", "activePreparePlaybackID == preparationID",
                          "avPlayer !== observedPlayer", "player.currentTime().seconds >= target",
                          "await nativeApplePlayer.dismiss()"] {
            #expect(helper.contains(guardText))
        }
        #expect(!helper.contains("seek("))
    }

    private func stream(_ name: String, codec: VideoCodec, url: String = "https://8.8.8.8/media") -> StreamInfo {
        StreamInfo(streamURL: URL(string: url)!, quality: .hd1080p, codec: codec, audio: .aac,
                   source: .webDL, hdr: .sdr, fileName: name, sizeBytes: nil, debridService: "fixture")
    }
}

@Suite("Apple Theater waits for a native decoded startup")
@MainActor
struct PlayerAppleTheaterStartupWaiterTests {
    @Test func alreadyStartedDoesNotSleep() async {
        var sleeps = 0
        #expect(await PlayerAppleTheaterStartupWaiter.waitUntilReady(isCurrent: { true }, isReady: { true }, sleep: { sleeps += 1 }))
        #expect(sleeps == 0)
    }

    @Test func initialReadinessDoesNotPretendTheFirstFrameHasPlayed() async {
        var sleeps = 0
        let ready = await PlayerAppleTheaterStartupWaiter.waitUntilReady(isCurrent: { true }, isReady: { sleeps == 3 }, sleep: { sleeps += 1 })
        #expect(ready)
        #expect(sleeps == 3)
    }

    @Test func changedSourceCannotFinishAnOldTheaterRequest() async {
        var sleeps = 0
        let ready = await PlayerAppleTheaterStartupWaiter.waitUntilReady(isCurrent: { sleeps == 0 }, isReady: { false }, sleep: { sleeps += 1 })
        #expect(!ready)
        #expect(sleeps == 1)
    }

    @Test func timeoutAndCancellationNeverClaimReadiness() async {
        var sleeps = 0
        #expect(await !PlayerAppleTheaterStartupWaiter.waitUntilReady(maximumPollCount: 2, isCurrent: { true }, isReady: { false }, sleep: { sleeps += 1 }))
        #expect(sleeps == 2)
        #expect(await !PlayerAppleTheaterStartupWaiter.waitUntilReady(isCurrent: { true }, isReady: { false }, sleep: { throw CancellationError() }))
    }
}

@Suite("Cancellable native expansion readiness")
struct PlayerAppleTheaterExpansionReadinessTests {
    @Test func preparationIsNotMisreportedAsCompatibilityPlayback() {
        #expect(readiness(engine: nil, preparing: true) == .waitingForPlayer)
        #expect(readiness(engine: .avPlayer, preparing: true, native: true) == .waitingForPlayer)
        #expect(readiness(engine: .avPlayer, native: true, decoded: true) == .waitingForPlayer)
        #expect(readiness(engine: .avPlayer, native: true, decoded: true, mounted: true) == .waitingForWindow)
        #expect(readiness(engine: .avPlayer, native: true, decoded: true, mounted: true, window: true) == .ready)
        #expect(readiness(engine: .ksPlayer, preparing: true, native: true, decoded: true, mounted: true, window: true) == .compatibility)
        #expect(readiness(engine: nil) == .unavailable)
        #expect(readiness(engine: .avPlayer, preparing: true, native: true, stereo: true) == .customStereo)
        #expect(readiness(engine: .avPlayer, preparing: true, native: true, failed: true) == .unavailable)
    }

    @Test func readyRequiresEveryActualNativePrerequisite() {
        for engine: PlayerEngineKind? in [nil, .avPlayer, .ksPlayer] {
            for missing in 0..<6 {
                let result = readiness(engine: engine, native: missing != 0, decoded: missing != 1,
                    mounted: missing != 2, window: missing != 3, stereo: missing == 4, failed: missing == 5)
                #expect(result != .ready)
            }
        }
        #expect(PlayerAppleTheaterPolicy.ExpansionReadiness.waitingForPlayer.isWaiting)
        #expect(PlayerAppleTheaterPolicy.ExpansionReadiness.waitingForWindow.isWaiting)
        #expect(!PlayerAppleTheaterPolicy.ExpansionReadiness.compatibility.isWaiting)
        #expect(PlayerAppleTheaterPolicy.ExpansionReadiness.waitingForWindow.message != PlayerAppleTheaterPolicy.compatibilityExplanation)
    }

    @Test func primaryButtonExpandsNativeOrShowsOptionsWithoutPromisingATransition() {
        typealias Policy = PlayerAppleTheaterPolicy
        func control(_ readiness: Policy.ExpansionReadiness, admits: Bool = false,
                     pending: Bool = false, transitioning: Bool = false) -> Policy.PrimaryControl {
            Policy.primaryControl(readiness: readiness, canQueueNative: admits,
                                  pending: pending, transitioning: transitioning)
        }
        #expect(control(.ready) == .expand)
        #expect(control(.waitingForWindow) == .expand)
        #expect(control(.waitingForPlayer, admits: true) == .expand)
        #expect(control(.waitingForPlayer) == .viewingOptions)
        #expect(control(.compatibility, admits: true) == .viewingOptions)
        #expect(control(.customStereo) == .viewingOptions)
        #expect(control(.unavailable) == .unavailable)
        #expect(control(.ready, transitioning: true) == .unavailable)
        #expect(control(.ready, pending: true, transitioning: true) == .cancelExpansion)
        #expect(Policy.PrimaryControl.viewingOptions.symbol == Policy.PrimaryControl.expand.symbol)
        #expect(Policy.PrimaryControl.viewingOptions.title == "Expand view options")
        #expect(Policy.PrimaryControl.viewingOptions.accessibilityHint.contains("without changing playback"))
    }

    @Test func queuedIntentRequiresItsSourceGenerationLifecycleAndCurrentRequest() {
        let original = UUID(), replacement = UUID()
        for current: UUID? in [original, nil] {
            #expect(PlayerAppleTheaterPolicy.acceptsPendingExpansion(requestIsCurrent: true, acceptsLifecycle: true,
                requestedStreamID: "a", currentStreamID: "a", requestedPreparationID: original, activePreparationID: current))
        }
        for variant in 0..<4 {
            #expect(!PlayerAppleTheaterPolicy.acceptsPendingExpansion(requestIsCurrent: variant != 0, acceptsLifecycle: variant != 1,
                requestedStreamID: "a", currentStreamID: variant == 2 ? "b" : "a", requestedPreparationID: original,
                activePreparationID: variant == 3 ? replacement : nil))
        }
        #expect(!PlayerAppleTheaterPolicy.acceptsPendingExpansion(requestIsCurrent: true, acceptsLifecycle: true,
            requestedStreamID: "a", currentStreamID: "a", requestedPreparationID: nil, activePreparationID: replacement))
    }

    @Test func productionWiringCancelsBeforeNewPreparationAndNeverRestartsForExpand() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let player = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let start = try #require(player.range(of: "private func startPlaybackPreparation("))
        let finish = try #require(player.range(of: "let preparationID = UUID()", range: start.upperBound..<player.endIndex))
        #expect(player[start.lowerBound..<finish.lowerBound].contains("cancelPendingNativeExpansionIfNeeded()"))
        #expect(player.contains("guard !disablesAutomaticTasks, !hasStartedPlaybackPreparation else { return }"))
        #expect(player.contains("PlayerAppleTheaterPolicy.acceptsPendingExpansion("))
        #expect(player.contains("isCurrent: isCurrent, isReady: { !nativeExpansionReadiness.isWaiting }"))
        #expect(player.contains("guard await waitForNativeExpansionIfNeeded(automaticRequestID: automaticRequestID,"))
        let wait = try #require(player.range(of: "private func waitForNativeExpansionIfNeeded("))
        let present = try #require(player.range(of: "private func openAppleEnvironmentFromSystemPicker(", range: wait.upperBound..<player.endIndex))
        let body = player[wait.lowerBound..<present.lowerBound]
        #expect(!body.contains("startPlaybackPreparation("))
        #expect(!body.contains("AVPlayer(url:"))
        #expect(body.contains("#if DEBUG && targetEnvironment(simulator)"))
        #expect(body.contains("if FunctionalSimulatorQA.isEnabled,"))
        #expect(body.contains("VPSTUDIO_QA_PENDING_EXPANSION_SOURCE_CHANGE"))
        #expect(body.contains("guard isCurrent(), !Task.isCancelled else { return }"))
    }

    @Test func pendingFeedbackIsCancellableAndDoesNotClipOrLoseContrastOnBrightMovies() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let player = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let start = try #require(player.range(of: "private var transientPlayerMessageOverlay:"))
        let finish = try #require(player.range(of: "// MARK: - Controls Overlay", range: start.upperBound..<player.endIndex))
        let feedback = player[start.lowerBound..<finish.lowerBound]
        let banner = try String(contentsOf: root.appendingPathComponent(
            "VPStudio/Views/Windows/Player/PlayerTransientFeedbackBanner.swift"), encoding: .utf8)
        #expect(feedback.contains("pendingViewingExpansion?.cancelRequestID"))
        #expect(feedback.contains("cancelViewingExpansion(id)"))
        #expect(banner.contains("player.expansion.cancel"))
        #expect(banner.contains(".fixedSize(horizontal: false, vertical: true)"))
        #expect(banner.contains(".background(.black.opacity(0.82)"))
        #expect(!banner.contains(".lineLimit(2)"))
        #expect(player.contains("PlayerAppleTheaterPolicy.primaryControl("))
        #expect(player.contains("if showsWindowedChrome && !isTransportDockVisible,\n               activePreparePlaybackID != nil || pendingNativeExpansionRequestID != nil {\n                if openingIdentity != nil {"))
        #expect(player.components(separatedBy: "AnyView(playerExpandControl)").count == 3)
        #expect(player.contains("private var playerExpandControl: some View"))
        #expect(player.contains("cancelViewingExpansion(renderedCancelID)"))
        let dock = try #require(player.range(of: "private func expandPlaybackView()"))
        let dockEnd = try #require(player.range(of: "private var showsViewingTool:", range: dock.upperBound..<player.endIndex))
        let dockActions = player[dock.lowerBound..<dockEnd.lowerBound]
        #expect(dockActions.contains("case .viewingOptions:\n            requestEnvironmentPicker()"))
        #expect(!dockActions.contains("applySavedAVPlayerMode"))
        #expect(!dockActions.contains("startPlaybackPreparation"))
        #expect(PlayerAppleTheaterPolicy.compatibilityExplanation.count < 140)
        #expect(!PlayerAppleTheaterPolicy.compatibilityExplanation.contains("Playback Settings"))
    }

    private func readiness(engine: PlayerEngineKind?, preparing: Bool = false, native: Bool = false,
                           decoded: Bool = false, mounted: Bool = false, window: Bool = false,
                           stereo: Bool = false, failed: Bool = false) -> PlayerAppleTheaterPolicy.ExpansionReadiness {
        PlayerAppleTheaterPolicy.expansionReadiness(activeEngine: engine, isPreparing: preparing,
            hasNativePlayer: native, hasDecodedStartup: decoded, hasMountedPlayer: mounted,
            hasWindow: window, requiresCustomStereo: stereo, hasFailed: failed)
    }
}
