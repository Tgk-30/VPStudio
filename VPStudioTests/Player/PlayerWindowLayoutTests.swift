#if os(visionOS)
import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@MainActor
@Suite("Movie window first layout")
struct PlayerWindowLayoutTests {
    // Normal simulator runners have a much larger stack and may have
    // already resolved the view's metadata. Catch a flattened chain there
    // too, but exercise cold layout separately in a 1 MiB standalone runner.
    @Test func rootModifierChainStaysBounded() {
        #expect(MemoryLayout<PlayerView.Body>.stride <= 4_096)
    }

    @Test(arguments: [true, false])
    func movieWindowLaysOutBeforeAnyMediaIsOpened(browserHosted: Bool) throws {
        let stream = StreamInfo(streamURL: URL(fileURLWithPath: "/nonexistent-vp-movie-fixture.mp4"),
            quality: .hd1080p, codec: .h265, audio: .unknown, source: .webDL, hdr: .hdr10,
            fileName: "Window.mp4", sizeBytes: nil, debridService: "fixture")
        let request = PlayerSessionRequest(stream: stream, availableStreams: [stream],
            mediaTitle: "Window", mediaId: "tt1234567")
        let app = IsolatedAppState.make()
        app.activePlayerSession = request
        let engine = VPPlayerEngine()
        let close: (@MainActor @Sendable (UUID) -> Void)?
        if browserHosted {
            close = { _ in Issue.record("Layout closed the movie window") }
        } else {
            close = nil
        }
        let size = browserHosted ? CGSize(width: 1280, height: 780) : CGSize(width: 1400, height: 788)
        let window = PlayerView(stream: stream, availableStreams: request.availableStreams,
            mediaTitle: request.mediaTitle, mediaId: request.mediaId, sessionID: request.id,
            sessionRequest: request, disablesAutomaticTasks: true)
            .environment(app)
            .environment(engine)
            .environment(CinemaSettings(loadPersisted: false))
            .environment(\.closeBrowserHostedPlayback, close)
            .frame(width: size.width, height: size.height)

        let renderer = ImageRenderer(content: window)
        renderer.scale = 1
        let image = try #require(renderer.uiImage)
        #expect(image.size == size)
        #expect(app.activePlayerSession?.id == request.id)
        #expect(engine.playbackState == .preparing)
        #expect(!engine.isPlaying)
        #expect(engine.currentTime == 0)
    }

    @Test func cinemaHidesTheActualMoviePlateUntilTheRoomCloses() throws {
        let stream = StreamInfo(streamURL: URL(fileURLWithPath: "/no-such-movie.mkv"), quality: .hd1080p,
            codec: .h265, audio: .unknown, source: .webDL, hdr: .hdr10, fileName: "Window.mkv",
            sizeBytes: nil, debridService: "fixture")
        let session = PlayerSessionRequest(stream: stream, availableStreams: [stream],
            mediaTitle: "Harbor Passage", mediaId: "tt1234567")
        let app = IsolatedAppState.make()
        app.activePlayerSession = session
        app.activeEnvironment = .cinemaEnvironment
        let engine = VPPlayerEngine()
        // A private store: the argument domain is shared by every UserDefaults in
        // the process, so a value put there leaks into suites running alongside.
        let defaultsName = "plate.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: defaultsName))
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        defaults.set(PlayerControlPreferences.standard.encoded, forKey: PlayerControlPreferences.storageKey)
        for open in [false, true, false] {
            app.isImmersiveSpaceOpen = open
            let plate = PlayerView(stream: stream, availableStreams: [stream], mediaTitle: session.mediaTitle,
                mediaId: session.mediaId, sessionID: session.id, sessionRequest: session,
                initialPlaybackState: .playing, initialActiveEngine: .ksPlayer,
                initialIsPlayerSurfaceReadyForDisplay: true, disablesAutomaticTasks: true)
                .environment(app)
                .environment(engine)
                .environment(CinemaSettings(loadPersisted: false))
                .defaultAppStorage(defaults)
                .environment(\.artworkDemandSuspended, true)
                .frame(width: 960, height: 540)

            // A hidden AX tree alone would still allow an opaque black plate.
            let bitmap = try #require(ImageRenderer(content: plate).uiImage?.cgImage)
            let rgba = try TestBitmap.rgba(bitmap)
            let transparent = stride(from: 3, to: rgba.count, by: 4).allSatisfy { rgba[$0] == 0 }
            #expect(transparent == open)
            let text = SwiftUIViewDiagnosticHost.accessibleText(plate, width: 960, height: 540)
            #expect(text.contains { $0.contains("Harbor Passage") } == !open, "\(text)")
            #expect(app.activePlayerSession?.id == session.id && !engine.isPlaying)
        }
    }

