import CoreMedia
import Foundation
import Libavcodec
import Libavformat
import Libavutil

/// Wraps demuxed compressed video packets as CoreMedia sample buffers.
enum NativeEngineSamples {
    enum Failure: Error, Equatable { case status(OSStatus), timing }

    /// `hiddenBefore` marks frames before a seek target as decode-only so the
    /// first picture shown is the one at (or just after) the target. That is
    /// decided on the file's own times, also where `grid` evens them.
    static func compressedVideo(_ packet: UnsafeMutablePointer<AVPacket>, timeBase: AVRational,
                                description: CMVideoFormatDescription, hiddenBefore: Double?,
                                grid: ((CMTime, CMTime) -> (time: CMTime, duration: CMTime)?)? = nil) throws -> CMSampleBuffer {
        guard timeBase.num > 0, timeBase.den > 0, packet.pointee.size > 0, let data = packet.pointee.data else {
            throw Failure.timing
        }
        let length = Int(packet.pointee.size)
        var block: CMBlockBuffer?
        try check(CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: length,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0, dataLength: length,
            flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block))
        guard let block else { throw Failure.status(-1) }
        try check(CMBlockBufferReplaceDataBytes(with: data, blockBuffer: block, offsetIntoDestination: 0, dataLength: length))

        var timing = CMSampleTimingInfo(duration: time(packet.pointee.duration, timeBase, allowZero: false),
                                        presentationTimeStamp: time(packet.pointee.pts, timeBase),
                                        decodeTimeStamp: time(packet.pointee.dts, timeBase))
        if !timing.presentationTimeStamp.isValid { timing.presentationTimeStamp = timing.decodeTimeStamp }
        guard timing.presentationTimeStamp.isValid else { throw Failure.timing }
        let pts = timing.presentationTimeStamp.seconds
        if let even = grid?(timing.presentationTimeStamp, timing.duration) {
            timing.presentationTimeStamp = even.time
            timing.duration = even.duration
            // Shown a fraction of a millisecond earlier, a picture must still
            // not be decoded after it is shown.
            if timing.decodeTimeStamp.isValid, timing.decodeTimeStamp > even.time { timing.decodeTimeStamp = even.time }
        }
        var size = length
        var sample: CMSampleBuffer?
        try check(CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: description,
            sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
            sampleSizeArray: &size, sampleBufferOut: &sample))
        guard let sample else { throw Failure.status(-1) }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            let isKey = packet.pointee.flags & AV_PKT_FLAG_KEY != 0
            if !isKey {
                CFDictionarySetValue(dictionary, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                                     Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            }
            let discard = packet.pointee.flags & AV_PKT_FLAG_DISCARD != 0
            if discard || (hiddenBefore.map { pts < $0 - 0.001 } ?? false) {
                CFDictionarySetValue(dictionary, Unmanaged.passUnretained(kCMSampleAttachmentKey_DoNotDisplay).toOpaque(),
                                     Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            }
        }
        return sample
    }

    static func isHidden(_ sample: CMSampleBuffer) -> Bool {
        let entries = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        return entries?.first?[kCMSampleAttachmentKey_DoNotDisplay] as? Bool == true
    }

    /// Marks a sample decode-only: the renderer decodes it but never shows it.
    static func hide(_ sample: CMSampleBuffer) {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
              CFArrayGetCount(attachments) > 0 else { return }
        let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
        CFDictionarySetValue(dictionary, Unmanaged.passUnretained(kCMSampleAttachmentKey_DoNotDisplay).toOpaque(),
                             Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
    }

    static func time(_ value: Int64, _ base: AVRational, allowZero: Bool = true) -> CMTime {
        guard value != Int64.min, base.num > 0, base.den > 0, allowZero || value > 0 else { return .invalid }
        // Exact for typical time bases (1/1000 MKV, 1/90000 MP4, 1/sample-rate).
        let (scaled, overflow) = value.multipliedReportingOverflow(by: Int64(base.num))
        guard !overflow, base.den <= Int32.max else { return .invalid }
        return CMTime(value: scaled, timescale: base.den)
    }

    private static func check(_ status: OSStatus) throws { if status != noErr { throw Failure.status(status) } }
}

