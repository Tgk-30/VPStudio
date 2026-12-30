import AVFoundation
import Foundation
import SwiftUI
import Testing
#if os(visionOS)
import UIKit
#endif
@testable import VPStudio

// MARK: - Buffered Percent Tests

@Suite("VPPlayerEngine - Buffered Percent")
struct BufferedPercentTests {

    @Test @MainActor func defaultBufferedPercentIsZero() {
        let engine = VPPlayerEngine()
        #expect(engine.bufferedPercent == 0)
    }

    @Test @MainActor func bufferedPercentAcceptsValidValues() {
        let engine = VPPlayerEngine()
        engine.bufferedPercent = 0.5
        #expect(engine.bufferedPercent == 0.5)
    }

    @Test @MainActor func bufferedPercentCanReachOne() {
        let engine = VPPlayerEngine()
        engine.bufferedPercent = 1.0
        #expect(engine.bufferedPercent == 1.0)
    }

    @Test @MainActor func bufferedPercentPreservesAfterTimeUpdate() {
        let engine = VPPlayerEngine()
        engine.bufferedPercent = 0.7
        engine.currentTime = 100
        engine.duration = 200
        #expect(engine.bufferedPercent == 0.7)
    }
}

// MARK: - Chapter Title in Top Info Bar

@Suite("Chapter browser ownership")
struct PlayerChapterJumpTests {
    private let opening = VPPlayerEngine.ChapterInfo(id: 0, title: "Opening Titles", startTime: 0, endTime: 30.125)
    private let main = VPPlayerEngine.ChapterInfo(id: 1, title: "Weather Watch", startTime: 30.125, endTime: 78)
    private let closing = VPPlayerEngine.ChapterInfo(id: 2, title: "Closing Credits", startTime: 78, endTime: 84)
    private let combinedName = "Fixture.S02E01-E05.mkv"
    private let previous = VPPlayerEngine.ChapterInfo(id: 10, title: "Episode 1", startTime: 0, endTime: 95)
    private let episodeStart = VPPlayerEngine.ChapterInfo(id: 11, title: "Season 2 Episode 4", startTime: 95, endTime: 125)
    private let travel = VPPlayerEngine.ChapterInfo(id: 12, title: "Night Crossing", startTime: 125, endTime: 160)
    private let successor = VPPlayerEngine.ChapterInfo(id: 13, title: "Episode 5", startTime: 160, endTime: 220)

