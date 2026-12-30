#if os(visionOS)
import AVKit
import CoreMedia
import SwiftUI

/// A trial, off by default: asks the display to follow a film of 23.976 or 24 pictures a second.
/// The system decides, and says nothing about it; `ticks/s` in the trace shows the display's rate.
struct DisplayRateWish: Equatable {
    static let preferenceKey = "player.displayRateTrial"

    let rate: Double
    /// A new film asks again, also at the same rate.
    let film: UUID

    /// What matters now. A pause and the viewer's speed do not: the display would switch back and forth.
    struct Moment {
        var player: PlayerEngineKind?
        var hasPicture = false
        var isOver = false
        var isAway = false
        /// Pictures a second as the file states them; nil when it does not say.
        var statedRate: Double?
        var film: UUID
        /// How the picture is shown. 3D stays out of the trial: what a change of the display does to it is not known.
        var stereoMode = VPPlayerEngine.StereoMode.mono
    }

    /// Nil: the display is left alone. Off, not even the film is looked at.
    static func now(isOn: Bool, _ moment: @autoclosure () -> Moment) -> Self? {
        guard isOn else { return nil }
        let moment = moment()
        guard moment.player == .ksPlayer, moment.hasPicture, !moment.isOver, !moment.isAway,
              moment.stereoMode == .mono, let rate = filmRate(moment.statedRate) else { return nil }
        return .init(rate: rate, film: moment.film)
    }

    /// The two are 0.1 % apart. A stated 23.98 means 23.976.
    static func filmRate(_ stated: Double?) -> Double? {
        guard let stated else { return nil }
        return [24_000.0 / 1_001, 24].first { abs(stated / $0 - 1) < 0.000_4 }
    }
}

struct DisplayRateRequester: UIViewRepresentable {
    let wish: DisplayRateWish?
    let format: @MainActor () -> CMFormatDescription?

    func makeUIView(context: Context) -> DisplayRateRequestView { DisplayRateRequestView() }
    func updateUIView(_ view: DisplayRateRequestView, context: Context) { view.want(wish, format: format) }
    static func dismantleUIView(_ view: DisplayRateRequestView, coordinator: ()) { view.want(nil) { nil } }
}

/// Makes the request on the window it is in, and takes it back from that window. The player shares its window
/// with browsing, so none may stay behind.
final class DisplayRateRequestView: UIView {
    /// Hands the request (nil: none) to a window's display and says whether the system would follow one. Tests put a stand-in here.
    var ask: @MainActor (UIWindow, DisplayRateWish?, CMFormatDescription?) -> Bool = { window, wish, format in
        let display = window.avDisplayManager
        display.preferredDisplayCriteria = if let wish, let format {
            AVDisplayCriteria(refreshRate: Float(wish.rate), formatDescription: format)
        } else { nil }
        return display.isDisplayCriteriaMatchingEnabled
    }
    var say: @MainActor (String) -> Void = { PlaybackTrace.emit($0) }

    private var wish: DisplayRateWish?
    private var format: @MainActor () -> CMFormatDescription? = { nil }
    private var asked: DisplayRateWish?
    private weak var askedWindow: UIWindow?

    func want(_ wish: DisplayRateWish?, format: @escaping @MainActor () -> CMFormatDescription?) {
        (self.wish, self.format) = (wish, format)
        settle()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        settle()
    }

    private func settle() {
        if asked != nil, asked != wish || askedWindow !== window {
            asked = nil
            if let askedWindow { report("none", ask(askedWindow, nil, nil)) }
        }
        // The request takes a plain video format only. 3D is kept out by the rule: its pictures are plain video here too.
        guard asked == nil, let window, let wish, let format = format(),
              CMFormatDescriptionGetMediaType(format) == kCMMediaType_Video else { return }
        (asked, askedWindow) = (wish, window)
        report(String(format: "%.3f", wish.rate), ask(window, wish, format))
    }

    private func report(_ rate: String, _ matching: Bool) {
        say("display request rate=\(rate) matching=\(matching ? "yes" : "no")")
    }
}
#endif
