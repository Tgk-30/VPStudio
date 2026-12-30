import Foundation
import Testing
@testable import VPStudio

@Suite("Native immersion style teardown")
struct NativeImmersionStylePolicyTests {
    @Test func sceneSelectionReadsLiveExpansionInsteadOfCapturingItsLaunchValue() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/App/VPStudioApp.swift"), encoding: .utf8)
        #expect(source.contains("get: { appState.isNativePlayerExpanded ? .progressive : selection.wrappedValue }"))
        #expect(!source.contains("let nativeExpanded = appState.isNativePlayerExpanded"))
        #expect(source.components(separatedBy: "selection: nativeCompatibleImmersionStyle(").count - 1 == 3)
    }

    @Test func collapseDoesNotChangeTheStyleOfAStillOpenSpace() {
        #expect(!NativeImmersionStylePolicy.shouldApplyExpansionChange(isExpanded: false, isAppSpaceOpen: true))
        #expect(NativeImmersionStylePolicy.shouldApplyExpansionChange(isExpanded: true, isAppSpaceOpen: true))
        #expect(NativeImmersionStylePolicy.shouldApplyExpansionChange(isExpanded: true, isAppSpaceOpen: false))
        #expect(NativeImmersionStylePolicy.shouldApplyExpansionChange(isExpanded: false, isAppSpaceOpen: false))
    }
}
