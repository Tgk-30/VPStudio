#if os(visionOS)
import Foundation
import Testing
@testable import VPStudio

/// Source-scan pins guarding the RealityKit per-frame churn fixes (Cluster A of
/// the immersive perf audit): head-tracker idle-start, the Cinema backdrop
/// material rebuild guard, and the tap-catcher collision-shape cache. These pin
/// the *shape* of the fix so a future refactor can't silently reintroduce the
/// 60 Hz allocation churn that drove the watchdog-kill / lag reports.
@Suite("Immersive per-frame churn guards")
struct ImmersivePerfChurnGuardTests {

    private static let hdriPath = "VPStudio/Views/Immersive/HDRISkyboxEnvironment.swift"
    private static let customPath = "VPStudio/Views/Immersive/CustomEnvironmentView.swift"
    private static let cinemaPath = "VPStudio/Views/Immersive/Cinema/CinemaImmersiveContent.swift"

    // MARK: - Idle-start (Fix 1)

    @Test("Every immersive view enters idle poll cadence before starting the tracker")
    func idleIsSetBeforeStartInOnAppear() throws {
        for path in [Self.hdriPath, Self.customPath, Self.cinemaPath] {
            let source = try Self.source(of: path)
            let onAppear = try Self.onAppearBlock(in: source)
            guard let idleRange = onAppear.range(of: "headTracker.isIdle = !isShowingImmersiveControls"),
                  let startRange = onAppear.range(of: "headTracker.start()") else {
                Issue.record("\(path) onAppear must set isIdle from control visibility before start()")
                continue
            }
            #expect(idleRange.lowerBound < startRange.lowerBound,
                    "\(path) must set headTracker.isIdle before headTracker.start()")
        }
    }

    @Test("Idle flag is still toggled with control visibility on tap")
    func idleIsToggledWithControls() throws {
        for path in [Self.hdriPath, Self.customPath, Self.cinemaPath] {
            let source = try Self.source(of: path)
            #expect(source.contains("headTracker.isIdle = !isShowingImmersiveControls"))
            #expect(source.contains("headTracker.isIdle = true"))
        }
    }

    // MARK: - Cinema backdrop rebuild guard (Fix 2)

    @Test("Cinema rebuilds the backdrop material only when visibility or darkness changed")
    func backdropMaterialRebuildIsGuarded() throws {
        let source = try Self.source(of: Self.cinemaPath)
        let updateSphere = try Self.section(
            from: "private func updateSphere() {",
            to: "private func updateLights() {",
            in: source
        )
        #expect(updateSphere.contains("scene.lastBackdropVisible"))
        #expect(updateSphere.contains("let visibilityChanged = shouldShow != scene.lastBackdropVisible"))
        #expect(updateSphere.contains("let darknessChanged = effectiveDarkness != scene.lastEnvironmentDarkness"))

        // The allocating material rebuild must be gated on an actual change.
        guard let guardRange = updateSphere.range(of: "if shouldShow && (visibilityChanged || darknessChanged)"),
              let rebuildRange = updateSphere.range(of: "backdrop.model?.materials = [Self.makeBackdropMaterial(opacity: opacity)]") else {
            Issue.record("Cinema updateSphere must gate the backdrop material rebuild on a change")
            return
        }
        #expect(guardRange.lowerBound < rebuildRange.lowerBound)
    }

    // MARK: - Tap-catcher shape cache (Fix 3)

    @Test("Cinema regenerates the tap-catcher shape only when the screen size changes")
    func cinemaTapCatcherShapeIsCached() throws {
        let source = try Self.source(of: Self.cinemaPath)
        let updateTapCatcher = try Self.section(
            from: "private func updateTapCatcher(_ tapCatcher: Entity, for screen: Entity) {",
            to: "private func scheduleAutoDismiss() {",
            in: source
        )
        #expect(updateTapCatcher.contains("if screenSize != scene.lastTapCatcherSize || scene.tapCatcherShape == nil {"))
        #expect(updateTapCatcher.contains("scene.tapCatcherShape = shape"))
        // The CollisionComponent creation must live inside the regenerate guard,
        // not run unconditionally every frame.
        guard let guardRange = updateTapCatcher.range(of: "scene.tapCatcherShape == nil {"),
              let collisionRange = updateTapCatcher.range(of: "CollisionComponent(shapes: [shape], mode: .trigger, filter: .default)") else {
            Issue.record("Cinema tap-catcher CollisionComponent must sit inside the cache guard")
            return
        }
        #expect(guardRange.lowerBound < collisionRange.lowerBound)
    }

    @Test("HDRI regenerates the tap-catcher shape only when driving dimensions change")
    func hdriTapCatcherShapeIsCached() throws {
        let source = try Self.source(of: Self.hdriPath)
        let updateTapCatcher = try Self.section(
            from: "private func updateTapCatcher(_ tapCatcher: Entity, for screen: Entity, width: Float, height: Float) {",
            to: "// MARK: - Auto-Dismiss",
            in: source
        )
        #expect(updateTapCatcher.contains("renderState.tapCatcherShape = tapShape"))
        #expect(updateTapCatcher.contains("width != renderState.lastTapCatcherWidth"))
        #expect(updateTapCatcher.contains("height != renderState.lastTapCatcherHeight"))
        guard let guardRange = updateTapCatcher.range(of: "renderState.tapCatcherShape == nil {"),
              let collisionRange = updateTapCatcher.range(of: "tapCatcher.components.set(CollisionComponent(shapes: [tapShape], mode: .trigger, filter: .default))") else {
            Issue.record("HDRI tap-catcher CollisionComponent must sit inside the cache guard")
            return
        }
        #expect(guardRange.lowerBound < collisionRange.lowerBound)
    }

    // MARK: - Helpers

    private static func source(of relativePath: String) throws -> String {
        let root = TestSourceTree.url(#filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
    }

    private static func onAppearBlock(in source: String) throws -> String {
        try section(from: ".onAppear {", to: ".onDisappear {", in: source)
    }

    private static func section(from startToken: String, to endToken: String, in source: String) throws -> String {
        guard let start = source.range(of: startToken),
              let end = source.range(of: endToken, range: start.upperBound..<source.endIndex) else {
            throw SectionError.tokensNotFound(startToken, endToken)
        }
        return String(source[start.lowerBound..<end.lowerBound])
    }

    private enum SectionError: Error {
        case tokensNotFound(String, String)
    }
}
#endif
