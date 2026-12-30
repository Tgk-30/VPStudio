import AVFoundation
import CoreGraphics
import Foundation
import Observation
import SwiftUI
import UIKit

// VPStudio's own embedded-subtitle model (Stage B, step 2a). It replaces
// KSPlayer's SubtitleInfo / SubtitlePart / SubtitleModel for the native engine,
// and is written fresh rather than copied, so it carries no GPL code.

/// Where a text cue sits on the picture.
struct VPTextPosition: Equatable, Sendable {
    enum Horizontal: Sendable { case leading, center, trailing }
    enum Vertical: Sendable { case top, center, bottom }
    var horizontal: Horizontal = .center
    var vertical: Vertical = .bottom
    var leftMargin: CGFloat = 0
    var rightMargin: CGFloat = 0
    var verticalMargin: CGFloat = 10

    static let standard = VPTextPosition()

    var horizontalAlignment: HorizontalAlignment {
        switch horizontal { case .leading: .leading; case .center: .center; case .trailing: .trailing }
    }

    var verticalAlignment: VerticalAlignment {
        switch vertical { case .top: .top; case .center: .center; case .bottom: .bottom }
    }

    /// Margins apply on the side the cue is anchored to.
    var edgeInsets: EdgeInsets {
        var insets = EdgeInsets()
        if vertical == .bottom { insets.bottom = verticalMargin } else if vertical == .top { insets.top = verticalMargin }
        if horizontal == .leading { insets.leading = leftMargin }
        if horizontal == .trailing { insets.trailing = rightMargin }
        return insets
    }
}

/// One cue on screen: text, or a bitmap placed on its authored canvas.
struct VPSubtitlePart: Equatable, @unchecked Sendable {
    let start: TimeInterval
    let end: TimeInterval
    var text: NSAttributedString?
    var image: CGImage?
    var textPosition: VPTextPosition?
    /// Bitmap top-left in canvas pixels.
    var origin: CGPoint = .zero
    var bitmapCanvasSize: CGSize?

    func isActive(at time: TimeInterval) -> Bool { start <= time && time < end }

    static func == (a: Self, b: Self) -> Bool {
        a.start == b.start && a.end == b.end && a.text?.string == b.text?.string
            && a.image === b.image && a.textPosition == b.textPosition && a.origin == b.origin && a.bitmapCanvasSize == b.bitmapCanvasSize
    }
}

/// An embedded subtitle track the model can show.
@MainActor
protocol VPSubtitleTrack: AnyObject {
    var subtitleID: String { get }
    var name: String { get }
    var languageCode: String? { get }
    var isImageSubtitle: Bool { get }
    var isForced: Bool { get }
    /// Cues active at `time`, in source time (the model applies the delay).
    func parts(at time: TimeInterval) -> [VPSubtitlePart]
}

extension PlayerSubtitleSyncPolicy {
    /// Every session track retains its decoded cues, including PGS and DVD display sets.
    @MainActor static func embeddedDelay(offsetSeconds: TimeInterval, track: (any VPSubtitleTrack)?) -> TimeInterval {
        embeddedDelay(offsetSeconds: offsetSeconds, isTextTrack: track?.isImageSubtitle == false,
                      isSeekablePGS: track?.isImageSubtitle == true)
    }
}

/// The selected track, its timing offset and the cues on screen now.
@MainActor
@Observable
final class VPSubtitleModel {
    /// Upper bounds for one frame, so a broken file can't flood the overlay.
    static let maximumActiveCues = 64
    static let maximumActiveCharacters = 2_000

    private(set) var tracks: [any VPSubtitleTrack] = []
    @ObservationIgnored var onSelectionChanged: ((Bool) -> Void)?
    private(set) var selected: (any VPSubtitleTrack)? {
        didSet { onSelectionChanged?(selected != nil || secondTrack != nil) }
    }
    private(set) var secondTrack: (any VPSubtitleTrack)? {
        didSet { onSelectionChanged?(selected != nil || secondTrack != nil) }
    }

    func selectSecond(_ track: (any VPSubtitleTrack)?) {
        if let track {
            guard !track.isImageSubtitle, track !== selected, tracks.contains(where: { $0 === track }) else { return }
        }
        if secondTrack !== track { secondTrack = track }
    }

