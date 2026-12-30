import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

@MainActor
@Suite("Picture-first player customization", .serialized)
struct PlayerDockPresetExperienceTests {
    @Test func aLayoutChangeNeverResetsMyInteractionOrShortcutChoices() throws {
        var old = custom()
        old.position = .raised
        let change = try #require(PlayerControlPresetChange(current: old, preset: .focused))
        let saved = PlayerControlPreferences.decode(change.applied.encoded)
        #expect(saved.layout == .compact && saved.position == .bottom)
        #expect(PlayerControlPreset.matching(saved) == .focused)
        var inverse = saved
        inverse.layout = old.layout
        inverse.position = old.position
        #expect(inverse == old)
        #expect(change.undo(ifCurrent: saved) == old)
        var newer = saved
        newer.seekInterval = 15
        #expect(change.undo(ifCurrent: newer) == nil)
    }

    #if os(visionOS)
    @Test func windowTitleOpensTheDeviceGuideWithoutChangingPlayback() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let app = AppState(database: database, secretStore: TestSecretStore(), testHooks: .init())
        let stream = StreamInfo(streamURL: URL(fileURLWithPath: "/not-opened.mp4"), quality: .hd1080p,
            codec: .h264, audio: .unknown, source: .webDL, hdr: .sdr, fileName: "Harbor.S02E04.mp4",
            sizeBytes: nil, debridService: "local")
        var request = PlayerSessionRequest(stream: stream, availableStreams: [stream],
            mediaTitle: "Harbor", mediaId: "series", episodeId: "harbor-s02e04")
        request.playbackScope = .downloadsOnly
        app.activePlayerSession = request
        let engine = VPPlayerEngine()
        engine.duration = 750
        engine.currentTime = 123
        let domain = "guide-ownership-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        var controls = PlayerControlPreferences.standard
        controls.position = .bottom
        controls.prefersTitleInDock = false
        controls.dockShortcut = .off
        defaults.set(controls.encoded, forKey: PlayerControlPreferences.storageKey)
        let cinema = CinemaSettings(loadPersisted: false, defaults: defaults)
        let player = PlayerView(stream: stream, availableStreams: [stream], mediaTitle: request.mediaTitle,
            mediaId: request.mediaId, episodeId: request.episodeId, sessionID: request.id, sessionRequest: request,
            initialPlaybackState: .playing, initialActiveEngine: .ksPlayer, initialIsPlayerSurfaceReadyForDisplay: true,
            disablesAutomaticTasks: true, prepareAVPlayerSessionOverride: { _ in
                Issue.record("Opening the guide must not prepare another player")
                throw CancellationError()
            })
            .environment(app).environment(engine).environment(cinema)
            .defaultAppStorage(defaults).environment(\.artworkDemandSuspended, true)
            .environment(\.dynamicTypeSize, .large).frame(width: 1100, height: 680)
        let host = SwiftUIViewDiagnosticHost.LiveHost(player, width: 1100, height: 680)
        defer { host.close() }
        func guideButton() -> NSObject? {
            let main = SwiftUIViewDiagnosticHost.elements(host.rootView)
            guard let close = main.first(where: {
                $0.accessibilityLabel == "Close player" && !$0.accessibilityFrame.isEmpty
            }) else { return nil }
            guard let button = main.first(where: {
                $0.accessibilityLabel == "Browse Episodes" && !$0.accessibilityFrame.isEmpty
                    && $0.accessibilityTraits.contains(.button) && !$0.accessibilityTraits.contains(.notEnabled)
            }), let tools = main.first(where: {
                $0.accessibilityLabel == "Player Tools" && !$0.accessibilityFrame.isEmpty
            }) else { return nil }
            let guide = button.accessibilityFrame.midY
            let dock = tools.accessibilityFrame.midY
            let top = close.accessibilityFrame.midY
            guard dock > top, guide < (dock + top) / 2 else { return nil }
            return button
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { guideButton() != nil })
        let button = try #require(guideButton())
        let beforeTime = engine.currentTime
        let beforeIntent = engine.isPlaybackRequested
        try #require(beforeTime == 123 && beforeIntent)
        try #require(button.accessibilityActivate())
        let opened = await SwiftUIViewDiagnosticHost.waitUntil {
            let text = host.presentedText()
            return text.contains("Done") && text.contains { $0.contains("No saved episodes ready") }
        }
        try #require(opened)
        #expect(app.activePlayerSession?.id == request.id && app.activePlayerSession?.episodeId == request.episodeId)
        #expect(engine.currentTime == beforeTime)
        #expect(engine.isPlaybackRequested == beforeIntent)
    }

    @Test func aSinglePresetPutsTheDockBelowThePictureAndRoundTrips() throws {
        let preset = try #require(PlayerControlPreset.allCases.first { $0.rawValue == "pictureFirst" })
        let original = custom()
        let change = try #require(PlayerControlPresetChange(current: original, preset: preset))
        let persisted = PlayerControlPreferences.decode(change.applied.encoded)
        #expect(persisted.position == .belowPicture)
        #expect(persisted.prefersTitleInDock)
        #expect(PlayerChromeLayoutPolicy.dockPresentation(position: persisted.position, showsDock: true) == .belowPicture)
        #expect(PlayerChromeLayoutPolicy.dockPresentation(position: persisted.position, showsDock: true,
            isSwitchingToSystemPlayer: true) == .hidden)
        #expect(persisted.seekInterval == 30 && persisted.autoHideDelay == nil)
        #expect(PlayerControlPreset.matching(persisted) == preset)
        #expect(change.undo(ifCurrent: persisted) == original)
        try render(persisted, width: 630, size: .large, name: "picture-first")
        try render(persisted, width: 466, size: .accessibility5, name: "picture-first-largest")
    }

    @Test func titleFollowsOnlyTheActualDetachedDockAndKeepsTheScrubLayout() {
        #expect(PlayerChromeLayoutPolicy.titleUsesDetachedDock(preferred: true, dock: .belowPicture))
        #expect(!PlayerChromeLayoutPolicy.titleUsesDetachedDock(preferred: false, dock: .belowPicture))
        #expect(!PlayerChromeLayoutPolicy.titleUsesDetachedDock(preferred: true, dock: .overPicture))
        #expect(!PlayerChromeLayoutPolicy.titleUsesDetachedDock(preferred: true, dock: .hidden))
        #expect(!PlayerChromeLayoutPolicy.titleUsesDetachedDock(preferred: true, dock: .belowPicture, heldForScrub: false))
        #expect(PlayerChromeLayoutPolicy.titleUsesDetachedDock(preferred: false, dock: .belowPicture, heldForScrub: true))
        #expect(!PlayerChromeLayoutPolicy.titleUsesDetachedDock(preferred: true, dock: .hidden, heldForScrub: true))
    }

    @Test(arguments: [false, true])
    func theTitleMovesBelowTheSameSizedPictureInTheProductionDock(largest: Bool) throws {
        let title = AnyView(VStack(alignment: .leading, spacing: 3) {
            Text("Harbor House").font(.title2.weight(.semibold))
            Text("S2 · E4 · The Crossing").font(.subheadline.weight(.medium))
        }.foregroundStyle(Color(red: 1, green: 0.8, blue: 0.05)))
        let width: CGFloat = largest ? 450 : 704
        let height: CGFloat = 236
        let contentSize = CGSize(width: width, height: 480)
        var preferences = PlayerControlPreferences.decode(Data())
        preferences.position = .belowPicture
        let previewContext = try #require(PlayerDockPreviewContext(size: contentSize, reservesEpisodeSpace: true,
            hasNextEpisode: true, mediaTitle: "Harbor House", episodeTitle: "S2 · E4 · The Crossing"))
        let arrangement = previewContext.arrangement(for: preferences, usesAccessibilityText: largest)
        for joined in [false, true] {
            let titleInDock = PlayerChromeLayoutPolicy.titleUsesDetachedDock(preferred: joined, dock: .belowPicture)
            let picture = Color(red: 0.14, green: 0.29, blue: 0.34)
                .frame(width: width, height: height)
                .overlay(alignment: .topLeading) {
                    Image(systemName: "chevron.left")
                        .foregroundStyle(.white)
                        .frame(width: 60, height: 60)
                        .background(.black.opacity(0.82), in: Circle())
                        .padding(10)
                }
                .overlay(alignment: .topLeading) {
                    if !titleInDock {
                        PlayerPictureTitlePlate(metadata: title).padding(.leading, 80).padding(.top, 10)
                    }
                }
                .overlay(alignment: .bottom) {
                    Text("Wait for the signal.")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 8))
                        .padding(.bottom, PlayerChromeLayoutPolicy.captionInset(
                            controlsVisible: false, dockBottomPadding: 18, deckHeight: 144))
                }
            let deck = PlayerTransportDeck(plan: arrangement.plan, timeline: AnyView(
                PlayerTimelineStrip(readout: .init(displayTime: 752, duration: 2_280)) {
                    Capsule().fill(.white.opacity(0.4)).frame(height: 5).frame(height: 22)
                }), transport: AnyView(buttons(["gobackward.10", "play.fill", "goforward.10"])),
                toolbar: AnyView(buttons(["captions.bubble", "ellipsis", "arrow.up.left.and.arrow.down.right"])),
                floatsAgainstEnvironment: true, nowPlaying: titleInDock ? title : nil)
                .frame(maxWidth: arrangement.width)
            let content = VStack(spacing: PlayerChromeLayoutPolicy.detachedDockGap) {
                picture
                deck
            }
            .frame(width: width)
            .background(VPColor.abyss)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
            let renderer = ImageRenderer(content: content)
            let image = try #require(renderer.cgImage)
            #expect(image.width == Int(width) && image.height > Int(height))
            #if canImport(UIKit)
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_PICTURE_FIRST_TITLE_OUTPUT"] {
                let bytes = try #require(UIImage(cgImage: image).pngData())
                let suffix = largest ? "largest" : "standard"
                let name = "\(joined ? "title-below" : "title-overlay")-\(suffix).png"
                try bytes.write(to: URL(fileURLWithPath: output).appendingPathComponent(name))
            }
            #endif
        }
    }

    #if !VPSTUDIO_NOW_PLAYING_GUIDE_BASELINE
    @Test func theEpisodeShortcutRechecksTheExactCurrentOfferAndLibrary() throws {
        let session = UUID(), revision = UUID(), restarted = UUID(), serverEpisode = UUID()
        func offer(_ scope: PlaybackSessionScope = .downloadsOnly, sessionID: UUID = session,
                   streamID: String = "copy-a", trackRevision: UUID = revision, episodeID: String? = "s2e4",
                   generation: UInt64 = 1, deviceMediaID: String? = "series-a", serverID: UUID? = nil)
            -> PlayerNowPlayingEpisodeGuideOffer? {
            .init(scope: scope, sessionID: sessionID, streamID: streamID, trackRevision: trackRevision,
                episodeID: episodeID, dataGeneration: generation, deviceMediaID: deviceMediaID, serverEpisodeID: serverID)
        }
        let onDevice = try #require(offer())
        #expect(onDevice.authorizedDestination(current: onDevice, acceptsInput: true) == .device("series-a"))
        #expect(onDevice.authorizedDestination(current: onDevice, acceptsInput: false) == nil)
        for other in [offer(.standard), offer(sessionID: UUID()), offer(streamID: "copy-b"),
                      offer(trackRevision: restarted), offer(episodeID: "s2e5"), offer(generation: 2),
                      offer(deviceMediaID: "series-b"), offer(deviceMediaID: nil), offer(episodeID: nil)] {
            #expect(onDevice.authorizedDestination(current: other, acceptsInput: true) == nil)
        }
        #expect(offer(episodeID: nil) == nil)
        #expect(offer(.serverHistory) == nil)
        let server = try #require(offer(.serverHistory, serverID: serverEpisode))
        #expect(server.authorizedDestination(current: server, acceptsInput: true) == .yawf(serverEpisode))
        #expect(server.authorizedDestination(current: offer(.serverHistory, serverID: UUID()), acceptsInput: true) == nil)
        #expect(server.authorizedDestination(current: onDevice, acceptsInput: true) == nil)
    }

    @Test func bothTitlePlacementsUseTheOwnedGuideInsteadOfStartingPlayback() throws {
        let file = TestSourceTree.url(#filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        let start = try #require(source.range(of: "private func openNowPlayingEpisodeGuide("))
        let end = try #require(source.range(of: "/// Cinema-format badges", range: start.upperBound..<source.endIndex))
        let action = source[start.upperBound..<end.lowerBound]
        #expect(source.contains("PlayerPictureTitlePlate(metadata: AnyView(titleMetadataBlock))"))
        #expect(source.contains("titleUsesDetachedDock ? AnyView(titleMetadataBlock) : nil"))
        #expect(action.contains("offer.authorizedDestination(current: nowPlayingEpisodeGuideOffer"))
        #expect(action.contains("presentEpisodeBrowser()"))
        #expect(action.contains("presentServerNext(context, showsGuideFirst: true)"))
        #expect(!action.contains("playNextEpisodeNow") && !action.contains("startPlayback"))
    }
    #endif

    @Test(arguments: [false, true])
    func nowPlayingGuideFitsOutsideThePictureAndInTheExistingTitlePlate(largest: Bool) throws {
        let width: CGFloat = largest ? 466 : 704
        let pictureHeight: CGFloat = 230
        func metadata(inDock: Bool) -> AnyView {
            AnyView(HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Harbor House").font(.title2.weight(.semibold))
                    Text("S2 · E4 · The Crossing").font(.subheadline.weight(.medium))
                        .foregroundStyle(.white.opacity(0.86))
                }
                .lineLimit(largest ? 2 : 1)
                #if !VPSTUDIO_NOW_PLAYING_GUIDE_BASELINE
                PlayerNowPlayingEpisodeGuideButton(acceptsInput: true, isInDetachedDock: inDock) {
                    Issue.record("Detached render must not navigate.")
                }
                #endif
            }
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(.white))
        }
        let caption = Text("Wait for the signal.")
            .font(.headline)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .foregroundStyle(.white)
            .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 8))
        let settings = PlayerControlPreferences.decode(Data())
        let arrangement = try #require(PlayerDockPreviewContext(size: .init(width: width, height: 500),
            reservesEpisodeSpace: true, hasNextEpisode: false, mediaTitle: "Harbor House", episodeTitle: "S2 · E4 · The Crossing"))
            .arrangement(for: settings, usesAccessibilityText: largest)
        for below in [false, true] {
            let title = metadata(inDock: below)
            let picture = Color(red: 0.14, green: 0.29, blue: 0.34)
                .frame(width: width, height: pictureHeight)
                .overlay(alignment: .topLeading) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "chevron.left")
                            .foregroundStyle(.white)
                            .frame(width: 60, height: 60)
                            .background(.black.opacity(0.82), in: Circle())
                        if !below { PlayerPictureTitlePlate(metadata: title) }
                    }
                    .padding(12)
                }
                .overlay(alignment: .bottom) { caption.padding(.bottom, 28) }
            let deck = PlayerTransportDeck(plan: arrangement.plan, timeline: AnyView(
                PlayerTimelineStrip(readout: .init(displayTime: 752, duration: 2_280)) {
                    Capsule().fill(.white.opacity(0.4)).frame(height: 5).frame(height: 22)
                }), transport: AnyView(buttons(["gobackward.10", "play.fill", "goforward.10"])),
                toolbar: AnyView(buttons(["captions.bubble", "ellipsis", "arrow.up.left.and.arrow.down.right"])),
                floatsAgainstEnvironment: true, nowPlaying: below ? title : nil)
                .frame(maxWidth: arrangement.width)
            let content = VStack(spacing: PlayerChromeLayoutPolicy.detachedDockGap) {
                picture
                deck
            }
            .frame(width: width)
            .background(VPColor.abyss)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
            let image = try #require(ImageRenderer(content: content).cgImage)
            #expect(image.width == Int(width) && image.height > Int(pictureHeight))
            #if canImport(UIKit)
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_NOW_PLAYING_GUIDE_RENDER"] {
                let name = "\(below ? "below" : "overlay")-\(largest ? "largest" : "standard")"
                try #require(UIImage(cgImage: image).pngData()).write(to:
                    URL(fileURLWithPath: output).appendingPathComponent("\(name).png"))
            }
            #endif
        }
    }

    private func buttons(_ names: [String]) -> some View {
        HStack(spacing: 4) {
            ForEach(names, id: \.self) { name in
                Image(systemName: name)
                    .foregroundStyle(.white)
                    .frame(width: 60, height: 60)
            }
        }
    }
    #endif

    @Test func settingsPanelRendersTheSavedLayoutAtStandardAndLargestText() throws {
        try render(.standard, width: 630, size: .large, name: "settings-standard")
        try render(custom(), width: 466, size: .accessibility5, name: "settings-largest")
    }

    private func custom() -> PlayerControlPreferences {
        var value = PlayerControlPreferences.standard
        value.seekInterval = 30
        value.hideAfterSeconds = 0
        value.keyboardMode = .matchSkipButtons
        value.prefersVolumeInDock = false
        value.prefersNextInDock = false
        value.showsSpeedShortcut = false
        value.showsTechnicalInfo = true
        value.showsEnvironmentShortcut = false
        value.showsDimShortcut = true
        return value
    }

    private func render(_ preferences: PlayerControlPreferences, width: CGFloat, size: DynamicTypeSize, name: String) throws {
        let component = PlayerControlLayoutPanel(preferences: preferences,
            canUndo: name.hasPrefix("picture"), onPreset: { _ in }, onUndo: {})
        try Self.saveRender(component, width: width, size: size, name: name)
    }

    static func saveRender(_ component: some View, width: CGFloat, size: DynamicTypeSize, name: String) throws {
        let content = component.padding(12).frame(width: width, alignment: .leading)
            .background(VPColor.abyss)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, size)
        let renderer = ImageRenderer(content: content)
        let picture = try #require(renderer.cgImage)
        #expect(picture.width == Int(width) && picture.height > 300)
        #if canImport(UIKit)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
            let directory = URL(fileURLWithPath: output, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try #require(UIImage(cgImage: picture).pngData()).write(to: directory.appending(path: name + ".png"))
        }
        #endif
    }
}
