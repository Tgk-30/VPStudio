import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// U46: a panel with a page in a NavigationStack showed two corners in candidate 93, its own and the rim of the
/// system's glass inside it. No picture a test can make contains that glass, so this asks the cover itself: does it
/// lie over every point of a rim, whatever corner the system gives it? How it looks is read from a walk's frames.
@Suite("Player panel corners")
struct PlayerPanelCornersTests {
    private let panel = CGRect(x: 0, y: 0, width: 400, height: 290)

    /// Points along a rim one point wide, drawn just inside the panel's edge at the system's corner.
    private func rim(_ corner: CGFloat) -> [CGPoint] {
        let line = RoundedRectangle(cornerRadius: corner, style: .continuous).path(in: panel.insetBy(dx: 0.5, dy: 0.5))
        return stride(from: 0.0, to: 1.0, by: 0.002).compactMap { line.trimmedPath(from: 0, to: $0 + 0.001).currentPoint }
    }

    private func outline(_ corners: VPInterfaceCorners) -> Path {
        RoundedRectangle(cornerRadius: corners.radius(28), style: .continuous).path(in: panel)
    }

    private func cover(_ corners: VPInterfaceCorners) -> Path {
        PlayerPanelCorners(panelCorner: corners.radius(28)).path(in: panel)
    }

    /// What is left of a rim inside the panel. The cut takes the rest.
    private func uncovered(_ corner: CGFloat, by cover: Path, in corners: VPInterfaceCorners = .standard) -> Int {
        let outline = outline(corners)
        return rim(corner).filter { outline.contains($0) && !cover.contains($0, eoFill: true) }.count
    }

    /// Candidate 95: the cover was a full rectangle and nothing cut it, so every panel had square corners. The
    /// control is that rectangle.
    @Test(arguments: VPInterfaceCorners.allCases)
    func theCoverEndsAtThePanelsOwnCorner(corners: VPInterfaceCorners) {
        let grid = stride(from: 0.25, to: 50, by: 0.5).flatMap { x in stride(from: 0.25, to: 50, by: 0.5).map { CGPoint(x: x, y: $0) } }
        let outline = outline(corners), cover = cover(corners)
        #expect(!grid.contains { cover.contains($0, eoFill: true) && !outline.contains($0) })
        var square = Path(panel)
        square.addPath(RoundedRectangle(cornerRadius: PlayerPanelCorners.corner, style: .continuous)
            .path(in: panel.insetBy(dx: PlayerPanelCorners.edge, dy: PlayerPanelCorners.edge)))
        #expect(grid.contains { square.contains($0, eoFill: true) && !outline.contains($0) })
    }

    /// The system's corner is 46 on visionOS 27.2; up to 48 the cover still hides its rim. At 50 it no longer does everywhere.
    @Test(arguments: [12.6, 28, 36, 37.8, 46, 48] as [CGFloat], VPInterfaceCorners.allCases)
    func noRimOfTheSystemsGlassIsLeftInside(corner: CGFloat, corners: VPInterfaceCorners) throws {
        try #require(rim(corner).count > 400)
        #expect(uncovered(corner, by: cover(corners), in: corners) == 0)
    }

    /// The first draft: a ring 3 pt wide at 36 pt. The bare-app picture showed the rim through it, and so must this.
    @Test func theFirstDraftsRingLeftTheRimVisible() {
        var ring = RoundedRectangle(cornerRadius: 36, style: .continuous).path(in: panel)
        ring.addPath(RoundedRectangle(cornerRadius: 33, style: .continuous).path(in: panel.insetBy(dx: 3, dy: 3)))
        #expect(uncovered(46, by: ring) > 0)
    }

    private func pointsUnderTheCover(_ outline: Path, _ corners: VPInterfaceCorners) -> Int {
        let cover = cover(corners)
        return stride(from: 0.0, to: 1.0, by: 0.002).compactMap { outline.trimmedPath(from: 0, to: $0 + 0.001).currentPoint }
            .filter { cover.contains($0, eoFill: true) }.count
    }