    @Test func anOpeningBackdropCannotPushTheTitleOrCancelOutsideTheMovieWindow() throws {
        let stream = StreamInfo(streamURL: URL(fileURLWithPath: "/nonexistent-vp-movie-fixture.mp4"),
            quality: .hd1080p, codec: .h265, audio: .unknown, source: .webDL, hdr: .hdr10,
            fileName: "Window.mp4", sizeBytes: nil, debridService: "fixture")
        let request = PlayerSessionRequest(stream: stream, availableStreams: [stream],
            mediaTitle: "Harbor Passage", mediaId: "tt1234567")
        let app = IsolatedAppState.make()
        app.activePlayerSession = request
        let engine = VPPlayerEngine()
        let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_WINDOW_RENDER"]

        for size in [CGSize(width: 640, height: 360), CGSize(width: 640, height: 520), CGSize(width: 1024, height: 440)] {
            let window = PlayerView(stream: stream, availableStreams: request.availableStreams,
                mediaTitle: request.mediaTitle, mediaId: request.mediaId, sessionID: request.id, sessionRequest: request,
                fallbackArtworkAssetName: "genre-art-deep", disablesAutomaticTasks: true)
                .environment(app)
                .environment(engine)
                .environment(CinemaSettings(loadPersisted: false))
                .environment(\.artworkDemandSuspended, true)
                .environment(\.dynamicTypeSize, .large)
            // A fixed outer frame produces the requested PNG dimensions
            // even when SwiftUI actually laid out a larger, clipped stage.
            let measure = ImageRenderer(content: window)
            measure.scale = 1
            measure.proposedSize = ProposedViewSize(size)
            let rendered = try #require(measure.uiImage)
            #expect(rendered.size == size)
            let fitted = ImageRenderer(content: window.frame(width: size.width, height: size.height))
            fitted.scale = 1
            let pixels = try #require(fitted.uiImage)
            if let output {
                let file = "window-\(Int(size.width))x\(Int(size.height)).png"
                try #require(pixels.pngData()).write(to: URL(fileURLWithPath: output).appendingPathComponent(file))
            }
            let bitmap = try #require(pixels.cgImage)
            let close = PlayerStartupFailureOverlayPolicy.closeTarget
            let cancel = CGRect(x: size.width - close - 24, y: size.height - close - 16, width: close, height: close)
            let title = CGRect(x: 24, y: size.height - close - 70, width: 320, height: 52)
            #expect(try brightPixels(in: cancel, of: bitmap) > 12)
            #expect(try brightPixels(in: title, of: bitmap) > 150)
        }
        #expect(app.activePlayerSession?.id == request.id)
        #expect(!engine.isPlaying && engine.currentTime == 0 && engine.playbackState == .preparing)
    }

