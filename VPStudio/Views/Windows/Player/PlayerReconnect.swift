import SwiftUI

/// A film that has played, while it is closed and opened again at the same
/// place because its connection dropped or it stalled. The viewer keeps the
/// last picture until the first new one; the opening card belongs to a film
/// that has not played.
struct PlayerReconnect {
    /// Where the film goes on, also when the viewer pauses meanwhile.
    let position: TimeInterval
    let playbackMode: PlayerPlaybackMode?
    /// The file, whatever link it is opened through.
    let file: String
    /// The closed session whose last picture is still on screen; nil from the
    /// first new picture on. Its own layer keeps the picture, so nothing is
    /// copied or converted: HDR stays as it was.
    private(set) var heldSession: VPPlaybackSession?
    /// How that picture was laid out as 3D. The closed session no longer tells.
    let stereoDepth: Bool
    let stereoEyeAspect: Float?

    init(position: TimeInterval, playbackMode: PlayerPlaybackMode?, file: String, session: VPPlaybackSession,
         stereoDepth: Bool = false, stereoEyeAspect: Float? = nil) {
        self.position = position
        self.playbackMode = playbackMode
        self.file = file
        heldSession = session
        self.stereoDepth = stereoDepth
        self.stereoEyeAspect = stereoEyeAspect
    }

    mutating func newPictureShown() { heldSession = nil }

    /// After this long without a new picture the mark also offers Close. The
    /// reconnect ends by itself in the failure screen: a new link may take
    /// `PlayerViewStatePolicy.streamLinkRecoveryDeadlineSeconds`, the opening
    /// after it `KSPlayerEngine.timeout(for:)`.
    static let closeOfferDelay: Duration = .seconds(8)
    static let title = "Reconnecting…"
    /// Why a control can't act meanwhile, for VoiceOver.
    static let reason = String(localized: "Reconnecting")

    /// The mark stays past the first new picture until the film plays: a link
    /// that stalls between the two would leave a still picture and no word.
    static func showsMark(holdsPicture: Bool, state: PlayerPlaybackState, playRequested: Bool) -> Bool {
        playRequested && (holdsPicture || state == .buffering)
    }
}

/// One session's picture surface, by the session it belongs to.
struct PlayerSurfaceSession: Identifiable {
    let session: VPPlaybackSession
    var id: ObjectIdentifier { ObjectIdentifier(session) }
}

/// The mark over the held picture, where the buffering mark sits.
struct PlayerReconnectStatus: View {
    let topInset: CGFloat
    let bottomInset: CGFloat
    let onClose: () -> Void
    @State private var offersClose = false

    var body: some View {
        VStack(spacing: 14) {
            InlineLoadingStatusView(title: PlayerReconnect.title, usesVideoContrast: true)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(PlayerReconnect.title)
                .accessibilityIdentifier("player.reconnecting")
                .allowsHitTesting(false)
            if offersClose {
                Button("Close", action: onClose)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .accessibilityIdentifier("player.reconnecting.close")
            }
        }
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, 24)
        .padding(.top, topInset)
        .padding(.bottom, bottomInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .task {
            // Once: the mark itself is only read when the viewer looks at it.
            AccessibilityNotification.Announcement(PlayerReconnect.title).post()
            try? await Task.sleep(for: PlayerReconnect.closeOfferDelay)
            if !Task.isCancelled { offersClose = true }
        }
    }
}
