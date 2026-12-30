#if os(visionOS)
import Testing
import UIKit
@testable import VPStudio

@Suite("Player free-resize geometry")
@MainActor
struct PlayerWindowGeometryPreferencesTests {
    @Test func freeResizeAllowsUserResizingInsteadOfLockingTheWindow() {
        let preferences = PlayerWindowGeometryPreferences.freeform()
        #expect(preferences.resizingRestrictions == .freeform)
        #expect(preferences.resizingRestrictions != UIWindowScene.ResizingRestrictions.none)
    }

    @Test func unlockingDoesNotForceAWindowSizeOrRemoveSafetyBounds() {
        let preferences = PlayerWindowGeometryPreferences.freeform()
        #expect(preferences.size == nil)
        #expect(preferences.minimumSize == PlayerCinematicChromePolicy.appleEnvironmentWindowMinimumSize)
        #expect(preferences.maximumSize == PlayerCinematicChromePolicy.appleEnvironmentWindowMaximumSize)
    }

    @Test func productionFreeformPathsUseTheVerifiedPreferences() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "private func appleEnvironmentFreeformGeometryPreferences()"))
        let end = try #require(source.range(of: "#endif", range: start.upperBound..<source.endIndex))
        let helper = String(source[start.lowerBound..<end.lowerBound])
        #expect(helper.contains("PlayerWindowGeometryPreferences.freeform()"))
        #expect(!helper.contains("ResizingRestrictions.none"))
        let geometryStart = try #require(source.range(of: "private func applyVisionOSWindowGeometry("))
        let geometry = String(source[geometryStart.lowerBound..<start.lowerBound])
        #expect(geometry.components(separatedBy: "requestGeometryUpdate(appleEnvironmentFreeformGeometryPreferences())").count == 3)
        let completionStart = try #require(source.range(of: "private func completeAppleEnvironmentExpansionIfReached("))
        let failureStart = try #require(source.range(of: "private func failAppleEnvironmentExpansion("))
        let failureEnd = try #require(source.range(of: "private func startPlayerSceneActivation("))
        let completion = String(source[completionStart.lowerBound..<failureStart.lowerBound])
        let failure = String(source[failureStart.lowerBound..<failureEnd.lowerBound])
        #expect(completion.contains("requestGeometryUpdate(appleEnvironmentFreeformGeometryPreferences())"))
        #expect(failure.contains("requestGeometryUpdate(appleEnvironmentFreeformGeometryPreferences())"))
    }
}
#endif
