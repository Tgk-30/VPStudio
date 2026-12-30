#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

@MainActor
@Suite("Paired text subtitles")
struct PlayerSecondSubtitleTests {
    @MainActor
    private final class Track: VPSubtitleTrack {
        let name: String
        var subtitleID: String { name }
        let languageCode: String? = nil
        let isImageSubtitle: Bool
        let isForced = false

        init(_ name: String, image: Bool = false) {
            self.name = name
            isImageSubtitle = image
        }

        func parts(at time: TimeInterval) -> [VPSubtitlePart] {
            guard (4..<8).contains(time) else { return [] }
            return [.init(start: 4, end: 8, text: NSAttributedString(string: name))]
        }
    }

    private func add(_ text: String, name: String? = nil, to engine: VPPlayerEngine) throws -> Int {
        try engine.addEmbeddedTextCopy(.init(cues: [.init(id: 1, startTime: 4, endTime: 8, text: text)]),
                                       session: UUID(), track: 1, name: name ?? text, language: "en")
    }

    @Test func twoLoadedTimelinesKeepTheirOffsetsAndRemovalNeverChangesTheFirst() throws {
        let engine = VPPlayerEngine()
        let first = try add("Hello", to: engine)
        let second = try add("Bonjour", to: engine)
        engine.selectSubtitleTrack(second)
        let timing = try #require(engine.externalSubtitleTimingSelection)
        let changed = engine.setExternalSubtitleTiming(500, for: timing)
        #expect(changed)
        engine.selectSubtitleTrack(first)
        let choice = try #require(engine.secondSubtitleChoices.first)
        engine.selectSecondSubtitle(choice.id)
        engine.currentTime = 3.6
        engine.updateSubtitleText(at: engine.currentTime)
        #expect(engine.currentSubtitleText == nil && engine.secondSubtitleText == "Bonjour")
        engine.currentTime = 4.1
        engine.updateSubtitleText(at: engine.currentTime)
        #expect(engine.currentSubtitleText == "Hello" && engine.secondSubtitleText == "Bonjour")
        engine.currentTime = 7.5
        #expect(engine.secondSubtitleText == nil)
        engine.currentTime = 5
        let removed = engine.removeLoadedSubtitleTrack(second)
        #expect(removed)
        engine.selectSecondSubtitle(choice.id)
        #expect(!engine.hasSecondSubtitle && engine.secondSubtitleText == nil)
        #expect(engine.selectedSubtitleTrack == first && engine.currentSubtitleText == "Hello")
    }

    @Test func embeddedTimingTracksTheSettledClockAndWithdrawalIsImmediate() throws {
        let engine = VPPlayerEngine()
        let model = VPSubtitleModel()
        let first = Track("One"), second = Track("Two"), bitmap = Track("Picture", image: true)
        model.setTracks([first, bitmap, second])
        model.select(first)
        engine.roomEmbeddedCaptions = .init(model: model)
        engine.subtitlesEnabled = true
        #expect(engine.secondSubtitleChoices.map(\.name) == ["Two"])
        let choice = try #require(engine.secondSubtitleChoices.first)
        engine.selectSecondSubtitle(choice.id)
        model.update(at: 3.7)
        #expect(engine.secondSubtitleText == nil)
        engine.subtitleOffset = 0.5
        model.delay = -0.5
        #expect(engine.secondSubtitleText == "Two" && model.parts.first?.text?.string == "One")
        model.update(at: 7.5)
        #expect(model.parts.isEmpty && engine.secondSubtitleText == nil)
        model.update(at: 5)
        model.setTracks([first, bitmap])
        engine.selectSecondSubtitle(choice.id)
        #expect(!engine.hasSecondSubtitle && engine.secondSubtitleText == nil)
        #expect(model.selected === first && model.parts.first?.text?.string == "One")
        model.select(bitmap)
        #expect(!engine.hasTextPrimary)
    }

