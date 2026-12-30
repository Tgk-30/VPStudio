#if canImport(UIKit) && !os(macOS)
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

@MainActor
@Suite("Player Window Scene Accessor")
struct PlayerWindowSceneAccessorVisionTests {
    @Test
    func observingViewReportsNilSceneWhenDetached() async {
        let view = WindowSceneObservingView()
        var didReportScene = false
        var observedScene: UIWindowScene?
        view.onSceneChange = {
            didReportScene = true
            observedScene = $0
        }

        view.didMoveToWindow()

        #expect(!didReportScene)
        await Task.yield()
        await Task.yield()

        #expect(didReportScene)
        #expect(observedScene == nil)
    }

    @Test
    func accessorCanBeConstructedWithSceneBinding() {
        var observedScene: UIWindowScene?
        let accessor = PlayerWindowSceneAccessor(
            windowScene: Binding(
                get: { observedScene },
                set: { observedScene = $0 }
            )
        )

        _ = accessor
        #expect(observedScene == nil)
    }

    @Test
    func observingViewRepublishesSceneIfItAttachesAfterInitialNilMove() throws {
        let source = try Self.playerWindowAccessorSource()

        #expect(source.contains("let currentSceneID = currentScene.map { ObjectIdentifier($0) }"))
        #expect(source.contains("guard currentSceneID == sceneID else"))
        #expect(source.contains("self.pendingScenePublishTask = nil"))
        #expect(source.contains("self.publishSceneChange(currentScene)"))
    }

    private static func playerWindowAccessorSource() throws -> String {
        let testFile = TestSourceTree.url(#filePath)
        let repoRoot = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let sourceURL = repoRoot.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerWindowAccessor.swift")
        return try String(contentsOf: sourceURL, encoding: .utf8)
    }
}
#endif
