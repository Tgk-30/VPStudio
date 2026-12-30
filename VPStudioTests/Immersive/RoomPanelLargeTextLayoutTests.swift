#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// The room's deck panels at the deck's content width (520 pt deck less its
/// 28 pt side padding). Every button and heading must have its own space:
/// none may overlap another or leave the panel, at standard size and at the
/// largest accessibility size, and each button keeps a 60 pt target.
@MainActor
@Suite("Room panels keep their controls apart at large text", .serialized)
struct RoomPanelLargeTextLayoutTests {
    private static let contentWidth: CGFloat = 520 - 2 * 28

    @MainActor private final class Box { var panel: CGRect = .null }

    private struct Placed: Equatable { let label: String; let frame: CGRect; let isButton: Bool }

    /// Mounts `panel` in a tall window, so nothing outside it limits its height.
    private func layout<Panel: View>(_ panel: Panel, size: DynamicTypeSize) async throws -> (panel: CGRect, items: [Placed]) {
        let box = Box()
        let view = panel
            .frame(width: Self.contentWidth)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { box.panel = $0 }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(20)
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, .dark)
        let host = SwiftUIViewDiagnosticHost.LiveHost(view, width: 640, height: 1_600)
        defer { host.close() }
        let root = host.rootView
        func read() -> [Placed] {
            root.layoutIfNeeded()
            let origin = root.accessibilityFrame.origin
            return SwiftUIViewDiagnosticHost.elements(root).compactMap { element -> Placed? in
                let traits = element.accessibilityTraits
                guard traits.contains(.button) || traits.contains(.header) else { return nil }
                return Placed(label: element.accessibilityLabel ?? "",
                              frame: element.accessibilityFrame.offsetBy(dx: -origin.x, dy: -origin.y),
                              isButton: traits.contains(.button))
            }
        }
        // Measure the settled layout: two reads 200 ms apart must agree (the
        // first window of a run has been read mid-appearance).
        try? await Task.sleep(for: .milliseconds(800))
        var items = read()
        for _ in 0..<15 {
            try? await Task.sleep(for: .milliseconds(200))
            let next = read()
            if next == items { break }
            items = next
        }
        // Only what is laid out: a choice SwiftUI measured but didn't place
        // (the other ViewThatFits candidate) can sit in the tree with no size.
        let unplaced = items.filter { $0.frame.width < 0.5 || $0.frame.height < 0.5 }
        if !unplaced.isEmpty { print("RoomPanelLargeText unplaced: \(unplaced.map { "\($0.label) \($0.frame)" })") }
        return (box.panel, items.filter { $0.frame.width >= 0.5 && $0.frame.height >= 0.5 })
    }

    private func expectApart(_ result: (panel: CGRect, items: [Placed]), _ name: String,
                             sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(!result.panel.isNull && !result.items.isEmpty, "\(name): nothing measured", sourceLocation: sourceLocation)
        let panel = result.panel.insetBy(dx: -1, dy: -1)
        for item in result.items {
            #expect(panel.contains(item.frame), "\(name): \(item.label) \(item.frame) leaves the panel \(result.panel)",
                    sourceLocation: sourceLocation)
            if item.isButton {
                #expect(item.frame.height >= VPSpace.minTapTarget - 0.5,
                        "\(name): \(item.label) is \(item.frame.height) pt tall", sourceLocation: sourceLocation)
            }
        }
        for (index, first) in result.items.enumerated() {
            for second in result.items.dropFirst(index + 1) {
                let shared = first.frame.intersection(second.frame)
                #expect(shared.isNull || shared.width < 1 || shared.height < 1,
                        "\(name): \(first.label) \(first.frame) overlaps \(second.label) \(second.frame)",
                        sourceLocation: sourceLocation)
            }
        }
    }

    private func defaults() throws -> (UserDefaults, String) {
        let name = "RoomPanelLargeText.\(UUID())"
        return (try #require(UserDefaults(suiteName: name)), name)
    }

    /// House Lights is measured from SwiftUI's own layout (the panel's DEBUG
    /// frame report), not from accessibility frames: the hosted window
    /// reported squeezed heights for the working one-row ViewThatFits.
    private struct LaidOut: Equatable { let id: String; let frame: CGRect }
    @MainActor private final class LightFrames { var frames: [LaidOut] = []; var panel: CGSize = .zero }

    /// Mounts `panel` (it or a container holding a House Lights panel) and
    /// reads the settled title and option frames in its coordinate space.
    private func lightFrames<Panel: View>(_ panel: Panel, width: CGFloat,
                                          size: DynamicTypeSize) async throws -> (frames: [LaidOut], panel: CGSize) {
        let box = LightFrames()
        let view = panel
            .frame(width: width)
            .backgroundPreferenceValue(CinemaLightLayoutFramesKey.self) { reported in
                GeometryReader { proxy in
                    let frames = reported.map { LaidOut(id: $0.id, frame: proxy[$0.bounds]) }
                    Color.clear
                        .onAppear { box.frames = frames; box.panel = proxy.size }
                        .onChange(of: frames) { _, now in box.frames = now; box.panel = proxy.size }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(20)
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, .dark)
        let host = SwiftUIViewDiagnosticHost.LiveHost(view, width: width + 176, height: 1_600)
        defer { host.close() }
        // The settled layout: two reads 200 ms apart agree.
        try? await Task.sleep(for: .milliseconds(500))
        var frames = box.frames
        for _ in 0..<15 {
            try? await Task.sleep(for: .milliseconds(200))
            if box.frames == frames && !frames.isEmpty { break }
            frames = box.frames
        }
        return (frames, box.panel)
    }

    /// One frame per option and the title, each option a full target, none
    /// overlapping; inside the panel when the whole panel is on screen.
    private func expectLightsApart(_ result: (frames: [LaidOut], panel: CGSize), _ name: String, checksInside: Bool) {
        let options = CinemaLightMode.allCases.map(\.rawValue)
        for id in options + ["title"] {
            #expect(result.frames.filter { $0.id == id }.count == 1, "\(name): \(id) laid out in \(result.frames)")
        }
        let panel = CGRect(origin: .zero, size: result.panel).insetBy(dx: -0.5, dy: -0.5)
        let measured = result.frames.filter { (options + ["title"]).contains($0.id) }
        for item in measured {
            if checksInside {
                #expect(panel.contains(item.frame), "\(name): \(item.id) \(item.frame) leaves the panel \(result.panel)")
            }
            if options.contains(item.id) {
                #expect(item.frame.height >= VPSpace.minTapTarget - 0.5, "\(name): \(item.id) is \(item.frame.height) pt tall")
            }
        }
        for (index, first) in measured.enumerated() {
            for second in measured.dropFirst(index + 1) {
                let shared = first.frame.intersection(second.frame)
                #expect(shared.isNull || shared.width < 1 || shared.height < 1,
                        "\(name): \(first.id) \(first.frame) overlaps \(second.id) \(second.frame)")
            }
        }
        print("RoomPanelLargeText \(name): panel \(result.panel) \(result.frames)")
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func houseLightOptionsAndTitleNeverOverlap(size: DynamicTypeSize) async throws {
        let (store, name) = try defaults()
        defer { store.removePersistentDomain(forName: name) }
        let settings = CinemaSettings(defaults: store)
        settings.lightMode = .dimmed
        let result = try await lightFrames(CinemaLightPanel(settings: settings, onBack: {}),
                                           width: Self.contentWidth, size: size)
        expectLightsApart(result, "lights \(size)", checksInside: true)
    }

    /// Settings → Cinema shares the House Lights panel (in a scroll view, at
    /// its own 540 pt width). The lights can sit below the fold, so only
    /// overlap, target size and one frame each are checked there.
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func settingsCinemaLightOptionsNeverOverlap(size: DynamicTypeSize) async throws {
        let (store, name) = try defaults()
        defer { store.removePersistentDomain(forName: name) }
        let settings = CinemaSettings(defaults: store)
        settings.lightMode = .dimmed
        let result = try await lightFrames(CinemaSettingsPanel(settings: settings), width: 540, size: size)
        expectLightsApart(result, "settings lights \(size)", checksInside: false)
    }

    @Test func seatChoicesNeverOverlapAtTheLargestSize() async throws {
        let (store, name) = try defaults()
        defer { store.removePersistentDomain(forName: name) }
        let settings = CinemaSettings(loadPersisted: false, defaults: store)
        let picker = ImmersiveTrackPicker()
        picker.showCinemaSeats(settings: settings, ownsInventory: { true })
        let menu = try #require(picker.presentation)
        let result = try await layout(CinemaRoomSeatGrid(rows: menu.rows, wide: false, onSelect: { _ in
            Issue.record("Measuring cannot change seats")
        }), size: .accessibility5)
        #expect(result.items.filter(\.isButton).count >= menu.rows.count)
        expectApart(result, "seats")
    }

    @Test func roomToolsNeverOverlapAtTheLargestSize() async throws {
        let result = try await layout(ImmersiveRoomToolsPanel(showsScreenSizeControl: true, showsCinemaSeatControl: true,
            rateLabel: "1×", onBack: {}, onSelect: { _ in Issue.record("Measuring cannot run a tool") }), size: .accessibility5)
        #expect(result.items.contains { $0.label == "Room Tools" })
        expectApart(result, "room tools")
    }
}
#endif
