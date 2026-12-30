import AVFoundation
import Testing

/// Configure both output guards before even attaching the item. Never change
/// system volume. Muting does not qualify an audio fixture for simulator QA.
@MainActor
func silentFixturePlayer(_ item: AVPlayerItem) -> AVPlayer {
    let player = AVPlayer()
    player.isMuted = true
    player.volume = 0
    guard player.isMuted, player.volume == 0 else {
        Issue.record("Refusing to attach a fixture without both audio safeguards")
        return player
    }
    player.replaceCurrentItem(with: item)
    return player
}