    func secondText(offset: TimeInterval) -> String? {
        guard let secondTrack, !secondTrack.isImageSubtitle, let lastTime else { return nil }
        let delay = PlayerSubtitleSyncPolicy.embeddedDelay(offsetSeconds: offset, track: secondTrack)
        let parts = Self.bounded(secondTrack.parts(at: lastTime - delay))
        let text = parts.compactMap { $0.image == nil ? $0.text?.string : nil }.joined(separator: "\n")
        return text.isEmpty ? nil : text
    }
    private(set) var parts: [VPSubtitlePart] = []
    /// Positive seconds show cues later.
    var delay: TimeInterval = 0 {
        didSet { if delay != oldValue, let lastTime { update(at: lastTime) } }
    }
    private var lastTime: TimeInterval?

    func setTracks(_ tracks: [any VPSubtitleTrack]) {
        self.tracks = tracks
        if let secondTrack, !tracks.contains(where: { $0 === secondTrack }) { selectSecond(nil) }
        if let selected, !tracks.contains(where: { $0 === selected }) { select(nil) }
    }

    /// Choosing another track never keeps the previous track's line on screen.
    func select(_ track: (any VPSubtitleTrack)?) {
        if let track, track === selected { return }
        if let track, track === secondTrack || track.isImageSubtitle { selectSecond(nil) }
        selected = track
        parts = []
        if let lastTime { update(at: lastTime) }
    }

    /// Refreshes the cues for the playback clock. Returns true when what's on
    /// screen changed.
    @discardableResult
    func update(at time: TimeInterval) -> Bool {
        guard time.isFinite, time >= 0 else { return false }
        lastTime = time
        let next = selected.map { Self.bounded($0.parts(at: time - delay).map { $0.shifted(by: delay) }) } ?? []
        guard next != parts else { return false }
        parts = next
        return true
    }

    func reset() {
        tracks = []
        secondTrack = nil
        selected = nil
        parts = []
        lastTime = nil
        delay = 0
    }

    static func bounded(_ parts: [VPSubtitlePart]) -> [VPSubtitlePart] {
        var remaining = maximumActiveCharacters
        var result: [VPSubtitlePart] = []
        for part in parts.prefix(maximumActiveCues) {
            if let text = part.text {
                guard remaining > 0 else { break }
                if text.length > remaining {
                    let cut = (text.string as NSString).rangeOfComposedCharacterSequence(at: remaining).location
                    var trimmed = part
                    trimmed.text = text.attributedSubstring(from: NSRange(location: 0, length: cut))
                    result.append(trimmed)
                    remaining = 0
                    continue
                }
                remaining -= text.length
            }
            result.append(part)
        }
        return result
    }
}

private extension VPSubtitlePart {
    func shifted(by delay: TimeInterval) -> VPSubtitlePart {
        guard delay != 0 else { return self }
        return VPSubtitlePart(start: start + delay, end: end + delay, text: text, image: image,
                              textPosition: textPosition, origin: origin, bitmapCanvasSize: bitmapCanvasSize)
    }
}

/// The native engine's embedded tracks, read straight from its cue stores.
@MainActor
final class NativeSubtitleTrack: VPSubtitleTrack, VPPlaybackTrack {
    private let source: NativeEngineSubtitleTrack
    /// The container's default or forced track; the one shown when the
    /// viewer has no saved choice. Every track keeps decoding either way.
    var isEnabled: Bool

    init(_ source: NativeEngineSubtitleTrack) {
        self.source = source
        isEnabled = source.isDefault || source.isForced
    }

    var trackID: Int32 { source.index }
    var trackStreamCount: Int? { source.trackStreamCount }
    var codecName: String { source.codec }
    var subtitleID: String { "native-\(source.index)" }
    var name: String { source.title ?? source.language ?? source.codec }
    var description: String { name }
    var languageCode: String? { source.language }
    var isImageSubtitle: Bool { source.isBitmap }
    var isForced: Bool { source.isForced }
    var mediaType: AVMediaType { .subtitle }
    var sourceChannelCount: Int? { nil }

    func parts(at time: TimeInterval) -> [VPSubtitlePart] {
        let script = source.codec == "ass" || source.codec == "ssa"
        return parts(at: time, overrideStyle: script && PlayerSubtitleStyleOverride.isEnabled)
    }

    func parts(at time: TimeInterval, overrideStyle: Bool) -> [VPSubtitlePart] {
        source.cues(at: time).map { cue in
            VPSubtitlePart(start: cue.start, end: cue.end, text: cue.text.map { NSAttributedString(string: $0) },
                           image: cue.image, textPosition: overrideStyle ? nil : cue.textPosition,
                           origin: cue.frame?.origin ?? .zero,
                           bitmapCanvasSize: cue.canvas)
        }
    }
}