    @Test func embeddedSecondKeepsPrerollWithALoadedPrimaryAndStopsOnOff() throws {
        let engine = VPPlayerEngine()
        let model = VPSubtitleModel()
        let second = Track("Deux")
        var preroll = false
        model.onSelectionChanged = { preroll = $0 }
        model.setTracks([second])
        model.update(at: 5)
        engine.roomEmbeddedCaptions = .init(model: model)
        let first = try add("One", to: engine)
        engine.selectSubtitleTrack(first)
        let choice = try #require(engine.secondSubtitleChoices.first)
        engine.selectSecondSubtitle(choice.id)
        #expect(preroll && engine.secondSubtitleText == "Deux" && model.selected == nil)
        engine.clearSubtitleSelection()
        #expect(!preroll && model.secondTrack == nil && !engine.hasSecondSubtitle)
        engine.selectSubtitleTrack(first)
        engine.selectSecondSubtitle(choice.id)
        engine.resetSessionState()
        #expect(engine.secondSubtitleText == nil && !preroll)
    }

    @Test func loadedBitmapsAreNeverOfferedAndPromotionClearsTheDuplicate() throws {
        let engine = VPPlayerEngine()
        let first = try add("English", to: engine)
        let second = try add("Spanish", to: engine)
        let bitmap = try engine.addEmbeddedTextCopy(.init(cues: [], bitmapParts: [.init(start: 0, end: 4)]),
            session: UUID(), track: 3, name: "Not text", language: nil)
        engine.selectSubtitleTrack(first)
        #expect(engine.secondSubtitleChoices.count == 1)
        let choice = try #require(engine.secondSubtitleChoices.first)
        engine.selectSecondSubtitle(choice.id)
        engine.selectSubtitleTrack(second)
        #expect(engine.secondLoadedSubtitleID == nil)
        engine.selectSubtitleTrack(bitmap)
        #expect(engine.secondSubtitleChoices.isEmpty)
    }

    @Test func aStaleSecondLineChoiceCannotSelectAnUnrelatedTrackWithARecycledNumber() throws {
        let engine = VPPlayerEngine()
        let first = try add("First", to: engine)
        let retired = try add("Retired", to: engine)
        engine.selectSubtitleTrack(first)
        let stale = try #require(engine.secondSubtitleChoices.first)
        engine.selectSecondSubtitle(stale.id)
        engine.currentTime = 5
        try #require(engine.secondSubtitleText == "Retired")
        engine.resetSessionState(loadedSubtitleOwner: UUID())
        let newFirst = try add("New title", to: engine)
        let recycled = try add("Translation", to: engine)
        try #require(recycled == retired)
        engine.selectSubtitleTrack(newFirst)
        engine.currentTime = 5
        engine.selectSecondSubtitle(stale.id)
        #expect(!engine.hasSecondSubtitle && engine.secondSubtitleText == nil)
        let current = try #require(engine.secondSubtitleChoices.first)
        engine.selectSecondSubtitle(current.id)
        #expect(engine.secondSubtitleText == "Translation")
    }

