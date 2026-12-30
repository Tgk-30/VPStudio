#if os(visionOS)
import AVFoundation
import SwiftUI

struct NativeBitmapSubtitleCueRequest<Window: Equatable> {
    private var window: Window?
    private(set) var requestID: UUID?
    private(set) var failureID: UUID?

    func starting(_ next: Window?, retrying failureToRetry: UUID? = nil) -> Self? {
        if let failureToRetry {
            // The menu's action is for one failed cue. It cannot repeat a
            // pending read or apply to a new cue after the clock moved.
            guard failureID == failureToRetry, next != nil, next == window else { return nil }
        } else {
            guard next != window else { return nil }
        }
        var started = Self()
        started.window = next
        started.requestID = next.map { _ in UUID() }
        return started
    }

    mutating func recordFailure(for request: UUID) {
        if requestID == request { failureID = request }
    }
}

@MainActor @Observable
final class NativeBitmapSubtitlePresentation {
    typealias Track = NativeMediaRemuxProducer.Track
    typealias Window = NativeMediaVODSession.BitmapSubtitleWindow

    private(set) var track: Track?
    private(set) var display: NativePGSDisplaySet?
    var failedCueRequest: UUID? { cueRequest.failureID }
    var didFail: Bool { failedCueRequest != nil }
    private var cueRequest = NativeBitmapSubtitleCueRequest<Window>()
    @ObservationIgnored private weak var item: NativeMediaVODPlayerItem?
    @ObservationIgnored private var pending: Task<Void, Never>?

    func selectedTrack(in currentItem: AVPlayerItem?) -> Track? {
        guard let track, let item, item === currentItem else { return nil }
        return track
    }

    func select(_ track: Track, item: NativeMediaVODPlayerItem) {
        guard selectedTrack(in: item) != track else { return }
        suspend()
        self.item = item
        self.track = track
    }

    func reset() {
        suspend()
        item = nil
        track = nil
    }

    func suspend() {
        pending?.cancel()
        pending = nil
        cueRequest = .init()
        display = nil
    }

    func refresh(player: AVPlayer, retrying failedRequest: UUID? = nil) {
        guard let item, player.currentItem === item, let track else { return }
        let session = item.nativeMediaSession
        let next = session.bitmapSubtitleWindow(track: track.index, at: player.currentTime().seconds)
        guard let started = cueRequest.starting(next, retrying: failedRequest) else { return }
        cueRequest = started
        pending?.cancel()
        pending = nil
        display = nil
        guard let next, let request = cueRequest.requestID else { return }
        pending = Task { [weak self, weak player, weak item] in
            let result: Result<NativePGSDisplaySet?, Error>
            do { result = .success(try await session.loadBitmapSubtitle(next)) }
            catch { result = .failure(error) }
            guard !Task.isCancelled, let self, let player, let item,
                  player.currentItem === item, self.item === item, self.cueRequest.requestID == request else { return }
            self.pending = nil
            let time = player.currentTime().seconds
            guard time >= next.startTime, time < next.endTime else {
                // A seek can finish before the clock's queued notification.
                // Recompute demand instead of publishing the old display set.
                self.refresh(player: player)
                return
            }
            switch result {
            case let .success(decoded):
                self.display = decoded
            case .failure:
                self.cueRequest.recordFailure(for: request)
                PlaybackTrace.emit("native bitmap subtitle display unavailable")
            }
        }
    }
}

struct NativeBitmapSubtitleRetryNotice: View {
    let onRetry: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.tight) {
                message.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                retryButton.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                message
                retryButton
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var message: some View {
        Label("This subtitle didn’t load", systemImage: "exclamationmark.circle")
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var retryButton: some View {
        Button(action: onRetry) {
            Label("Retry Subtitle", systemImage: "arrow.clockwise")
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: VPSpace.minTapTarget)
        }
        .buttonStyle(.bordered)
        .accessibilityHint("Retries the current image subtitle without changing playback.")
        .accessibilityIdentifier("player.subtitles.bitmap.retry")
    }
}

extension NativeMediaRemuxProducer.Track {
    var bitmapSubtitlePreference: PlayerTitlePreferences.Track {
        .init(name: PlayerTrackNamePolicy.displayName(title ?? "", language: language), language: language,
              declaredRole: isForced ? .forced : isAccessibilityCaption ? .sdh : nil)
    }
}

struct NativeBitmapSubtitleOverlay: View {
    let display: NativePGSDisplaySet
    let videoAspectRatio: CGFloat?
    let fillsVideoSurface: Bool
    let topControlInset: CGFloat
    let bottomControlInset: CGFloat
    var pictureFraming = PlayerPictureFraming.fit

    var body: some View {
        BitmapCaptionOverlay(regions: display.regions.map { region in
            .init(image: Image(decorative: region.image, scale: 1),
                  size: CGSize(width: region.image.width, height: region.image.height),
                  origin: region.origin, canvas: display.canvas)
        }, videoAspectRatio: videoAspectRatio, fillsVideoSurface: fillsVideoSurface,
        topControlInset: topControlInset, bottomControlInset: bottomControlInset, pictureFraming: pictureFraming)
    }
}
#endif