    @Test(arguments: [false, true])
    func recoveryCardDoesNotCompeteWithTheTitleBackButtonOrWarnings(largest: Bool) throws {
        let stream = StreamInfo(streamURL: URL(fileURLWithPath: "/no-such-movie.mp4"), quality: .hd1080p,
            codec: .h265, audio: .unknown, source: .webDL, hdr: .hdr10, fileName: "Window.mp4",
            sizeBytes: nil, debridService: "fixture")
        let request = PlayerSessionRequest(stream: stream, availableStreams: [stream],
            mediaTitle: "Harbor Passage", mediaId: "tt1234567")
        let app = IsolatedAppState.make()
        app.activePlayerSession = request
        let engine = VPPlayerEngine()
        // A private store: the argument domain is shared by every UserDefaults in
        // the process, so a value put there leaks into suites running alongside.
        let defaultsName = "recovery-layout.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: defaultsName))
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        var preferences = PlayerControlPreset.balanced.applying(to: .standard)
        preferences.showsTechnicalInfo = true
        defaults.set(preferences.encoded, forKey: PlayerControlPreferences.storageKey)
        let size = CGSize(width: 640, height: 360)
        var reference: Data?
        for (visible, cue) in [(false, nil), (true, nil), (true, "The last line before the interruption.")] {
            engine.currentSubtitleText = cue
            let view = PlayerView(stream: stream, availableStreams: [stream], mediaTitle: request.mediaTitle,
                mediaId: request.mediaId, sessionID: request.id, sessionRequest: request,
                initialPlaybackState: .failed, initialPlaybackMessage: "The source took too long to respond.",
                initialPlaybackError: "Check your connection and try again.", initialIsShowingControls: visible,
                initialCapabilityWarnings: ["A format warning"], disablesAutomaticTasks: true)
                .environment(app)
                .environment(engine)
                .environment(CinemaSettings(loadPersisted: false))
                .defaultAppStorage(defaults)
                .environment(\.artworkDemandSuspended, true)
                .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            renderer.proposedSize = ProposedViewSize(size)
            let image = try #require(renderer.uiImage)
            #expect(image.size == size)
            let bytes = try #require(image.pngData())
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_WINDOW_RENDER"] {
                let variant = cue != nil ? "caption" : (visible ? "shown" : "hidden")
                let file = "recovery-\(largest ? "largest" : "standard")-\(variant).png"
                try bytes.write(to: URL(fileURLWithPath: output).appendingPathComponent(file))
            }
            if let reference {
                #expect(bytes == reference)
            } else {
                reference = bytes
            }
            #expect(engine.currentSubtitleText == cue)
            let bitmap = try #require(image.cgImage)
            // Back was still visible outside the card. The failed movie
            // should have just the card's Close, and a visible primary action.
            let back = CGRect(x: 50, y: 28, width: 32, height: 32)
            let actions = CGRect(x: 90, y: 180, width: 460, height: 170)
            #expect(try brightPixels(in: back, of: bitmap) < 5)
            #expect(try brightPixels(in: actions, of: bitmap) > 1_500)
        }
        #expect(app.activePlayerSession?.id == request.id)
        #expect(!engine.isPlaying && engine.currentTime == 0 && engine.playbackState == .failed)
    }

    /// The recovery card is the only thing that speaks of a failure: a film's format warnings, shown over a
    /// playing film, are gone once it has failed. A tall window, where the warnings have a place of their own.
    @Test(.timeLimit(.minutes(1)))
    func aFailedFilmShowsItsRecoveryCardAndNoWarnings() async throws {
        let warning = "A format warning", failure = "The source took too long to respond."
        let reason = "Check your connection and try again."
        let defaultsName = "failed-warnings.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: defaultsName))
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        var preferences = PlayerControlPreset.balanced.applying(to: .standard)
        preferences.showsTechnicalInfo = true
        preferences.hideAfterSeconds = 0
        defaults.set(preferences.encoded, forKey: PlayerControlPreferences.storageKey)
        func text(_ state: PlayerPlaybackState, waitsFor awaited: String) async throws -> [String] {
            let stream = StreamInfo(streamURL: URL(fileURLWithPath: "/no-such-movie.mp4"), quality: .hd1080p,
                codec: .h265, audio: .unknown, source: .webDL, hdr: .hdr10, fileName: "Window.mp4",
                sizeBytes: nil, debridService: "fixture")
            let request = PlayerSessionRequest(stream: stream, availableStreams: [stream],
                mediaTitle: "Harbor Passage", mediaId: "tt1234567")
            let app = IsolatedAppState.make()
            app.activePlayerSession = request
            let failed = state == .failed
            let view = PlayerView(stream: stream, availableStreams: [stream], mediaTitle: request.mediaTitle,
                mediaId: request.mediaId, sessionID: request.id, sessionRequest: request, initialPlaybackState: state,
                initialPlaybackMessage: failed ? failure : nil,
                initialPlaybackError: failed ? reason : nil, initialActiveEngine: .avPlayer,
                initialIsPlayerSurfaceReadyForDisplay: !failed, initialIsShowingControls: true,
                initialCapabilityWarnings: [warning], disablesAutomaticTasks: true)
                .environment(app)
                .environment(VPPlayerEngine())
                .environment(CinemaSettings(loadPersisted: false))
                .defaultAppStorage(defaults)
                .environment(\.artworkDemandSuspended, true)
                .environment(\.dynamicTypeSize, .large)
            let host = SwiftUIViewDiagnosticHost.LiveHost(view, width: 1_280, height: 800)
            defer { host.close() }
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
                host.accessibleText().contains { $0.contains(awaited) }
            }, "\(state): \(host.accessibleText())")
            try await Task.sleep(for: .milliseconds(300))
            return host.accessibleText()
        }
        // The control: the same warning does show over a playing film.
        _ = try await text(.playing, waitsFor: warning)
        let failed = try await text(.failed, waitsFor: failure)
        #expect(!failed.contains { $0.contains(warning) }, "a warning beside the recovery card: \(failed)")
        #expect(failed.filter { $0.contains(failure) }.count == 1, "the failure is not said exactly once: \(failed)")
        #expect(!failed.contains { $0.contains(reason) }, "the reason belongs to the details page: \(failed)")
    }

    @Test(arguments: [false, true])
    func pausedEpisodeLeavesRoomForDialogue(raised: Bool) throws {
        let stream = StreamInfo(streamURL: URL(fileURLWithPath: "/nonexistent-vp-episode.mp4"),
            quality: .hd1080p, codec: .h265, audio: .unknown, source: .webDL, hdr: .hdr10,
            fileName: "Episode.mp4", sizeBytes: nil, debridService: "fixture")
        let preview = MediaPreview(id: "series-tmdb-42", type: .series,
            title: "The Northern Lights: A Journey Across the Open Water", year: 2024, imdbRating: 8.7)
        let episode = Episode(id: "42-s2e4", mediaId: preview.id, seasonNumber: 2, episodeNumber: 4,
            title: "Between the Last Two Islands of the Northern Archipelago", runtime: 56)
        let request = PlayerSessionRequest(stream: stream, availableStreams: [stream], mediaTitle: preview.title,
            mediaId: preview.id, episodeId: episode.id, episodeDisplayTitle: episode.displayTitle,
            mediaDetails: PlayerMediaDetails(media: nil, preview: preview), episodeDetails: PlayerEpisodeDetails(episode))
        let app = IsolatedAppState.make()
        app.activePlayerSession = request
        let engine = VPPlayerEngine()
        // A private store: the argument domain is shared by every UserDefaults in
        // the process, so a value put there leaks into suites running alongside.
        let defaultsName = "episode-layout.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: defaultsName))
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        var preferences = PlayerControlPreset.balanced.applying(to: .standard)
        preferences.showsTechnicalInfo = true
        preferences.position = raised ? .raised : .bottom
        defaults.set(preferences.encoded, forKey: PlayerControlPreferences.storageKey)

        let size = CGSize(width: 640, height: 360)
        let lane = CGRect(x: 100, y: 80, width: 440, height: raised ? 98 : 136)
        for cue in [nil, "Wait for me here.\nI’ll be right back."] {
            engine.currentSubtitleText = cue
            let view = PlayerView(stream: stream, availableStreams: [stream], mediaTitle: request.mediaTitle,
                mediaId: request.mediaId, episodeId: episode.id, sessionID: request.id, sessionRequest: request,
                initialPlaybackState: .playing, initialActiveEngine: .avPlayer,
                initialIsPlayerSurfaceReadyForDisplay: true, initialCapabilityWarnings: ["HDR metadata is missing."],
                disablesAutomaticTasks: true)
                .environment(app)
                .environment(engine)
                .environment(CinemaSettings(loadPersisted: false))
                .defaultAppStorage(defaults)
                .environment(\.artworkDemandSuspended, true)
                .environment(\.dynamicTypeSize, raised ? .accessibility5 : .large)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            renderer.proposedSize = ProposedViewSize(size)
            let image = try #require(renderer.uiImage)
            #expect(image.size == size)
            let bitmap = try #require(image.cgImage)
            // Header and dock must stay on-screen but outside the dialogue lane.
            #expect(try brightPixels(in: CGRect(x: 100, y: 14, width: 490, height: 60), of: bitmap) > 120)
            #expect(try brightPixels(in: CGRect(x: 40, y: 235, width: 150, height: 90), of: bitmap) > 200)
            let ink = try brightPixels(in: lane, of: bitmap)
            if cue == nil {
                #expect(ink == 0)
            } else {
                #expect(ink > 500)
            }
            #expect(engine.currentSubtitleText == cue)
            #expect(!engine.isPlaying && engine.currentTime == 0)
            #expect(app.activePlayerSession?.id == request.id)
        }
    }

    private func brightPixels(in area: CGRect, of image: CGImage) throws -> Int {
        let crop = try #require(image.cropping(to: area))
        let width = crop.width, height = crop.height
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return (0..<(width * height)).count { bytes[$0] > 200 }
    }

}
#endif
