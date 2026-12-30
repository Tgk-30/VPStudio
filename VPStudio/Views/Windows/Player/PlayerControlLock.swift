import SwiftUI

enum PlayerControlLockPolicy {
    static func canLock(playbackState: PlayerPlaybackState, hasPlayedOnce: Bool,
                        hasEnded: Bool, isScrubbing: Bool) -> Bool {
        playbackState == .playing && hasPlayedOnce && !hasEnded && !isScrubbing
    }

    static func showsDock(isShowingControls: Bool, isLocked: Bool) -> Bool {
        isShowingControls && !isLocked
    }
}

/// Only this small control remains actionable while windowed transport is locked.
struct PlayerControlUnlockButton: View {
    let onUnlock: () -> Void

    var body: some View {
        Button(action: onUnlock) {
            Label("Unlock", systemImage: "lock.fill")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.black.opacity(0.82), in: VPPillShape())
                .overlay { VPPillShape().strokeBorder(.white.opacity(0.25), lineWidth: 1) }
                .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Unlock Playback Controls")
        .accessibilityHint("Shows the playback controls without changing the video.")
        .accessibilityIdentifier("player.controls.unlock")
        .keyboardShortcut(.escape, modifiers: [])
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
    }
}
