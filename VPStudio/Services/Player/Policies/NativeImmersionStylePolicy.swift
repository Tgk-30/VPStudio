enum NativeImmersionStylePolicy {
    /// A native collapse exits the app space. Do not turn its portal into Full
    /// immersion while AVKit and SwiftUI are still destroying those scenes.
    static func shouldApplyExpansionChange(isExpanded: Bool, isAppSpaceOpen: Bool) -> Bool {
        isExpanded || !isAppSpaceOpen
    }
}
