#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

@MainActor
@Suite("Immersive player output", .serialized)
struct ImmersivePlayerOutputTests {
    @MainActor private final class OutputRequests {
        var all: [ImmersivePlayerOutputRequest] = []
    }

    /// Was roomOffersOutputOnTheDeckAndInAudio: the room's Audio page has a Mute that asks this
    /// player to toggle its sound and a volume control that asks for a level. On the wide
    /// single-row deck Mute lives in Audio by design (the two-row deck keeps its own), so the
    /// deck itself shows Audio and no Mute; this was the first run's mistake (candidate 61).
    /// The room controls are mounted outside an immersive space with an engine, cinema settings
    /// and isolated defaults; the requests are what the player window acts on.
    @Test func theRoomDeckMutesAndItsAudioPageSetsTheVolume() async throws {
        let engine = VPPlayerEngine()
        engine.currentTitle = "Cinema QA"
        engine.currentTime = 80
        engine.duration = 450
        engine.volume = 0.6
        let domain = "room-output-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let requests = OutputRequests()
        let observer = NotificationCenter.default.addObserver(forName: .immersiveControlChangeOutput, object: nil,
                                                              queue: .main) { note in
            guard let request = note.object as? ImmersivePlayerOutputRequest else { return }
            MainActor.assumeIsolated { requests.all.append(request) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let host = SwiftUIViewDiagnosticHost.LiveHost(ImmersivePlayerControlsView()
            .environment(engine).environment(CinemaSettings(loadPersisted: false, defaults: defaults))
            .defaultAppStorage(defaults).environment(\.colorScheme, .dark).frame(width: 1_100, height: 700),
            width: 1_100, height: 700)
        defer { host.close() }
        func element(_ label: String) -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first { $0.accessibilityLabel == label }
        }

        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { element("Audio") != nil },
                     "no Audio on the room deck: \(host.accessibleText())")
        #expect(element("Mute") == nil, "the single-row deck shows its own Mute: \(host.accessibleText())")

        engine.immersiveTrackPicker.show(.audio, choices: [], ownsInventory: { true })
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            element("Volume")?.accessibilityTraits.contains(.adjustable) == true && element("Mute") != nil
        }, "no volume control and Mute on the room's Audio page: \(host.accessibleText())")
        try #require(element("Mute")?.accessibilityActivate() == true)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { requests.all.count == 1 }, "Mute asked for nothing")
        let mute = try #require(requests.all.first)
        guard case .toggleMute = mute.change else { Issue.record("Mute asked for \(mute.change)"); return }
        #expect(mute.source == engine.immersiveTimelineRevision && mute.menuID != nil)
        engine.volume = 0
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { element("Unmute") != nil }, "\(host.accessibleText())")
        engine.volume = 0.6
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { element("Mute") != nil })
        element("Volume")?.accessibilityIncrement()
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { requests.all.count >= 2 }, "the volume control asked for nothing")
        if let level = requests.all.last, case .volume(let value) = level.change {
            #expect(value > 0, "volume \(value)")
        } else {
            Issue.record("the Audio page did not ask for a volume: \(requests.all.map(\.change))")
        }
    }

    @Test func renderDeckAndAudioWithAndWithoutTrackChoices() throws {
        let engine = VPPlayerEngine()
        engine.currentTitle = "Cinema QA"
        engine.currentTime = 80
        engine.duration = 450
        engine.playbackState = .playing
        engine.volume = 0.35
        for (label, size) in [("standard", DynamicTypeSize.large), ("largest", .accessibility5)] {
            try render("deck-audible-\(label)", engine: engine, size: size)
            engine.volume = 0
            try render("deck-muted-\(label)", engine: engine, size: size)
            engine.volume = 0.35

            engine.immersiveTrackPicker.show(.audio, choices: [
                .init("English", detail: "Stereo", isSelected: true, select: { true }),
                .init("French", isSelected: false, select: { true })
            ], ownsInventory: { true })
            try render("audio-tracks-\(label)", engine: engine, size: size)
            engine.immersiveTrackPicker.show(.audio, choices: [], ownsInventory: { true })
            try render("audio-no-tracks-\(label)", engine: engine, size: size)
            engine.immersiveTrackPicker.dismiss()
        }
        #expect(engine.currentTime == 80 && !engine.isPlaying)
    }

    private func render(_ name: String, engine: VPPlayerEngine, size: DynamicTypeSize) throws {
        let renderer = ImageRenderer(content: ImmersivePlayerControlsView(showsScreenSizeControl: false,
            showsCinemaSeatControl: true, hideRoomControls: {}, usesWideCinemaDeck: true)
            .environment(engine)
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, .dark)
            .frame(width: 520)
            .background(Color(white: 0.11)))
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == 520 && image.size.height > 100)
        if let path = ProcessInfo.processInfo.environment["VPSTUDIO_CINEMA_VOLUME_QA_OUTPUT"] {
            let png = try #require(image.pngData())
            try png.write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
        }
    }
}
#endif
