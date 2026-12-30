import SwiftUI

enum PlayerDeinterlacingMode: String, CaseIterable, Sendable {
    case auto, off

    static let preferenceKey = "player.deinterlacing"

    static func saved(in defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: preferenceKey).flatMap(Self.init(rawValue:)) ?? .auto
    }
}

/// Sampled when opening a video; switching field cadence mid-GOP would
/// invalidate already-queued display timestamps.
struct PlayerDeinterlacingChoice: View {
    @Binding var selection: PlayerDeinterlacingMode

    var body: some View {
        Picker("Deinterlacing", selection: $selection) {
            Text("Auto").tag(PlayerDeinterlacingMode.auto)
            Text("Off").tag(PlayerDeinterlacingMode.off)
        }
        .accessibilityHint("Applies when you next open a video in VPStudio Player.")
    }
}