    @Test(arguments: [false, true])
    func combinedChapterPickerCannotSeekOutsideTheActiveEpisode(expanded: Bool) throws {
        let chapters = [previous, episodeStart, travel, successor]
        let revision = UUID()
        let expansion = expanded ? UUID() : nil
        #if VPSTUDIO_CHAPTER_SCOPE_BASELINE
        let context = PlayerChapterJumpContext(sourceRevision: revision, expansionID: expansion)
        #else
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        let scope = PlayerChapterBrowserScope.resolve(episodeID: "opaque-episode-four", coordinate: coordinate,
            fileName: combinedName, chapters: chapters, duration: 220)
        #expect(scope == .episode(id: "opaque-episode-four", coordinate: coordinate, interval: 95..<160))
        #expect(chapters.filter { scope.contains($0.startTime) } == [episodeStart, travel])
        #expect(scope.displayTime(for: episodeStart) == 0)
        #expect(scope.displayTime(for: travel) == 30)
        let context = PlayerChapterJumpContext(sourceRevision: revision, expansionID: expansion, scope: scope)
        // Even on the same combined item, a new opaque episode or a new
        // authored boundary invalidates a button from the old menu.
        for stale in [
            PlayerChapterBrowserScope.episode(id: "other-episode", coordinate: coordinate, interval: 95..<160),
            .episode(id: "opaque-episode-four", coordinate: coordinate, interval: 95..<150)
        ] {
            #expect(context.target(for: travel, current: .init(sourceRevision: revision, expansionID: expansion, scope: stale),
                chapters: chapters, duration: 220) == nil)
        }
        #endif
        #expect(context.target(for: previous, current: context, chapters: chapters, duration: 220) == nil)
        #expect(context.target(for: successor, current: context, chapters: chapters, duration: 220) == nil)
        #expect(context.target(for: travel, current: context, chapters: chapters, duration: 220) == 125)
    }

    #if !VPSTUDIO_CHAPTER_SCOPE_BASELINE
    @Test func incompleteEpisodeEdgesDoNotOfferFileWideChaptersOrDisableAnExactRestart() throws {
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        for chapters in [[episodeStart, travel, successor], [previous, episodeStart, travel],
                         [previous, travel, successor]] {
            let scope = PlayerChapterBrowserScope.resolve(episodeID: "episode-four", coordinate: coordinate,
                fileName: combinedName, chapters: chapters, duration: 220)
            #expect(scope == .unverified(id: "episode-four", coordinate: coordinate))
            let context = PlayerChapterJumpContext(sourceRevision: UUID(), expansionID: UUID(), scope: scope)
            #expect(context.target(for: travel, current: context, chapters: chapters, duration: 220) == nil)
            if chapters == [previous, episodeStart, travel] {
                let provenStart = PlayerEpisodeChapterBounds.resolve(coordinate: coordinate, fileName: combinedName,
                    chapters: chapters, duration: 220)?.chapter
                #expect(context.target(for: episodeStart, current: context, chapters: chapters, duration: 220,
                    verifiedEpisodeStart: provenStart) == 95)
                #expect(context.target(for: travel, current: context, chapters: chapters, duration: 220,
                    verifiedEpisodeStart: provenStart) == nil)
            }
        }
        let ordinary = PlayerChapterBrowserScope.resolve(episodeID: "regular-four", coordinate: coordinate,
            fileName: "Fixture.S02E04.mkv", chapters: [opening, main, closing], duration: 84)
        #expect(ordinary == .wholeFile && ordinary.displayTime(for: main) == 30.125)
    }
    #endif

    @Test func onlyTheSamePresentationAndSourceCanChooseAnAuthoredBoundary() {
        let revision = UUID()
        let expanded = PlayerChapterJumpContext(sourceRevision: revision, expansionID: UUID())
        let windowed = PlayerChapterJumpContext(sourceRevision: revision, expansionID: nil)
        let chapters = [opening, main, closing]
        #expect(expanded.target(for: main, current: expanded, chapters: chapters, duration: 84) == 30.125)
        #expect(windowed.target(for: opening, current: windowed, chapters: chapters, duration: 84) == 0)
        for stale in [windowed, .init(sourceRevision: revision, expansionID: UUID()),
                      .init(sourceRevision: UUID(), expansionID: expanded.expansionID), nil] {
            #expect(expanded.target(for: main, current: stale, chapters: chapters, duration: 84) == nil)
        }
        #expect(expanded.target(for: main, current: expanded, chapters: [opening, closing], duration: 84) == nil)
        let moved = VPPlayerEngine.ChapterInfo(id: main.id, title: main.title, startTime: 31, endTime: 78)
        #expect(expanded.target(for: main, current: expanded, chapters: [opening, moved, closing], duration: 84) == nil)
        for duration in [0, 30.125, .nan, .infinity] {
            #expect(expanded.target(for: main, current: expanded, chapters: chapters, duration: duration) == nil)
        }
    }

    @Test func combinedEpisodeShortcutRejectsMissingAmbiguousOrUnrelatedHeaders() throws {
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        let earlier = VPPlayerEngine.ChapterInfo(id: 0, title: "  Episode 1 ", startTime: 0, endTime: 6.125)
        let target = VPPlayerEngine.ChapterInfo(id: 1, title: "Season 2 Episode 4", startTime: 6.125, endTime: 12)
        let range = "Fixture.S02E01-E04.mkv"
        func shortcut(_ chapters: [VPPlayerEngine.ChapterInfo], file: String = range,
                      duration: TimeInterval = 12) -> PlayerEpisodeChapterShortcut? {
            .resolve(episodeID: "fixture-s02e04", coordinate: coordinate, fileName: file,
                     chapters: chapters, duration: duration)
        }
        #expect(shortcut([earlier, target])?.chapter == target)
        #expect(shortcut([target]) == nil)
        #expect(shortcut([earlier, target], file: "Fixture.S02E01E05.mkv") == nil)
        #expect(shortcut([earlier, target], file: "/Folder.S02E01-E04/Fixture.S02E04.mkv") == nil)
        #expect(shortcut([earlier, target], duration: 6.125) == nil)
        #expect(shortcut([earlier, target], duration: .nan) == nil)
        for label in ["Chapter 4", "Recap: Episode 4", "Episode 4 Recap", "Episode 40", "S03E04", "S02E04E05"] {
            let wrong = VPPlayerEngine.ChapterInfo(id: 2, title: label, startTime: 6.125, endTime: 12)
            #expect(shortcut([earlier, wrong]) == nil)
        }
        let duplicate = VPPlayerEngine.ChapterInfo(id: 3, title: "Episode 4", startTime: 8, endTime: 12)
        #expect(shortcut([earlier, target, duplicate]) == nil)
        let overlap = VPPlayerEngine.ChapterInfo(id: 4, title: "Episode 1", startTime: 0, endTime: 8)
        #expect(shortcut([overlap, target]) == nil)
        let first = try #require(EpisodePlaybackCoordinate(season: 2, episode: 1))
        #expect(PlayerEpisodeChapterShortcut.resolve(episodeID: "fixture-s02e01", coordinate: first, fileName: range,
                                                       chapters: [earlier, target], duration: 12) == nil)
    }

    @Test func exactEpisodeStartUsesRealAuthoredMatroskaTimeAndTheOwnedSeekPath() async throws {
        let fixture = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/NativeMediaCombinedEpisodeChapters.mkv")
        let authored = try await Task.detached {
            let input = try NativeMediaInput(reader: NativeMediaFileReader(url: fixture))
            return try input.authoredChapters(duration: 12)
        }.value
        let chapters = authored.map { VPPlayerEngine.ChapterInfo(
            id: $0.id, title: $0.title, startTime: $0.startTime, endTime: $0.endTime) }
        #expect(chapters.map(\.title) == ["Episode 1", "S02E04"])
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        let shortcut = try #require(PlayerEpisodeChapterShortcut.resolve(episodeID: "fixture-s02e04",
            coordinate: coordinate, fileName: "Fixture.S02E01E04.mkv", chapters: chapters, duration: 12))
        #expect(abs(shortcut.chapter.startTime - 6.125) < 0.000001)
        let revision = UUID()
        let window = PlayerChapterJumpContext(sourceRevision: revision, expansionID: nil)
        let expanded = PlayerChapterJumpContext(sourceRevision: revision, expansionID: UUID())
        #expect(window.target(for: shortcut.chapter, current: window, chapters: chapters, duration: 12)
            == shortcut.chapter.startTime)
        #expect(expanded.target(for: shortcut.chapter, current: expanded, chapters: chapters, duration: 12)
            == shortcut.chapter.startTime)
        #expect(expanded.target(for: shortcut.chapter, current: window, chapters: chapters, duration: 12) == nil)
        #expect(window.target(for: shortcut.chapter, current: .init(sourceRevision: UUID(), expansionID: nil),
                              chapters: chapters, duration: 12) == nil)
    }

    #if os(visionOS)
    // No item, decoder or speaker. The real window receives a clock tick and
    // must send its seek back through AVPlayer, not just repaint the timeline.
    private final class ChapterTransport: AVPlayer, @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [Double] = []
        var targets: [Double] { lock.withLock { requests } }
        override func currentTime() -> CMTime {
            CMTime(seconds: targets.last ?? 8.5, preferredTimescale: 600)
        }
        override func seek(to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime,
                           completionHandler: @escaping @Sendable (Bool) -> Void) {
            lock.withLock { requests.append(time.seconds) }
            completionHandler(true)
        }
    }

    @Test @MainActor func windowToolsRestartTheSelectedEpisodeAtItsAuthoredChapter() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        try await database.setSetting(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.apple.rawValue)
        try await database.setSetting(key: SettingsKeys.subtitleAutoSearch, value: "false")
        let app = AppState(database: database, secretStore: TestSecretStore(), testHooks: .init())
        let engine = VPPlayerEngine()
        let player = ChapterTransport()
        player.isMuted = true
        player.volume = 0
        let file = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/NativeMediaCombinedEpisodeChapters.mp4")
        let stream = StreamInfo(streamURL: file, quality: .hd1080p, codec: .h264, audio: .unknown, source: .webDL,
            hdr: .sdr, fileName: "Fixture.S02E01E04.mp4", sizeBytes: nil, debridService: "local")
        let request = PlayerSessionRequest(stream: stream, availableStreams: [stream], mediaTitle: "Harbor",
            mediaId: "series", episodeId: "fixture-s02e04")
        app.activePlayerSession = request
        // A private store: the argument domain is shared by every UserDefaults in
        // the process, so a value put there leaks into suites running alongside.
        let defaultsName = "chapter-menu.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: defaultsName))
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        defaults.set(PlayerControlPreferences.standard.encoded, forKey: PlayerControlPreferences.storageKey)
        var tick: ((CMTime) -> Void)?
        // This window borrows the browser scene. A standalone player would
        // request dismissal of that very scene on appearance.
        // Removing the host deliberately triggers the player's asynchronous
        // onDisappear close. Only that session may close, and only on teardown.
        let expectedSession = request.id
        var tearingDown = false
        let close: @MainActor @Sendable (UUID) -> Void = { session in
            if !tearingDown || session != expectedSession {
                Issue.record("Unexpected request to close the hosted player")
            }
        }
        let view = PlayerView(stream: stream, availableStreams: [stream], mediaTitle: request.mediaTitle,
            mediaId: request.mediaId, episodeId: request.episodeId, sessionID: request.id, sessionRequest: request,
            prepareAVPlayerSessionOverride: { stream in
                PreparedPlaybackSession(engineKind: .avPlayer, streamURL: stream.streamURL,
                    avPlayer: player, playbackSession: nil, playbackRequest: nil)
            }, waitUntilAVPlayerReadyOverride: { _, update in update(.playing, nil) },
            avTimeObserverHooks: .init(addPeriodicTimeObserver: { _, _, callback in
                tick = callback
                return NSObject()
            }, removeTimeObserver: { _, _ in tick = nil }))
            .environment(app).environment(engine).environment(CinemaSettings(loadPersisted: false))
            .environment(\.closeBrowserHostedPlayback, close)
            .defaultAppStorage(defaults).environment(\.artworkDemandSuspended, true)
            .frame(width: 1_100, height: 680)
        let host = SwiftUIViewDiagnosticHost.LiveHost(view, width: 1_100, height: 680)
        defer {
            tearingDown = true
            host.close()
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { tick != nil },
                     "\(host.accessibleText())")
        engine.duration = 12
        tick?(player.currentTime())
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { engine.currentTime == 8.5 })
        engine.loadChapters([
            .init(id: 0, title: "S02E01", startTime: 0, endTime: 6.125),
            .init(id: 1, title: "S02E04", startTime: 6.125, endTime: 12)
        ])
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { host.activate("Player Tools") },
                     "\(host.accessibleText())")
        func presentationState() -> String {
            guard let window = host.rootView.window else { return "detached view" }
            guard let scene = window.windowScene else { return "detached scene" }
            guard let controller = window.rootViewController else { return "detached controller" }
            let otherPresenters = scene.windows.filter {
                $0 !== window && !$0.isHidden && $0.rootViewController?.presentedViewController != nil
            }.count
            let presented = controller.presentedViewController
            return "foreground=\(scene.activationState == .foregroundActive) key=\(window.isKeyWindow) "
                + "transition=\(controller.transitionCoordinator != nil) competing=\(otherPresenters) "
                + "presented=\(presented != nil) attached=\(presented?.viewIfLoaded?.window != nil) "
                + "dismissing=\(presented?.isBeingDismissed == true)"
        }
        let atActivation = presentationState()
        print("Chapter tools activation: \(atActivation)")
        let label = "Go to Start of Episode 4"
        var sawPresentation = false
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            // Player Tools is a panel in the window now (PlayerDockPopover.swift), not a popover.
            if host.isMenuOpen { sawPresentation = true }
            return host.menuText().contains { $0.hasPrefix(label) }
        }, "Activated: \(atActivation); ever presented=\(sawPresentation); current: \(presentationState()); \(host.menuText())")
        let actions = host.menuText().filter { $0.hasPrefix("Go to Start of Episode") }
        try #require(actions.count == 1, "\(actions)")
        let action = try #require(actions.first)
        #expect(action.hasPrefix(label), "\(action)")
        #expect(player.targets.isEmpty && player.currentItem == nil)
        let activated = host.activateMenu(action)
        try #require(activated, "\(actions)")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { !player.targets.isEmpty })
        #expect(player.targets == [6.125])
        #expect(engine.currentTime == 6.125 && app.activePlayerSession?.episodeId == request.episodeId)
        #expect(!app.isMainWindowSuppressedForPlayer)
        #expect(host.rootView.window?.windowScene != nil)
    }
    #endif

    @Test func episodeStartToolChecksItsActiveEpisodeAndUsesBothExistingChapterGates() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"),
                                encoding: .utf8)
        #expect(source.contains("if let context = chapterJumpContext(expanded: true) {\n            episodeChapterStartButton(context)"))
        #expect(source.contains("guard currentEpisodeChapterShortcut == shortcut else { return }\n                _ = jumpToChapter(shortcut.chapter, context: context, restartsEpisode: true)"))
        #expect(source.contains("guard nativeEpisodeRestart == .verified(chapter) else { return }\n        _ = jumpToChapter(chapter.chapter, context: chapter.context, restartsEpisode: true)"))
    }

    #if os(visionOS)
    @Test @MainActor func rendersCombinedChaptersAtBothTextSizes() throws {
        let directory = ProcessInfo.processInfo.environment["VPSTUDIO_CHAPTER_SCOPE_OUTPUT"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        let engine = VPPlayerEngine()
        let chapters = [previous, episodeStart, travel, successor]
        engine.duration = 220
        engine.currentTime = 131
        engine.loadChapters(chapters)
        #if !VPSTUDIO_CHAPTER_SCOPE_BASELINE
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        #endif
        var actionCount = 0
        for largest in [false, true] {
            for state in ["ready", "unverified", "retired"] {
                #if VPSTUDIO_CHAPTER_SCOPE_BASELINE
                let rows = PlayerChapterBrowserRows(engine: engine) { _ in actionCount += 1 }
                #else
                let scope = PlayerChapterBrowserScope.resolve(episodeID: "episode-four", coordinate: coordinate,
                    fileName: combinedName, chapters: state == "unverified" ? [previous, episodeStart, travel] : chapters,
                    duration: 220)
                let rows = PlayerChapterBrowserRows(engine: engine, scope: scope, isCurrent: state != "retired") {
                    _ in actionCount += 1
                }
                #endif
                let width: CGFloat = largest ? 340 : 440
                let renderer = ImageRenderer(content: VStack(alignment: .leading, spacing: 12) { rows }
                    .padding(24)
                    .frame(width: width, alignment: .leading)
                    .foregroundStyle(Color.white)
                    .background(Color.black)
                    .environment(\.colorScheme, .dark)
                    .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large))
                renderer.scale = 2
                let picture = try #require(renderer.uiImage)
                #expect(picture.size.width == width && picture.size.height > 55)
                if let directory {
                    try #require(picture.pngData()).write(to: directory.appendingPathComponent(
                        "\(state)-\(largest ? "largest" : "standard").png"))
                }
            }
        }
        #expect(actionCount == 0)
    }

    @Test @MainActor func rendersEpisodeStartButtonAtStandardAndLargestText() throws {
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        let target = VPPlayerEngine.ChapterInfo(id: 1, title: "Episode 4", startTime: 6.125, endTime: 12)
        let shortcut = PlayerEpisodeChapterShortcut(episodeID: "fixture-s02e04", coordinate: coordinate, chapter: target)
        let directory = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        var actions = 0
        for largest in [false, true] {
            let view = VStack(alignment: .leading, spacing: VPSpace.normal) {
                Text("Player Tools").font(.headline)
                PlayerEpisodeChapterButton(shortcut: shortcut) { actions += 1 }
            }
            .padding(20)
            .frame(width: largest ? 340 : 440, alignment: .leading)
            .foregroundStyle(.white)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let picture = try #require(renderer.uiImage)
            #expect(picture.size.width == (largest ? 340 : 440) && picture.size.height > 60)
            if let directory {
                try #require(picture.pngData()).write(to: directory.appendingPathComponent(
                    "episode-start-\(largest ? "largest" : "standard").png"))
            }
        }
        #expect(actions == 0)
    }

    @Test(arguments: [false, true]) @MainActor
    func shortChapterBadgesFitThePlayerToolsList(largest: Bool) async throws {
        let engine = VPPlayerEngine()
        engine.duration = 300
        engine.loadChapters([
            .init(id: 0, title: "Intro", startTime: 0, endTime: 45),
            .init(id: 1, title: "Sunrise", startTime: 45, endTime: 120),
            .init(id: 2, title: "Afternoon", startTime: 120, endTime: 300)
        ])
        engine.currentTime = 50
        // A stack omits the list's label style. Exercise the real popover width.
        let rows = List { PlayerChapterBrowserRows(engine: engine) { _ in } }
            .frame(width: 348, height: 800)
            .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        let host = SwiftUIViewDiagnosticHost.LiveHost(rows)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            SwiftUIViewDiagnosticHost.elements(host.rootView).contains {
                $0.accessibilityLabel == "Afternoon" && $0.accessibilityFrame.height > 0
            }
        })
        let elements = SwiftUIViewDiagnosticHost.elements(host.rootView)
        func height(_ title: String) throws -> CGFloat {
            let row = try #require(elements.first { $0.accessibilityLabel == title })
            return row.accessibilityFrame.height
        }
        let plain = try height("Intro")
        #expect(plain >= 44)
        for title in ["Sunrise", "Afternoon"] {
            let badge = try height(title)
            #expect(badge >= 44 && badge <= (largest ? 4 : 2) * plain, "\(title): \(badge), plain row: \(plain)")
        }
    }

    @Test @MainActor func rendersTheActualSharedChapterRowsAtStandardAndLargestText() throws {
        let environment = ProcessInfo.processInfo.environment
        let path = environment["VPSTUDIO_QA_CHAPTER_RENDER_OUTPUT"] ?? environment["VPSTUDIO_CHAPTER_SCOPE_OUTPUT"]
        let engine = VPPlayerEngine()
        engine.duration = closing.endTime
        engine.loadChapters([opening, main, closing])
        let cases: [(String, DynamicTypeSize, TimeInterval, CGFloat)] = [
            ("standard", .large, 18.25, 440), ("largest", .accessibility5, 30.125, 340)
        ]
        for (name, size, time, width) in cases {
            engine.currentTime = time
            var selected: [Int] = []
            let rows = VStack(alignment: .leading, spacing: 18) {
                PlayerChapterBrowserRows(engine: engine, onSelect: { selected.append($0.id) })
            }
            .padding(24)
            .frame(width: width, alignment: .leading)
            .foregroundStyle(Color.white)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, size)
            let host = SwiftUIViewDiagnosticHost.LiveHost(rows)
            defer { host.close() }
            let text = host.accessibleText()
            let current = time < 30.125 ? opening : main
            let next = time < 30.125 ? main : closing
            #expect(text.filter { $0.contains("Current chapter") }.count == 1, "\(text)")
            // The page around the rows is titled Chapters; the rows do not say it again.
            #expect(!text.contains("Chapters"), "\(text)")
            #expect(text.contains { $0.hasPrefix("\(current.title): Current chapter") })
            #expect(text.contains { $0.hasPrefix("\(next.title): Next chapter") })
            #expect(host.activate(next.title))
            #expect(selected == [next.id])
            guard let path else { continue }
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            let renderer = ImageRenderer(content: rows)
            renderer.scale = 2
            let png = try #require(renderer.uiImage?.pngData())
            try png.write(to: directory.appending(path: "\(name).png"))
        }
    }
    #endif
}

