import AVFoundation
import CoreMedia
import Foundation

/// Measures the sound VPStudio Player hands the audio renderer, for the
/// playback trace. Static on the headset can't be heard from a desk: this says
/// whether the samples going in are already damaged (clipping, jumps or gaps
/// between buffers, bad values) or whether the renderer ran short of them.
/// If every figure is clean, the fault is after the hand-over.
///
/// `note` runs on the audio feed queue; `takeReport` on the main thread.
final class NativeEngineAudioProbe: @unchecked Sendable {
    struct Window: Equatable {
        var buffers = 0, frames = 0, channels = 0, rate = 0
        /// Largest absolute sample, and how many samples were beyond full scale.
        var peak: Float = 0, over = 0
        var nonFinite = 0
        /// Buffers that didn't start where the previous one ended, and the
        /// largest such gap (+) or overlap (−) in frames.
        var gaps = 0, largestGap = 0
        /// Joins where a channel jumped by more than half of full scale from
        /// the previous buffer's last sample: an audible click.
        var jumps = 0
        /// Buffers with no sound at all.
        var silent = 0
        /// Times the renderer wanted more and the queue was empty.
        var starved = 0
        var compressed = 0
        /// Times the engine stopped the clock to wait for more sound.
        var holds = 0
        /// Least and most sound the renderer held ahead of the clock (seconds).
        var leastLead = Double.infinity, mostLead = -Double.infinity
        /// Buffers the decoder limited to full scale, and the loudest sample
        /// it saw before limiting.
        var limited = 0
        var sourcePeak: Float = 0
        /// Pictures handed to the window's renderer, without hidden ones.
        var pictures = 0
        /// Times the system threw away sound it had already been given.
        var emptied = 0
        /// Looks at which the film's clock had not moved with real time though
        /// nobody had stopped it, and the largest difference in seconds
        /// (+ ahead, − behind).
        var stumbles = 0, worstStumble = 0.0
    }

    private let lock = NSLock()
    private var window = Window()
    private var previousEnd: (sample: Int64, rate: Int)?
    private var previousLast: [Float] = []
    private var previousPictures = 0
    private var windowStart = ProcessInfo.processInfo.systemUptime

    func reset() {
        lock.withLock {
            window = Window(); previousEnd = nil; previousLast = []
            windowStart = ProcessInfo.processInfo.systemUptime
        }
    }

    /// A flush (seek, refill) restarts the sound: the next buffer isn't a join.
    func resetJoin() { lock.withLock { previousEnd = nil; previousLast = [] } }

    func noteStarved() { lock.withLock { window.starved += 1 } }

    func noteHold() { lock.withLock { window.holds += 1 } }

    func noteEmptied() { lock.withLock { window.emptied += 1 } }

    func noteStumble(_ seconds: Double) {
        lock.withLock {
            window.stumbles += 1
            if abs(seconds) > abs(window.worstStumble) { window.worstStumble = seconds }
        }
    }

    func noteLead(_ seconds: Double) {
        guard seconds.isFinite else { return }
        lock.withLock {
            window.leastLead = min(window.leastLead, seconds)
            window.mostLead = max(window.mostLead, seconds)
        }
    }

