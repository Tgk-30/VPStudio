import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
/// Journey J33: Player Tools showed 4 of 12 rows in a short panel over the picture, covering
/// the subtitle line. J34: Movie Window was not marked current after returning from a room.
@MainActor
@Suite("Player Tools panel and current place", .serialized)
struct PlayerToolsPanelTests {
    /// Journey J43: a dock popover gets about 300 points in the default window, so Tools is
    /// wide (three 320-point columns) and no taller than the space above the dock.
    @Test func theToolsCanvasIsWideAndShort() {
        let canvas = PlayerDockMenuCanvas(container: CGSize(width: 1_280, height: 533), deckHeight: 150, dockPadding: 20,
            preferredWidth: PlayerToolsColumns.preferredWidth, usesAccessibilityText: false)
        #expect(canvas.minWidth == PlayerToolsColumns.preferredWidth && canvas.maxHeight == 339, "\(canvas)")
        #expect(PlayerToolsColumns.columnCount(for: 3 * 320 + 32) == 3)
        #expect(PlayerToolsColumns.columnCount(for: 600) == 2)
        #expect(PlayerToolsColumns.columnCount(for: 300) == 1)
        let narrow = PlayerDockMenuCanvas(container: CGSize(width: 700, height: 533), deckHeight: 150, dockPadding: 20,
            preferredWidth: PlayerToolsColumns.preferredWidth, usesAccessibilityText: false)
        #expect(narrow.maxWidth == 660, "\(narrow)")
        #expect(VPPopoverPlacement.aboveTrailing.arrowEdge == .bottom && VPPopoverPlacement.aboveTrailing.unitX == 1)
        let lifted = PlayerDockSpace.placement(.above, sourceFrame: CGRect(x: 100, y: 40, width: 60, height: 60))
        #expect(lifted.arrowEdge == .bottom && lifted.unitX == 0.5)
    }

    /// The menu's `isPresented` as real view state (a Binding over a captured local never
    /// re-rendered the menu, so the popover never opened).
    private struct Shown<Menu: View>: View {
        @State private var shown = false
        let menu: (Binding<Bool>) -> Menu
        var body: some View { menu($shown) }
    }

    /// The Tools panel opens above its button (the dock's right end) and grows upward.
    @Test func theToolsPanelOpensAboveItsButton() async throws {
        let menu = Shown { shown in PlayerBoundMenu(isPresented: shown, title: "Player Tools",
            presentationMinWidth: 348, presentationMaxWidth: 436, presentationMinHeight: 344, presentationMaxHeight: 600,
            usesToolsGrid: true, placement: .aboveTrailing) {
                Text("Fixture tool row")
            } label: { Text("Player Tools").frame(width: 60, height: 60) } }
        let host = SwiftUIViewDiagnosticHost.LiveHost(Color.black.frame(width: 1_280, height: 900).overlay(alignment: .bottomTrailing) {
            menu.padding(.trailing, 40).padding(.bottom, 40)
        }, width: 1_280, height: 900)
        defer { host.close() }
        let button = try #require(SwiftUIViewDiagnosticHost.elements(host.rootView).first { $0.accessibilityLabel == "Player Tools" })
        let buttonFrame = button.accessibilityFrame
        try #require(button.accessibilityActivate())
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(3)) {
            host.presentedText().contains("Fixture tool row")
        }, "the panel did not open")
        let presented = try #require(host.rootView.window?.rootViewController?.presentedViewController?.view)
        let panel = try #require(SwiftUIViewDiagnosticHost.elements(presented)
            .first { $0.accessibilityLabel == "Fixture tool row" }?.accessibilityFrame, "no row in the panel")
        print("QA_TOOLS_PANEL button=\(buttonFrame) row=\(panel)")
        #expect(panel.maxY <= buttonFrame.minY + 1, "the panel is not above its button: \(panel) vs \(buttonFrame)")
    }

    @Test func movieWindowIsCurrentWheneverNoRoomIsOpen() {
        #expect(PlayerViewingPlacePolicy.isMovieWindowCurrent(appRoomOpen: false, applePlayerPresented: false))
        #expect(!PlayerViewingPlacePolicy.isMovieWindowCurrent(appRoomOpen: true, applePlayerPresented: false))
        #expect(!PlayerViewingPlacePolicy.isMovieWindowCurrent(appRoomOpen: false, applePlayerPresented: true))
    }
}
#endif