@Suite("VPPlayerEngine - Chapter at Current Time")
struct ChapterCurrentTimeTests {

    private static let sampleChapters: [VPPlayerEngine.ChapterInfo] = [
        .init(id: 0, title: "Intro", startTime: 0, endTime: 30),
        .init(id: 1, title: "Main Feature", startTime: 30, endTime: 300),
        .init(id: 2, title: "Credits", startTime: 300, endTime: 360),
    ]

    @Test @MainActor func chapterTitleAtStartShowsIntro() {
        let engine = VPPlayerEngine()
        engine.loadChapters(Self.sampleChapters)
        engine.currentTime = 5
        let chapter = engine.currentChapter(at: engine.currentTime)
        #expect(chapter?.title == "Intro")
    }

    @Test @MainActor func chapterTitleMidwayShowsMainFeature() {
        let engine = VPPlayerEngine()
        engine.loadChapters(Self.sampleChapters)
        engine.currentTime = 150
        let chapter = engine.currentChapter(at: engine.currentTime)
        #expect(chapter?.title == "Main Feature")
    }

    @Test @MainActor func chapterTitleNearEndShowsCredits() {
        let engine = VPPlayerEngine()
        engine.loadChapters(Self.sampleChapters)
        engine.currentTime = 330
        let chapter = engine.currentChapter(at: engine.currentTime)
        #expect(chapter?.title == "Credits")
    }