    /// Close as the title row places it: 44 pt drawn, at the row's lower end, `side` from the panel's edge.
    private func close(_ corners: VPInterfaceCorners, side: CGFloat) -> Path {
        let drawn = VPBarButtonFace.drawn
        let frame = CGRect(x: panel.maxX - side - drawn, y: PlayerDockPanelHeight.slimTitleHeight - drawn, width: drawn, height: drawn)
        return VPPillShape(corners: corners).path(in: frame)
    }

    /// The last group of rows, with the tight margins under it (`PlayerToolsSurface`).
    private func lastRows(_ corners: VPInterfaceCorners, side: CGFloat) -> Path {
        let frame = CGRect(x: side, y: panel.maxY - 8 - 60, width: panel.width - 2 * side, height: 60)
        return RoundedRectangle(cornerRadius: corners.radius(16)).path(in: frame)
    }

    /// The real outlines of what stands in the panel's corners, not a point inside them: the version before
    /// this one asked about a point 22 pt in and never saw that the cover cut Close.
    @Test(arguments: VPInterfaceCorners.allCases)
    func closeAndTheLastRowKeepTheirCorners(corners: VPInterfaceCorners) {
        let side = PlayerPanelCorners.side(corners)
        #expect(pointsUnderTheCover(close(corners, side: side), corners) == 0)
        #expect(pointsUnderTheCover(lastRows(corners, side: side), corners) == 0)
    }

    /// The control: at the old 16 pt the boxy Close, the default Close and the boxy last row are cut.
    @Test func theOldMarginCutThem() {
        #expect(pointsUnderTheCover(close(.sharp, side: 16), .sharp) > 0)
        #expect(pointsUnderTheCover(close(.standard, side: 16), .standard) > 0)
        #expect(pointsUnderTheCover(lastRows(.sharp, side: 16), .sharp) > 0)
    }

    /// The panel grows by what its margins take, so Speed's nine chips stand in one row in every look. The
    /// control is the version before: the same 692 pt panel in every look, whose chips broke into two rows.
    @MainActor @Test(arguments: VPInterfaceCorners.allCases)
    func theNineSpeedsStandInOneRow(corners: VPInterfaceCorners) async throws {
        let margins = 2 * PlayerPanelCorners.side(corners), panel = PlayerDockSpeedChoices.stripWidth
        #expect(try await rowsOfSpeeds(width: panel + PlayerPanelCorners.growth(corners) - margins) == 1)
        if corners != .round { #expect(try await rowsOfSpeeds(width: panel - margins) == 2) }
    }

    @MainActor private func rowsOfSpeeds(width: CGFloat) async throws -> Int {
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            PlayerDockSpeedChoices(engine: VPPlayerEngine(), layout: .strip, episodeInterval: nil) { _ in }
                .frame(width: width).environment(\.dynamicTypeSize, .large), width: 900, height: 400)
        defer { host.close() }
        func chips() -> [CGRect] {
            SwiftUIViewDiagnosticHost.elements(host.rootView).filter {
                ($0.accessibilityLabel ?? "").hasSuffix("times") || $0.accessibilityLabel == "Normal speed"
            }.map(\.accessibilityFrame)
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { chips().count == 9 }, "\(chips().count) speeds at \(width) pt")
        return Set(chips().map { $0.minY.rounded() }).count
    }

    /// Between the corners only a narrow edge is covered.
    @Test func thePageIsNotCovered() {
        let cover = cover(.sharp)
        #expect(!cover.contains(CGPoint(x: 22, y: 22), eoFill: true) && !cover.contains(CGPoint(x: 3, y: 145), eoFill: true))
        #expect(cover.contains(CGPoint(x: 2, y: 145), eoFill: true) && cover.contains(CGPoint(x: 6, y: 6), eoFill: true))
    }
}
