import SwiftUI

/// Viewing → 3D. A second view cannot be reconstructed by splitting
/// the compatible 2D picture into left and right halves.
struct PlayerBaseViewNotice: View {
    let isPlayingBaseView: Bool
    var reason: NativeMVCFallback? = nil

    var body: some View {
        if isPlayingBaseView {
            Label((reason ?? .unsupported).explanation, systemImage: "rectangle")
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("player.video.baseView")
        }
    }
}