    func note(_ buffer: CMSampleBuffer) {
        guard let description = CMSampleBufferGetFormatDescription(buffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee else { return }
        let frames = CMSampleBufferGetNumSamples(buffer)
        guard asbd.mFormatID == kAudioFormatLinearPCM, asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              asbd.mBitsPerChannel == 32, asbd.mChannelsPerFrame > 0, frames > 0,
              let block = CMSampleBufferGetDataBuffer(buffer) else {
            notePacked(buffer, asbd)
            return
        }
        let channels = Int(asbd.mChannelsPerFrame), rate = Int(asbd.mSampleRate)
        var length = 0
        var pointer: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length,
                                          dataPointerOut: &pointer) == kCMBlockBufferNoErr,
              let pointer, length >= frames * channels * 4 else { return }
        let samples = UnsafeRawPointer(pointer).assumingMemoryBound(to: Float.self)
        let count = frames * channels
        var peak: Float = 0, over = 0, nonFinite = 0
        for index in 0..<count {
            let value = samples[index]
            if !value.isFinite { nonFinite += 1; continue }
            let magnitude = abs(value)
            if magnitude > peak { peak = magnitude }
            if magnitude > 1 { over += 1 }
        }
        let time = CMSampleBufferGetPresentationTimeStamp(buffer)
        let start = time.isValid ? CMTimeConvertScale(time, timescale: CMTimeScale(rate), method: .roundHalfAwayFromZero).value : -1
        lock.withLock {
            window.buffers += 1; window.frames += frames; window.channels = channels; window.rate = rate
            window.peak = max(window.peak, peak); window.over += over; window.nonFinite += nonFinite
            if peak == 0 { window.silent += 1 }
            if join(start: start, frames: frames, rate: rate), previousLast.count == channels {
                for channel in 0..<channels where abs(samples[channel] - previousLast[channel]) > 0.5 {
                    window.jumps += 1; break
                }
            }
            previousLast = (0..<channels).map { samples[(frames - 1) * channels + $0] }
        }
    }

    /// Sound passed on still packed has no samples to look at, but each buffer
    /// says when it starts and how long it lasts: a hole shows there.
    private func notePacked(_ buffer: CMSampleBuffer, _ asbd: AudioStreamBasicDescription) {
        let time = CMSampleBufferGetPresentationTimeStamp(buffer), duration = CMSampleBufferGetDuration(buffer)
        let rate = Int(asbd.mSampleRate)
        func samples(_ time: CMTime) -> Int64? {
            time.isNumeric && rate > 0
                ? CMTimeConvertScale(time, timescale: CMTimeScale(rate), method: .roundHalfAwayFromZero).value : nil
        }
        let start = samples(time) ?? -1, frames = Int(samples(duration) ?? 0)
        lock.withLock {
            window.buffers += 1; window.compressed += 1
            window.frames += frames; window.channels = Int(asbd.mChannelsPerFrame); window.rate = rate
            _ = join(start: start, frames: frames, rate: rate)
            previousLast = []
        }
    }

    /// Counts a hole or an overlap before this buffer; true when it starts
    /// exactly where the last one ended. Called under the lock.
    private func join(start: Int64, frames: Int, rate: Int) -> Bool {
        guard start >= 0 else { return false }
        defer { previousEnd = (start + Int64(frames), rate) }
        guard let previousEnd, previousEnd.rate == rate else { return false }
        let gap = Int(start - previousEnd.sample)
        guard gap != 0 else { return true }
        window.gaps += 1
        if abs(gap) > abs(window.largestGap) { window.largestGap = gap }
        return false
    }

    /// One line per `interval`, or nil until it has elapsed (or nothing was fed).
    /// - Parameter pictures: all pictures handed over since the player was made.
    /// - Parameter volume: what the renderer plays at; 0 is muted.
    func takeReport(every interval: TimeInterval = 5, pictures: Int, volume: Float, rendererReady: Bool, rendererFailed: Bool) -> String? {
        lock.withLock {
            let now = ProcessInfo.processInfo.systemUptime
            guard now - windowStart >= interval else { return nil }
            defer { window = Window(); windowStart = now; previousPictures = pictures }
            window.pictures = pictures - previousPictures
            guard window.buffers > 0 || window.starved > 0 || window.holds > 0
                    || window.pictures > 0 || window.emptied > 0 || window.stumbles > 0 else { return nil }
            let limiting = NativeEngineAudioDecoder.takeLimiting()
            window.limited = limiting.buffers
            window.sourcePeak = limiting.peak
            return Self.line(window, seconds: now - windowStart, volume: volume, rendererReady: rendererReady, rendererFailed: rendererFailed)
        }
    }