/// A thread-safe FIFO of sample buffers with a generation counter. A seek
/// bumps the generation; buffers from before it are never handed out.
final class NativeEngineSampleQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(generation: UInt64, buffer: CMSampleBuffer)] = []
    private(set) var generation: UInt64 = 0
    private var bytes = 0
    private var endReached = false
    private var choosingFirstPicture = false
    private var landing: Double?

    struct Level { let count: Int; let bytes: Int; let seconds: Double; let ended: Bool }

    func append(_ buffer: CMSampleBuffer, generation: UInt64) {
        lock.withLock {
            guard generation == self.generation else { return }
            items.append((generation, buffer))
            bytes += CMSampleBufferGetTotalSampleSize(buffer)
        }
    }

    /// A paused compressed renderer can show the first displayable packet
    /// immediately, even when it is a future reference decoded before B-frames.
    /// Keep decode order, but only let the earliest presentation through first.
    func preparePausedSeek() { lock.withLock { choosingFirstPicture = true } }

    /// The same renderer after a skip that plays on. Here nothing is hidden: the pictures decoded first are shown a
    /// moment later. They only wait until the skip's own picture has been read too, so that on a slow link none of
    /// them stands on the screen meanwhile (measured: a quarter of a second).
    func preparePlayingSeek(to target: Double) { lock.withLock { landing = target } }

    private func landingIsHere(_ target: Double) -> Bool {
        let first = items[0].buffer
        // Before the target: decoded, never shown.
        guard !NativeEngineSamples.isHidden(first) else { return true }
        // Nothing after a key picture is waited for: as a rule it is the target.
        var ready = endReached || items.count >= 9 || Self.isKey(first)
        var earliest = CMSampleBufferGetPresentationTimeStamp(first)
        for item in items.prefix(9) where !ready {
            let sample = item.buffer
            if Self.isKey(sample) { ready = true; break }
            guard !NativeEngineSamples.isHidden(sample) else { continue }
            let time = CMSampleBufferGetPresentationTimeStamp(sample), length = CMSampleBufferGetDuration(sample)
            earliest = min(earliest, time)
            // All before the target are hidden, so none can be earlier than the one that covers it.
            if length.isNumeric, time.seconds <= target + length.seconds { ready = true }
            let decoded = CMSampleBufferGetDecodeTimeStamp(sample)
            if decoded.isNumeric, decoded >= earliest { ready = true }
        }
        if ready { landing = nil }
        return ready
    }

    private static func isKey(_ sample: CMSampleBuffer) -> Bool {
        let entries = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        return entries?.first?[kCMSampleAttachmentKey_NotSync] as? Bool != true
    }

    private func firstPictureReady() -> Bool {
        guard !NativeEngineSamples.isHidden(items[0].buffer) else { return true }
        var earliest = 0
        var ready = endReached || items.count >= 9
        for i in 0..<min(9, items.count) {
            let sample = items[i].buffer
            if i > 0 {
                let entries = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
                if entries?.first?[kCMSampleAttachmentKey_NotSync] as? Bool != true { ready = true; break }
            }
            if !NativeEngineSamples.isHidden(sample),
               CMSampleBufferGetPresentationTimeStamp(sample) < CMSampleBufferGetPresentationTimeStamp(items[earliest].buffer) {
                earliest = i
            }
            let dts = CMSampleBufferGetDecodeTimeStamp(sample)
            if dts.isNumeric, dts >= CMSampleBufferGetPresentationTimeStamp(items[earliest].buffer) { ready = true; break }
        }
        guard ready else { return false }
        for i in 0..<earliest { NativeEngineSamples.hide(items[i].buffer) }
        choosingFirstPicture = false
        return true
    }

    /// A paused renderer may have accepted only the current picture. Inspect
    /// the same bounded reorder window as a paused seek, without removing or
    /// modifying packets, making a new read, or mistaking a reference for a B-frame.
    func nextPicture(after time: Double) -> Double? {
        lock.withLock {
            var next: Double?
            for item in items.prefix(9) {
                let sample = item.buffer
                guard !NativeEngineSamples.isHidden(sample) else { continue }
                let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                if pts.isFinite, pts > time { next = min(pts, next ?? pts) }
            }
            return next
        }
    }

    /// Lets go of it at once: a picture the app has decoded is large (F39).
    func pop() -> CMSampleBuffer? {
        lock.withLock {
            while !items.isEmpty {
                if choosingFirstPicture, !firstPictureReady() { return nil }
                if let landing, !landingIsHere(landing) { return nil }
                let item = items.removeFirst()
                bytes -= CMSampleBufferGetTotalSampleSize(item.buffer)
                if item.generation == generation { return item.buffer }
            }
            return nil
        }
    }

    /// What the pictures still waiting say about all that are to come (`NativeEnginePictureOrder`).
    struct ToCome: Equatable {
        /// The earliest time one of them has. Nil when none are waiting.
        var earliest: CMTime?
        /// Enough are waiting, or the film has been read to its end: none that is still to come can be earlier.
        var isCertain: Bool
        static let nothing = ToCome(earliest: nil, isCertain: true)
    }

    var toCome: ToCome {
        lock.withLock {
            let next = items.prefix(NativeEnginePictureOrder.window)
            return ToCome(earliest: next.lazy.map { CMSampleBufferGetPresentationTimeStamp($0.buffer) }.min(),
                          isCertain: endReached || next.count == NativeEnginePictureOrder.window)
        }
    }

    func markEnded(generation: UInt64) { lock.withLock { if generation == self.generation { endReached = true } } }

    /// Discards everything and returns the new generation.
    @discardableResult
    func reset() -> UInt64 {
        lock.withLock {
            items.removeAll(keepingCapacity: true)
            bytes = 0
            endReached = false
            choosingFirstPicture = false
            landing = nil
            generation &+= 1
            return generation
        }
    }

    var level: Level {
        lock.withLock {
            var seconds = 0.0
            if let first = items.first?.buffer, let last = items.last?.buffer {
                let start = CMSampleBufferGetPresentationTimeStamp(first)
                let end = CMTimeAdd(CMSampleBufferGetPresentationTimeStamp(last), CMSampleBufferGetDuration(last))
                if start.isValid, end.isValid { seconds = max(0, end.seconds - start.seconds) }
            }
            return Level(count: items.count, bytes: bytes, seconds: seconds, ended: endReached)
        }
    }

    var isDrained: Bool { lock.withLock { items.isEmpty && endReached } }
}
