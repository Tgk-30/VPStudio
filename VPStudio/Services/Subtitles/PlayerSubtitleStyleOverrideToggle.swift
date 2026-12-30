import SwiftUI

enum PlayerSubtitleStyleOverride {
    static let preferenceKey = "player.subtitles.overrideScriptStyle"
    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: preferenceKey) }
}

struct PlayerSubtitleStyleOverrideToggle: View {
    @Binding var isOn: Bool

    var body: some View {
        Toggle("Use My Style for ASS and SSA", isOn: $isOn)
            .accessibilityHint("Use your caption style and position instead of the subtitle file’s.")
    }
}