    /// Short words only: the log sanitizer hides long unbroken tokens.
    static func line(_ w: Window, seconds: TimeInterval, volume: Float, rendererReady: Bool, rendererFailed: Bool) -> String {
        let fed = w.rate > 0 ? Double(w.frames) / Double(w.rate) : 0
        return "audio feed \(String(format: "%.1f", seconds))s: fed=\(String(format: "%.2f", fed))s buffers=\(w.buffers) "
            + "ch=\(w.channels) rate=\(w.rate) peak=\(String(format: "%.3f", w.peak)) over=\(w.over) bad=\(w.nonFinite) "
            + "gaps=\(w.gaps) maxGap=\(w.largestGap) jumps=\(w.jumps) silent=\(w.silent) starved=\(w.starved) "
            + "packed=\(w.compressed) wants=\(rendererReady) failed=\(rendererFailed) "
            + "holds=\(w.holds) lead=\(lead(w.leastLead)) to \(lead(w.mostLead)) "
            + "limited=\(w.limited) loudest=\(String(format: "%.3f", w.sourcePeak)) "
            + "pictures=\(w.pictures) emptied=\(w.emptied) stumbles=\(w.stumbles) worst=\(String(format: "%.0f", w.worstStumble * 1000))ms "
            + "volume=\(String(format: "%.2f", volume))"
    }

    private static func lead(_ seconds: Double) -> String {
        seconds.isFinite ? String(format: "%.2fs", seconds) : "none"
    }

    /// Whether the film's clock keeps step with real time from one look to the
    /// next. The sound renderer drives that clock: if it is disturbed, picture
    /// and sound both skip although the engine stopped nothing.
    struct ClockWatch {
        /// Seconds of difference between two looks that count.
        static let tolerance = 0.005
        /// A clock that was just started is left alone for this long.
        static let settling = 0.5

        private var began: Double?
        private var last: (film: Double, machine: Double)?

        /// The engine started the clock or changed its speed.
        mutating func restart() { began = nil; last = nil }

        /// Both clocks read at the same moment. The difference, if it counts.
        mutating func look(film: Double, machine: Double, rate: Double) -> Double? {
            guard film.isFinite else { return nil }
            defer { last = (film, machine) }
            guard let began else { self.began = machine; return nil }
            guard let last, last.machine - began >= Self.settling else { return nil }
            let off = (film - last.film) - rate * (machine - last.machine)
            return abs(off) > Self.tolerance ? off : nil
        }
    }

    /// The system's own count for the window's renderer: how many pictures were
    /// due, and how many of them it did not show. It answers with running
    /// totals, or with nothing.
    final class ShownPictures: @unchecked Sendable {
        struct Totals: Equatable, Sendable { var due: Int, dropped: Int }
        typealias Ask = (AVSampleBufferVideoRenderer, @escaping @Sendable (Totals?) -> Void) -> Void
        static let system: Ask = { renderer, answer in
            renderer.loadVideoPerformanceMetrics { metrics in
                answer(metrics.map { Totals(due: $0.totalNumberOfFrames, dropped: $0.numberOfDroppedFrames) })
            }
        }

        private let lock = NSLock()
        private var before = Totals(due: 0, dropped: 0)
        private var renderer: ObjectIdentifier?

        /// What was added since the last answer. A new renderer, or totals
        /// that went back, count from nothing again.
        func line(_ totals: Totals?, from renderer: ObjectIdentifier) -> String {
            guard let totals else { return "window pictures not offered" }
            return lock.withLock {
                if renderer != self.renderer || totals.due < before.due || totals.dropped < before.dropped {
                    before = Totals(due: 0, dropped: 0)
                }
                self.renderer = renderer
                defer { before = totals }
                return "window pictures due=\(totals.due - before.due) dropped=\(totals.dropped - before.dropped)"
            }
        }
    }

    /// Calls `noteEmptied` whenever the system empties this renderer by itself.
    final class EmptiedWatch {
        private let token: NSObjectProtocol
        init(_ renderer: AVSampleBufferAudioRenderer, probe: NativeEngineAudioProbe) {
            token = NotificationCenter.default.addObserver(forName: .AVSampleBufferAudioRendererWasFlushedAutomatically,
                                                           object: renderer, queue: nil) { [weak probe] _ in probe?.noteEmptied() }
        }
        deinit { NotificationCenter.default.removeObserver(token) }
    }
}