    @Test @MainActor func noChapterTitleWhenNoChaptersLoaded() {
        let engine = VPPlayerEngine()
        engine.currentTime = 50
        #expect(engine.currentChapter(at: engine.currentTime) == nil)
    }

    @Test @MainActor func chapterBoundaryReturnsNewChapter() {
        let engine = VPPlayerEngine()
        engine.loadChapters(Self.sampleChapters)
        // Exactly at boundary of chapter 1
        let chapter = engine.currentChapter(at: 30)
        #expect(chapter?.title == "Main Feature")
    }
}

// MARK: - Chapter Tick Position Calculation

@Suite("Chapter Tick Position Math")
struct ChapterTickPositionTests {

    @Test func tickPositionIsProportionalToStartTime() {
        let barWidth: Double = 800
        let duration: Double = 1000
        let chapterStart: Double = 250

        let tickX = barWidth * (chapterStart / duration)
        #expect(abs(tickX - 200) < 0.001)
    }

    @Test func tickPositionAtZeroIsZero() {
        let barWidth: Double = 800
        let duration: Double = 1000

        let tickX = barWidth * (0.0 / duration)
        #expect(tickX == 0)
    }

    @Test func tickPositionAtEndMatchesBarWidth() {
        let barWidth: Double = 800
        let duration: Double = 1000

        let tickX = barWidth * (1000.0 / duration)
        #expect(abs(tickX - 800) < 0.001)
    }

