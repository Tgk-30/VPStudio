import Foundation
import Testing
@testable import VPStudio

@Suite("Immersive screen caption ownership")
struct ImmersiveCaptionPolicyTests {
    #if os(visionOS)
    private final class Track: VPSubtitleTrack {
        let subtitleID = "room-dialogue"
        let name = "English"
        let languageCode: String? = "en"
        let isForced = false
        let isImageSubtitle = false
        func parts(at time: TimeInterval) -> [VPSubtitlePart] {
            (1..<3).contains(time) ? [VPSubtitlePart(start: 1, end: 3, text: NSAttributedString(string: "Look up."))] : []
        }
    }

    @MainActor @Test
    func roomReadsTheWindowDecodersCurrentCueIncludingDelaysGapsAndOff() {
        let model = VPSubtitleModel()
        model.select(Track())
        model.delay = 0.75
        let engine = VPPlayerEngine()
        let app = AppState()
        engine.subtitlesEnabled = true
        _ = model.update(at: 1.75)
        // Enter mid-cue. Neither the room nor a second clock should have
        // to request this frame again from the decoder.
        engine.roomEmbeddedCaptions = ImmersiveEmbeddedCaptions(model: model)
        func current() -> NativeWindowCaptionContent? {
            ImmersiveScreenCaptions.currentCaption(engine: engine, appState: app)
        }
        #expect(current() == .plain("Look up."))
        engine.subtitlesEnabled = false
        #expect(current() == nil)
        engine.subtitlesEnabled = true
        _ = model.update(at: 3.75)
        #expect(current() == nil)
        _ = model.update(at: 1.74)
        #expect(current() == nil)
        _ = model.update(at: 2)
        #expect(current() == .plain("Look up."))
        model.select(nil)
        #expect(current() == nil)
    }
    #endif

    @Test func appOwnedScreenUsesTheCurrentEmbeddedCueWhenNoLoadedTrackIsSelected() {
        let selected = ImmersiveCaptionPolicy.content(nativeOwnsPresentation: false, hasPlaybackEnded: false,
            subtitlesEnabled: true, loadedTextSelected: false, loadedText: nil, loadedFormatting: nil) {
                .plain("Embedded dialogue")
            }
        #expect(selected == .plain("Embedded dialogue"))
    }

    @Test func loadedCaptionsAndTheirGapsNeverReadAnotherTrack() {
        var reads = 0
        func embedded() -> NativeWindowCaptionContent? { reads += 1; return .plain("Wrong language") }
        let loaded = ImmersiveCaptionPolicy.content(nativeOwnsPresentation: false, hasPlaybackEnded: false,
            subtitlesEnabled: true, loadedTextSelected: true, loadedText: "Loaded dialogue",
            loadedFormatting: .plain("Loaded dialogue"), embedded: embedded)
        #expect(loaded == .plain("Loaded dialogue"))
        let gap = ImmersiveCaptionPolicy.content(nativeOwnsPresentation: false, hasPlaybackEnded: false,
            subtitlesEnabled: true, loadedTextSelected: true, loadedText: nil,
            loadedFormatting: nil, embedded: embedded)
        #expect(gap == nil)
        #expect(reads == 0)
    }

    @Test(arguments: [(true, false, true), (false, true, true), (false, false, false)])
    func expandedFinishAndOffNeverPresentAnAppRibbon(expanded: Bool, finished: Bool, enabled: Bool) {
        var reads = 0
        for loaded in [false, true] {
            let caption = ImmersiveCaptionPolicy.content(nativeOwnsPresentation: expanded,
                hasPlaybackEnded: finished, subtitlesEnabled: enabled,
                loadedTextSelected: loaded, loadedText: "Loaded dialogue", loadedFormatting: nil) {
                    reads += 1
                    return .plain("Embedded dialogue")
                }
            #expect(caption == nil)
        }
        #expect(reads == 0)
    }

    @Test func ribbonShowsSignsAndPreservesFormattingThroughAnExactCueEnd() throws {
        let signSettings = "line:10%,start position:90%,line-right align:right"
        let signA = try #require(NativeWindowCaptionContent.StyledCue(payload: "<b>NORTH TERMINAL</b>",
            settings: signSettings, visibleText: "NORTH TERMINAL"))
        let signB = try #require(NativeWindowCaptionContent.StyledCue(payload: "<i>BOARDING OPEN</i>",
            settings: signSettings, visibleText: "BOARDING OPEN"))
        let cues = [
            SubtitleParser.SubtitleCue(id: 1, startTime: 1, endTime: 3, text: "NORTH TERMINAL"),
            .init(id: 2, startTime: 2, endTime: 4, text: "BOARDING OPEN"),
            .init(id: 3, startTime: 2, endTime: 2.5, text: "Take this train.")
        ]
        func ribbon(at time: Double) throws -> [NativeWindowCaptionContent.Run] {
            let content = try #require(NativeWindowCaptionContent.active(at: time, in: cues,
                styles: [1: signA, 2: signB]).content)
            return ImmersiveCaptionPolicy.ribbonRuns(for: content)
        }
        let both = try ribbon(at: 2.25)
        #expect(both.map(\.text).joined() == "Take this train.\nNORTH TERMINAL\nBOARDING OPEN")
        #expect(both.first { $0.text == "NORTH TERMINAL" }?.emphasis == .bold)
        #expect(both.last?.emphasis == .italic)
        #expect(try ribbon(at: 3).map(\.text).joined() == "BOARDING OPEN")
        #expect(NativeWindowCaptionContent.active(at: 4, in: cues, styles: [1: signA, 2: signB]).content == nil)
    }

    @Test func captionRelayIsOwnedByTheExactPlayerAndBoundToAllThreeScenes() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        func read(_ file: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent("VPStudio/\(file)"), encoding: .utf8)
        }
        let relay = try read("Views/Windows/Player/NativeApplePlayerPresentation.swift")
        let start = try #require(relay.range(of: "func captionContentForImmersiveScreen(player:"))
        let end = try #require(relay.range(of: "func captionContent(at time:", range: start.upperBound..<relay.endIndex))
        let check = relay[start.lowerBound..<end.lowerBound]
        #expect(check.contains("!isPresented, !isTransitioning, showsEmbeddedCaptions"))
        #expect(check.contains("playerController?.player === player"))
        #expect(check.contains("return captionContent(at: time)"))
        let app = try read("App/AppState.swift")
        #expect(app.contains("weak var activeNativeCaptionPresentation: NativeApplePlayerPresentation?"))
        #expect(app.components(separatedBy: "activeNativeCaptionPresentation = nil").count == 4)
        for file in ["Cinema/CinemaImmersiveContent.swift", "CustomEnvironmentView.swift", "HDRISkyboxEnvironment.swift"] {
            let source = try read("Views/Immersive/\(file)")
            #expect(source.contains("Attachment(id: \"immersiveSubtitle\") {") && source.contains("ImmersiveScreenCaptions("))
        }
    }
}
