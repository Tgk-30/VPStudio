#if os(visionOS)
import RealityKit

@MainActor
enum ImmersiveControlsAttachment {
    static func synchronize(_ panel: Entity?, under anchor: Entity) {
        // The controls can first appear long after RealityView's make closure.
        // Reconcile the dedicated anchor in update without repositioning a
        // panel already mounted there.
        if let panel, panel.parent === anchor, anchor.children.count == 1 { return }
        if panel == nil, anchor.children.isEmpty { return }
        for child in Array(anchor.children) where child !== panel {
            child.removeFromParent()
        }
        guard let panel, panel.parent !== anchor else { return }
        panel.position = SIMD3<Float>(0, -0.15, -1.5)
        anchor.addChild(panel)
    }
}
#endif