    @Test func multipleTicksAreMonotonicallyIncreasing() {
        let barWidth: Double = 600
        let duration: Double = 900
        let starts: [Double] = [0, 60, 300, 600]

        var prevX: Double = -1
        for start in starts {
            let tickX = barWidth * (start / duration)
            #expect(tickX > prevX)
            prevX = tickX
        }
    }
}

// MARK: - Scrub Percent Clamping

@Suite("Scrub Percent Clamping")
struct ScrubPercentClampingTests {

    @Test func normalScrubValueIsClamped() {
        let result = PlayerViewPolicy.scrubberDragPercent(locationX: 400, barWidth: 800)
        #expect(abs(result - 0.5) < 0.001)
    }

    @Test func scrubBeyondRightEdgeClampedToOne() {
        let result = PlayerViewPolicy.scrubberDragPercent(locationX: 900, barWidth: 800)
        #expect(result == 1.0)
    }

    @Test func scrubBeyondLeftEdgeClampedToZero() {
        let result = PlayerViewPolicy.scrubberDragPercent(locationX: -50, barWidth: 800)
        #expect(result == 0.0)
    }

    @Test func zeroBarWidthDoesNotDivideByZero() {
        let result = PlayerViewPolicy.scrubberDragPercent(locationX: 100, barWidth: 0)
        #expect(result == 0)
    }

