import SwiftUI

/// YAWF Stream's "Default volume": the volume a newly opened player starts
/// at (0–100%, 0 starts muted). VPStudio keeps its existing behaviour, the
/// last volume used, unless a start volume is set. The in-player slider stays
/// separate: changing it during playback never changes this setting.
enum PlayerStartVolume {
    static let storageKey = "player.output.startVolume"
    /// Stored when no start volume is set.
    static let lastUsed = -1
    static let step = 5

    static func storedValue(_ defaults: UserDefaults = .standard) -> Int {
        defaults.object(forKey: storageKey) as? Int ?? lastUsed
    }

    static func percent(from stored: Int) -> Int? {
        (0...100).contains(stored) ? stored : nil
    }

    /// The output a new player opens with. A set start volume replaces the
    /// remembered level for this player; "last used" leaves it untouched.
    static func openingPreference(stored: Int, current: PlayerOutputPreference) -> PlayerOutputPreference {
        guard let percent = percent(from: stored) else { return current }
        return current.settingVolume(Float(percent) / 100)
    }

    static func stored(percent: Double) -> Int {
        guard percent.isFinite else { return lastUsed }
        let snapped = (percent / Double(step)).rounded() * Double(step)
        return Int(min(100, max(0, snapped)))
    }

    static func summary(stored: Int) -> String {
        guard let percent = percent(from: stored) else { return "New players start at the last volume you used." }
        return percent == 0 ? "New players start muted." : "New players start at \(percent)%."
    }
}

/// Settings → Player → Playback. Saved on this device.
struct PlayerStartVolumeSetting: View {
    @AppStorage(PlayerStartVolume.storageKey) private var stored = PlayerStartVolume.lastUsed

    var body: some View {
        let percent = PlayerStartVolume.percent(from: stored)
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Text("Default Volume").font(VPFont.bodyEmphasis)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Toggle("Use Last Volume", isOn: Binding(
                get: { percent == nil },
                set: { stored = $0 ? PlayerStartVolume.lastUsed : 100 }
            ))
            .accessibilityIdentifier("settings.playback.startVolume.lastUsed")
            if let percent {
                HStack(spacing: VPSpace.tight) {
                    Image(systemName: "speaker.fill").foregroundStyle(VPColor.textSecondary)
                        .accessibilityHidden(true)
                    Slider(value: Binding(get: { Double(percent) },
                                          set: { stored = PlayerStartVolume.stored(percent: $0) }),
                           in: 0...100, step: Double(PlayerStartVolume.step))
                        .accessibilityLabel("Default volume")
                        .accessibilityValue("\(percent) percent")
                        .accessibilityIdentifier("settings.playback.startVolume.level")
                    Image(systemName: "speaker.wave.3.fill").foregroundStyle(VPColor.textSecondary)
                        .accessibilityHidden(true)
                    Text("\(percent)%")
                        .font(.body.monospacedDigit())
                        .frame(minWidth: 52, alignment: .trailing)
                        .accessibilityHidden(true)
                }
            }
            Text(PlayerStartVolume.summary(stored: stored))
                .font(.callout).foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