    @Test func thePlayerWindowHidesBothLinesAtTheEndAndRestoresThemAtTheRepeatTarget() async throws {
        let engine = VPPlayerEngine()
        let primary = try add("Good evening", name: "English", to: engine)
        _ = try add("Bonsoir", name: "French", to: engine)
        engine.selectSubtitleTrack(primary)
        let second = try #require(engine.secondSubtitleChoices.first)
        engine.selectSecondSubtitle(second.id)
        engine.duration = 7
        engine.currentTime = 6.9
        engine.updateSubtitleText(at: engine.currentTime)
        engine.transportTools.repeatTitle()
        let stream = StreamInfo(streamURL: URL(fileURLWithPath: "/no-such-movie.mp4"), quality: .hd1080p,
            codec: .h265, audio: .unknown, source: .webDL, hdr: .hdr10, fileName: "Evening.mp4",
            sizeBytes: nil, debridService: "fixture")
        let request = PlayerSessionRequest(stream: stream, availableStreams: [stream],
            mediaTitle: "Evening", mediaId: "tt1234567")
        let app = IsolatedAppState.make()
        app.activePlayerSession = request
        let domain = "paired-captions-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(PlayerControlPreferences.standard.encoded, forKey: PlayerControlPreferences.storageKey)
        let cinema = CinemaSettings(loadPersisted: false, defaults: defaults)
        let player = PlayerView(stream: stream, availableStreams: [stream], mediaTitle: request.mediaTitle,
            mediaId: request.mediaId, sessionID: request.id, sessionRequest: request,
            initialPlaybackState: .playing, initialActiveEngine: .ksPlayer,
            initialIsPlayerSurfaceReadyForDisplay: true, initialIsShowingControls: true, disablesAutomaticTasks: true)
            .environment(app).environment(engine).environment(cinema).defaultAppStorage(defaults)
            .environment(\.artworkDemandSuspended, true).environment(\.dynamicTypeSize, .large)
            .frame(width: 1100, height: 680)
        let host = SwiftUIViewDiagnosticHost.LiveHost(player, width: 1100, height: 680)
        defer { host.close() }
        func separated() -> Bool {
            let nodes = SwiftUIViewDiagnosticHost.elements(host.rootView)
            func frame(_ label: String) -> CGRect? {
                nodes.first { $0.accessibilityLabel == label && !$0.accessibilityFrame.isEmpty }?.accessibilityFrame
            }
            guard let upper = frame("Bonsoir"), let lower = frame("Good evening"),
                  let close = frame("Close player"), let tools = frame("Player Tools") else { return false }
            return close.maxY <= upper.minY && upper.maxY <= lower.minY && lower.maxY <= tools.minY
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { separated() })
        engine.markPlaybackEnded(at: 7)
        func hasLiveTools() -> Bool {
            SwiftUIViewDiagnosticHost.elements(host.rootView).contains {
                $0.accessibilityLabel == "Player Tools" && $0.accessibilityTraits.contains(.button)
                    && !$0.accessibilityTraits.contains(.notEnabled) && !$0.accessibilityFrame.isEmpty
            }
        }
        func hasCue() -> Bool {
            host.accessibleText().contains { $0.contains("Bonsoir") || $0.contains("Good evening") }
        }
        let cleared = await SwiftUIViewDiagnosticHost.waitUntil {
            host.rootView.window != nil && engine.hasPlaybackEnded && hasLiveTools() && !hasCue()
        }
        try #require(cleared, "End: attached=\(host.rootView.window != nil), ended=\(engine.hasPlaybackEnded), tools=\(hasLiveTools()), cue=\(hasCue())")
        // Supply the landing explicitly: this fixture has no decoder or playback tasks.
        let target = engine.transportTools.returnTarget(at: 7, ended: true, requested: true, busy: false,
                                                       titleStart: 4, titleEnd: 7)
        let landing = try #require(target)
        #expect(landing == 4)
        engine.currentTime = landing
        engine.updateSubtitleText(at: landing)
        engine.hasPlaybackEnded = false
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { separated() })
        #expect(engine.selectedSubtitleTrack == primary && engine.hasSecondSubtitle)
    }

    @Test func renderingKeepsTwoSeparateLanesAndRoomCuesDuringGaps() throws {
        let engine = VPPlayerEngine()
        let first = try add("First", to: engine)
        _ = try add("A second subtitle track with a long descriptive name", to: engine)
        engine.selectSubtitleTrack(first)
        let choice = try #require(engine.secondSubtitleChoices.first)
        engine.selectSecondSubtitle(choice.id)
        engine.currentTime = 5
        for size in [DynamicTypeSize.large, .accessibility5] {
            let view = PlayerSecondSubtitleControls(engine: engine)
                .frame(width: 250).environment(\.dynamicTypeSize, size)
            let image = try #require(ImageRenderer(content: view).uiImage)
            #expect(image.size.width == 250 && image.size.height >= 120)
        }
        for height in [160.0, 300.0, 600.0] {
            let band = try #require(PlayerSecondCaptionBand(size: .init(width: 480, height: height),
                                                           top: 20, bottom: 35, font: 42))
            #expect(band.secondary.minY >= 20 && band.secondary.maxY < band.primaryTop)
            #expect(band.primaryTop + 36 <= height - 35)
        }
        let pair = PlayerWindowCaptionPair(engine: engine, fontSize: 24, topInset: 20, bottomInset: 35) { inset in
            Text("First").padding(.top, inset)
        }.frame(width: 480, height: 300)
        let both = try #require(ImageRenderer(content: pair).uiImage?.pngData())
        let room = PlayerRoomCaptionPair(engine: engine, primary: nil, fontSize: 32, maxWidth: 520)
        let ribbon = try #require(ImageRenderer(content: room).uiImage)
        #expect(ribbon.size.height > 0)
        engine.clearSecondSubtitle()
        let single = try #require(ImageRenderer(content: pair).uiImage?.pngData())
        #expect(both != single)
    }
}
#endif