    @Test func scrubTimeFromPercent() {
        let duration: Double = 7200
        let percent = 0.25
        let scrubTime = PlayerViewPolicy.clampedSeekTarget(percent: percent, duration: duration)
        #expect(abs(scrubTime - 1800) < 0.001)
    }

    @Test func scrubTimeAtBoundaries() {
        let duration: Double = 3600
        #expect(PlayerViewPolicy.clampedSeekTarget(percent: 0, duration: duration) == 0)
        #expect(PlayerViewPolicy.clampedSeekTarget(percent: 1, duration: duration) == 3600)
    }
}

// MARK: - Playback State Overlay Logic

@Suite("Startup Overlay State Logic")
struct StartupOverlayStateTests {

    /// Simulates the overlay decision logic from PlayerView
    private enum OverlayKind: Equatable {
        case failure
        case loadingOverlay
        case inlineRebuffer
        case none
    }

    private func overlayKind(
        playbackState: PlayerPlaybackState,
        hasPlayedOnce: Bool
    ) -> OverlayKind {
        if playbackState == .failed {
            return .failure
        } else if playbackState != .playing && !hasPlayedOnce {
            return .loadingOverlay
        } else if playbackState == .buffering && hasPlayedOnce {
            return .inlineRebuffer
        }
        return .none
    }

    @Test func preparingBeforeFirstPlayShowsLoadingOverlay() {
        #expect(overlayKind(playbackState: .preparing, hasPlayedOnce: false) == .loadingOverlay)
    }

    @Test func bufferingBeforeFirstPlayShowsLoadingOverlay() {
        #expect(overlayKind(playbackState: .buffering, hasPlayedOnce: false) == .loadingOverlay)
    }

    @Test func playingShowsNothing() {
        #expect(overlayKind(playbackState: .playing, hasPlayedOnce: true) == .none)
    }

    @Test func playingFirstTimeShowsNothing() {
        #expect(overlayKind(playbackState: .playing, hasPlayedOnce: false) == .none)
    }

    @Test func rebufferAfterPlayShowsInline() {
        #expect(overlayKind(playbackState: .buffering, hasPlayedOnce: true) == .inlineRebuffer)
    }

    @Test func failureAlwaysShowsFailure() {
        #expect(overlayKind(playbackState: .failed, hasPlayedOnce: false) == .failure)
        #expect(overlayKind(playbackState: .failed, hasPlayedOnce: true) == .failure)
    }

    @Test func preparingAfterPreviousPlayShowsNothing() {
        // After first play, preparing again (stream switch) but hasPlayedOnce is true
        // This shows neither loading nor inline — the preparePlayback resets hasPlayedOnce
        #expect(overlayKind(playbackState: .preparing, hasPlayedOnce: true) == .none)
    }
}

// MARK: - Controls Auto-Hide Guard Logic

@Suite("Controls Auto-Hide Guards")
struct ControlsAutoHideGuardTests {

    private func shouldHideControls(
        playbackState: PlayerPlaybackState,
        isScrubbing: Bool,
        isShowingSubtitlePicker: Bool,
        isShowingAudioPicker: Bool
    ) -> Bool {
        PlayerViewStatePolicy.shouldAutoHideControls(
            playbackState: playbackState, isPlaying: true, isScrubbing: isScrubbing,
            isShowingSubtitlePicker: isShowingSubtitlePicker, isShowingAudioPicker: isShowingAudioPicker,
            isControlsLocked: false, isShowingEnvironmentPicker: false, isShowingCinemaSettings: false)
    }

    @Test func hidesWhenPlayingNormally() {
        #expect(shouldHideControls(
            playbackState: .playing,
            isScrubbing: false,
            isShowingSubtitlePicker: false,
            isShowingAudioPicker: false
        ) == true)
    }

    @Test func doesNotHideDuringScrubbing() {
        #expect(shouldHideControls(
            playbackState: .playing,
            isScrubbing: true,
            isShowingSubtitlePicker: false,
            isShowingAudioPicker: false
        ) == false)
    }

    @Test func doesNotHideWhenSubtitlePickerOpen() {
        #expect(shouldHideControls(
            playbackState: .playing,
            isScrubbing: false,
            isShowingSubtitlePicker: true,
            isShowingAudioPicker: false
        ) == false)
    }

    @Test func doesNotHideWhenAudioPickerOpen() {
        #expect(shouldHideControls(
            playbackState: .playing,
            isScrubbing: false,
            isShowingSubtitlePicker: false,
            isShowingAudioPicker: true
        ) == false)
    }

    @Test func doesNotHideWhenNotPlaying() {
        #expect(shouldHideControls(
            playbackState: .buffering,
            isScrubbing: false,
            isShowingSubtitlePicker: false,
            isShowingAudioPicker: false
        ) == false)
    }

    @Test func doesNotHideWhenPreparing() {
        #expect(shouldHideControls(
            playbackState: .preparing,
            isScrubbing: false,
            isShowingSubtitlePicker: false,
            isShowingAudioPicker: false
        ) == false)
    }

    @Test func doesNotHideWithMultipleBlockers() {
        #expect(shouldHideControls(
            playbackState: .playing,
            isScrubbing: true,
            isShowingSubtitlePicker: true,
            isShowingAudioPicker: true
        ) == false)
    }
}

// MARK: - Engine State for Transport Display

@Suite("VPPlayerEngine - Transport Display State")
struct EngineTransportDisplayTests {

    @Test @MainActor func progressPercentWithBufferedRange() {
        let engine = VPPlayerEngine()
        engine.duration = 100
        engine.currentTime = 25
        engine.bufferedPercent = 0.6

        #expect(abs(engine.progressPercent - 0.25) < 0.001)
        #expect(engine.bufferedPercent == 0.6)
        // Buffered should always be >= progress in practice
        #expect(engine.bufferedPercent >= engine.progressPercent)
    }

    @Test @MainActor func chapterSkipButtonsShouldAppearWhenChaptersLoaded() {
        let engine = VPPlayerEngine()
        #expect(engine.chapters.isEmpty)

        engine.loadChapters([
            .init(id: 0, title: "A", startTime: 0, endTime: 50),
            .init(id: 1, title: "B", startTime: 50, endTime: 100),
        ])
        #expect(!engine.chapters.isEmpty)
    }

    @Test @MainActor func is3DContentDrivesGlassTagVisibility() {
        let engine = VPPlayerEngine()
        #expect(!engine.is3DContent)

        engine.updateStereoMode(from: "Movie.SBS.1080p")
        #expect(engine.is3DContent)
    }

    @Test @MainActor func currentTitlePropertySetAndRead() {
        let engine = VPPlayerEngine()
        #expect(engine.currentTitle == nil)

        engine.currentTitle = "Test Movie"
        #expect(engine.currentTitle == "Test Movie")
    }
}

// MARK: - Transport Environment Control Policy

@Suite("Player Transport Controls - Environment Placement Policy")
struct PlayerTransportControlsPolicyTests {

    @Test func defaultsToLeftNavigationOnly() {
        #expect(PlayerTransportControlsPolicy.showsRightTransportEnvironmentControl() == false)
    }

    @Test func leftNavigationPlacementHidesRightTransportControl() {
        #expect(PlayerTransportControlsPolicy.showsRightTransportEnvironmentControl(
            placement: .leftNavigation
        ) == false)
    }

    @Test func rightTransportPlacementShowsRightTransportControl() {
        #expect(PlayerTransportControlsPolicy.showsRightTransportEnvironmentControl(
            placement: .rightTransportControls
        ) == true)
    }
}

// MARK: - Play/Pause Control Presentation Mapping

@Suite("Player Transport Controls - Play/Pause Presentation")
struct PlayerPlayPauseControlPresentationTests {

    @Test func mapsPlayingToPausePresentation() {
        let presentation = PlayerControlPresentationMapper.playPause(for: .playing)

        #expect(presentation.symbolName == "pause.fill")
        #expect(presentation.label == "Pause")
        #expect(presentation.accessibilityValue == "Playing")
    }

    @Test func mapsPausedToPlayPresentation() {
        let presentation = PlayerControlPresentationMapper.playPause(for: .paused)

        #expect(presentation.symbolName == "play.fill")
        #expect(presentation.label == "Play")
        #expect(presentation.accessibilityValue == "Paused")
    }

    @Test func mapsBufferingToPausePresentationWithBufferingAccessibilityValue() {
        let presentation = PlayerControlPresentationMapper.playPause(for: .buffering)

        #expect(presentation.symbolName == "pause.fill")
        #expect(presentation.label == "Pause")
        #expect(presentation.accessibilityValue == "Buffering")
    }

    @Test func mapsPreparingToPausePresentationWithPreparingAccessibilityValue() {
        let presentation = PlayerControlPresentationMapper.playPause(for: .preparing)

        #expect(presentation.symbolName == "pause.fill")
        #expect(presentation.label == "Pause")
        #expect(presentation.accessibilityValue == "Preparing")
    }

    @Test func mapsFailedToRetryPresentationWithFailedAccessibilityValue() {
        let presentation = PlayerControlPresentationMapper.playPause(for: .failed)

        #expect(presentation.symbolName == "arrow.clockwise")
        #expect(presentation.label == "Retry")
        #expect(presentation.accessibilityValue == "Failed")
    }

    @Test func derivesPlayingStateFromPlaybackStateWhenCurrentlyPlaying() {
        let state = PlayerPlayPauseControlState.from(
            playbackState: .playing,
            isCurrentlyPlaying: true
        )
        let presentation = PlayerControlPresentationMapper.playPause(
            playbackState: .playing,
            isCurrentlyPlaying: true
        )

        #expect(state == .playing)
        #expect(presentation.symbolName == "pause.fill")
        #expect(presentation.label == "Pause")
        #expect(presentation.accessibilityValue == "Playing")
    }

    @Test func derivesPausedStateFromPlaybackStateWhenNotCurrentlyPlaying() {
        let state = PlayerPlayPauseControlState.from(
            playbackState: .playing,
            isCurrentlyPlaying: false
        )
        let presentation = PlayerControlPresentationMapper.playPause(
            playbackState: .playing,
            isCurrentlyPlaying: false
        )

        #expect(state == .paused)
        #expect(presentation.symbolName == "play.fill")
        #expect(presentation.label == "Play")
        #expect(presentation.accessibilityValue == "Paused")
    }

    @Test func preservesNonPlayingPlaybackStatesWhenDerivingControlState() {
        #expect(PlayerPlayPauseControlState.from(
            playbackState: .preparing,
            isCurrentlyPlaying: true
        ) == .preparing)

        #expect(PlayerPlayPauseControlState.from(
            playbackState: .buffering,
            isCurrentlyPlaying: true
        ) == .buffering)

        #expect(PlayerPlayPauseControlState.from(
            playbackState: .failed,
            isCurrentlyPlaying: true
        ) == .failed)
    }
}

// MARK: - Cinematic Chrome Layout Policy

@Suite("Player Cinematic Chrome Policy")
struct PlayerCinematicChromePolicyTests {

    @Test func primaryTransportButtonUsesDesignToken() {
        #expect(PlayerCinematicChromePolicy.primaryTransportButtonSize == 72)
    }

    @Test func controlsDockLayoutTokensStayStable() {
        #expect(PlayerCinematicChromePolicy.controlsDockMaxWidth == 960)
        #expect(PlayerCinematicChromePolicy.quickActionsMaxWidth == 700)
        #expect(PlayerCinematicChromePolicy.transportCardMinWidth == 660)
        #expect(PlayerCinematicChromePolicy.transportCardMaxWidth == 840)
        #expect(PlayerCinematicChromePolicy.controlsDockSpacing == 8)
        #expect(PlayerCinematicChromePolicy.controlsDockHorizontalPadding == 18)
        #expect(PlayerCinematicChromePolicy.controlsDockBottomPadding == 56)
        #expect(PlayerCinematicChromePolicy.transportCardHorizontalPadding == 24)
        #expect(PlayerCinematicChromePolicy.transportCardVerticalPadding == 12)
        #expect(PlayerCinematicChromePolicy.transportControlSpacing == 28)
        #expect(PlayerCinematicChromePolicy.transportControlDividerOpacity == 0.18)
    }

    @Test func transportButtonAndProgressTokensStayStable() {
        #expect(PlayerCinematicChromePolicy.topBarButtonSize == 46)
        #expect(PlayerCinematicChromePolicy.secondaryTransportButtonSize == 46)
        #expect(PlayerCinematicChromePolicy.compactControlMinVisualDiameter == 44)
        #expect(PlayerCinematicChromePolicy.compactControlMaxVisualDiameter == 48)
        #expect(PlayerCinematicChromePolicy.compactControlHitTargetDiameter >= VPSpace.minTapTarget)
        #expect(PlayerCinematicChromePolicy.progressBarIdleHeight == 5)
        #expect(PlayerCinematicChromePolicy.progressBarScrubbingHeight == 9)
        #expect(PlayerCinematicChromePolicy.progressBarIdleKnobSize == 12)
        #expect(PlayerCinematicChromePolicy.progressBarScrubbingKnobSize == 18)
    }
}

// MARK: - Cinematic Visual Policy

@Suite("Player Cinematic Visual Policy")
struct PlayerCinematicVisualPolicyTests {

    @Test func topBarSymbolsUseModernIconSet() {
        #expect(PlayerCinematicVisualPolicy.backSymbolName == "chevron.left")
        #expect(PlayerCinematicVisualPolicy.menuSymbolName == "ellipsis")
    }

    @Test func quickActionSymbolsUseFilledVariants() {
        #expect(PlayerCinematicVisualPolicy.subtitlesSymbolName == "captions.bubble.fill")
        #expect(PlayerCinematicVisualPolicy.audioSymbolName == "speaker.wave.2.fill")
        #expect(PlayerCinematicVisualPolicy.qualitySymbolName == "line.3.horizontal.decrease.circle.fill")
        #expect(PlayerCinematicVisualPolicy.streamListSymbolName == "rectangle.stack.badge.play.fill")
    }

    @Test func chapterSymbolsUseModernCircularVariants() {
        #expect(PlayerCinematicVisualPolicy.previousChapterSymbolName == "backward.end.fill")
        #expect(PlayerCinematicVisualPolicy.nextChapterSymbolName == "forward.end.fill")
    }

    @Test func iconSurfaceOpacityTokensStayWithinAccessibleRange() {
        #expect(PlayerCinematicVisualPolicy.iconSurfaceBorderOpacity > 0.25)
        #expect(PlayerCinematicVisualPolicy.iconSurfaceHighlightOpacity > 0.20)
        #expect(PlayerCinematicVisualPolicy.iconSurfaceShadowOpacity >= 0.40)
    }

    @Test func progressOpacityTokensStayWithinVisibleRange() {
        #expect(PlayerCinematicVisualPolicy.progressTrackOpacity >= 0.18)
        #expect(PlayerCinematicVisualPolicy.progressBufferedOpacity > PlayerCinematicVisualPolicy.progressTrackOpacity)
        #expect(PlayerCinematicVisualPolicy.timeLabelOpacity >= 0.74)
    }

    @Test func scrimTokensStayBalanced() {
        #expect(PlayerCinematicVisualPolicy.topScrimOpacity >= 0.25)
        #expect(PlayerCinematicVisualPolicy.bottomScrimOpacity <= 0.35)
    }
}
