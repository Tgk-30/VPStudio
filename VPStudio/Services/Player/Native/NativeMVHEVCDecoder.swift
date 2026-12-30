import CoreMedia
import CoreVideo
import Foundation
import Libavcodec
import Libavutil
import VideoToolbox

/// What an MP4/MOV HEVC sample entry says about its views. FFmpeg 6.1's MOV
/// demuxer keeps only `hvcC`; the second layer's configuration (`lhvC`) and
/// the stereo view information (`vexu` > `eyes` > `stri`) are read from the
/// sample entry itself (`NativeEngineISOAmbient.sampleEntryBoxes`).
struct NativeMVHEVCViews: Equatable, Sendable {
    let hvcC: Data?
    let lhvC: Data?
    /// `stri`: has a left and a right eye view, as separate views (not one
    /// frame-packed or projected picture).
    let hasBothEyes: Bool
    /// `stri`: eye views reversed, so the base layer is the right eye.
    let baseIsRight: Bool

    static let boxNames: Set<String> = ["hvcC", "lhvC", "vexu"]

    init(boxes: [String: Data]) {
        hvcC = boxes["hvcC"]
        lhvC = boxes["lhvC"]
        let vexu = boxes["vexu"]
        let stri = vexu.flatMap { Self.child("eyes", in: $0) }.flatMap { Self.child("stri", in: $0) }
        // A full box: version and flags, then one byte of view flags.
        let flags = stri.flatMap { $0.count >= 5 ? $0[$0.startIndex + 4] : nil } ?? 0
        // APMP frame-packed (`pack`) and projected (`proj`) video also declare
        // both eyes in one picture; those aren't two layers to decode here.
        let onePicture = vexu.map { Self.child("pack", in: $0) != nil || Self.child("proj", in: $0) != nil } ?? false
        hasBothEyes = !onePicture && flags & 0b11 == 0b11
        baseIsRight = hasBothEyes && flags & 0b1000 != 0
    }

    /// Two decodable views: both eyes are declared and both layers are configured.
    var isMultiview: Bool { hasBothEyes && hvcC != nil && lhvC != nil }

    /// Two views are declared but the second layer can't be configured.
    var claimsStereoWithoutSecondLayer: Bool { hasBothEyes && !isMultiview }

    private static func child(_ name: String, in payload: Data) -> Data? {
        var cursor = payload.startIndex
        while payload.endIndex - cursor >= 8 {
            let size = payload[cursor..<cursor + 4].reduce(0) { $0 << 8 | Int($1) }
            let type = String(decoding: payload[cursor + 4..<cursor + 8], as: UTF8.self)
            guard size >= 8, size <= payload.endIndex - cursor else { return nil }
            if type == name { return payload.subdata(in: cursor + 8..<cursor + size) }
            cursor += size
        }
        return nil
    }
}

/// Both MV-HEVC views through VideoToolbox, packed into one picture of twice
/// the width (base layer on the left half): the picture the two-view H.264
/// path already gives the stereo renderer. Confined to the decode worker:
/// VideoToolbox's output handler runs before `decode` returns (it waits for
/// each frame), so no state is shared with another thread.
final class NativeMVHEVCDecoder: @unchecked Sendable {
    enum Failure: Error, Equatable {
        case unsupported, secondViewMissing, decode(OSStatus)
        /// The system took the session back (the app left the display), which says nothing about the film.
        /// The next flush opens a new one.
        case lost(OSStatus)

        /// These can also mean a picture, or a whole film, that this hardware cannot decode.
        static let mayBeThePicture: Set<OSStatus> = [kVTVideoDecoderMalfunctionErr, kVTSessionMalfunctionErr]

        /// - Parameter hasDecoded: this film has had a picture already. Without one, a malfunction is the film's fault, and
        ///   the next player gets its turn at once.
        static func picture(_ status: OSStatus, hasDecoded: Bool) -> Failure {
            let isSystems = [kVTInvalidSessionErr, kVTVideoDecoderNotAvailableNowErr, kVTVideoDecoderRemovedErr].contains(status)
            return isSystems || hasDecoded && mayBeThePicture.contains(status) ? .lost(status) : .decode(status)
        }
    }

    let baseIsRight: Bool
    /// Pictures earlier than this are dropped until the next flush.
    var discardBefore: Double?
    /// Nil while the system keeps it.
    private var session: VTDecompressionSession?
    private var openStatus = noErr
    private var hasDecoded = false
    private let output: CFDictionary
    private let compressed: CMVideoFormatDescription
    private let width: Int
    private let height: Int
    private let timeBase: AVRational
    private let period: CMTime
    /// Pictures held back for display order. VideoToolbox returns them in
    /// decode order (measured on the Mac, with and without its temporal
    /// processing flag), so the decoder reorders by timestamp itself.
    private var reorderDepth: Int
    private var lastReleased: CMTime?
    private let pool: CVPixelBufferPool
    private var packed: CMVideoFormatDescription?
    private var waiting: [CMSampleBuffer] = []
    private var failure: Failure?

    init(views: NativeMVHEVCViews, width: Int, height: Int, tenBit: Bool, fullRange: Bool,
         timeBase: AVRational, period: CMTime, reorderDepth: Int) throws {
        guard views.isMultiview, let hvcC = views.hvcC, let lhvC = views.lhvC,
              (2...8_192).contains(width), (2...4_320).contains(height), timeBase.num > 0, timeBase.den > 0
        else { throw Failure.unsupported }
        self.baseIsRight = views.baseIsRight
        self.width = width
        self.height = height
        self.timeBase = timeBase
        self.period = period
        // Apple's encoder reorders by two pictures; never trust less than that.
        self.reorderDepth = min(max(reorderDepth, 2), 16)
        let extensions: [CFString: Any] = [
            kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: ["hvcC": hvcC, "lhvC": lhvC] as CFDictionary,
            kCMFormatDescriptionExtension_FullRangeVideo: fullRange,
        ]
        var description: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_HEVC, width: Int32(width),
                                             height: Int32(height), extensions: extensions as CFDictionary,
                                             formatDescriptionOut: &description) == noErr, let description
        else { throw Failure.unsupported }
        compressed = description
        let format = tenBit
            ? (fullRange ? kCVPixelFormatType_420YpCbCr10BiPlanarFullRange : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
            : (fullRange ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        let output: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: format, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        self.output = output as CFDictionary
        guard let created = Self.open(description, self.output).session else { throw Failure.unsupported }
        session = created
        let attributes: [CFString: Any] = [
            kCVPixelBufferWidthKey: width * 2, kCVPixelBufferHeightKey: height,
            kCVPixelBufferPixelFormatTypeKey: format, kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        var buffers: CVPixelBufferPool?
        guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &buffers) == kCVReturnSuccess, let buffers else {
            VTDecompressionSessionInvalidate(created)
            throw Failure.unsupported
        }
        pool = buffers
    }

    deinit { if let session { VTDecompressionSessionInvalidate(session) } }

    private static func open(_ description: CMVideoFormatDescription, _ output: CFDictionary)
        -> (session: VTDecompressionSession?, status: OSStatus) {
        var created: VTDecompressionSession?
        var status = VTDecompressionSessionCreate(allocator: nil, formatDescription: description, decoderSpecification: nil,
                                                  imageBufferAttributes: output, outputCallback: nil,
                                                  decompressionSessionOut: &created)
        guard status == noErr, let created else { return (nil, status) }
        status = VTSessionSetProperty(created, key: kVTDecompressionPropertyKey_RequestedMVHEVCVideoLayerIDs, value: [0, 1] as CFArray)
        guard status == noErr else {
            VTDecompressionSessionInvalidate(created)
            return (nil, status)
        }
        return (created, status)
    }

    #if DEBUG
    private let lossLock = NSLock()
    private var losses = 0
    /// For tests: the next pictures find their session invalidated, as when the system takes it back; `times` sessions in a row.
    func loseSession(times: Int = 1) { lossLock.withLock { losses = times } }
    private var askedStatus = noErr, askedTimes = 0
    /// For tests: the next `times` packets are answered with this instead of a picture.
    func answer(_ status: OSStatus, times: Int = 1) { lossLock.withLock { askedStatus = status; askedTimes = times } }
    private func askedAnswer() -> OSStatus? {
        lossLock.withLock {
            guard askedTimes > 0 else { return nil }
            askedTimes -= 1
            return askedStatus
        }
    }
    private func loseSessionIfAsked() {
        guard let session, lossLock.withLock({ losses > 0 }) else { return }
        lossLock.withLock { losses -= 1 }
        VTDecompressionSessionInvalidate(session)
    }
    #endif

    /// Drops pictures still held for display order; the session itself keeps
    /// no state between independent frames once the next keyframe arrives.
    /// After a loss this is where a new session is opened.
    func flush(discardBefore: Double?) {
        if let session { VTDecompressionSessionWaitForAsynchronousFrames(session) }
        else { (session, openStatus) = Self.open(compressed, output) }
        waiting.removeAll()
        lastReleased = nil
        failure = nil
        self.discardBefore = discardBefore
    }

    /// Feeds one packet (nil drains) and returns packed pictures in display order.
    func decode(_ packet: UnsafeMutablePointer<AVPacket>?) throws -> [CMSampleBuffer] {
        do { return try decodeInSession(packet) } catch let failure as Failure {
            if case .lost = failure, let session {
                VTDecompressionSessionInvalidate(session)
                self.session = nil
            }
            throw failure
        }
    }

    private func decodeInSession(_ packet: UnsafeMutablePointer<AVPacket>?) throws -> [CMSampleBuffer] {
        // The film opened with one, so a refusal now is the system's, not the film's, whatever its code.
        guard let session else {
            throw Failure.lost(Failure.mayBeThePicture.contains(openStatus) ? kVTVideoDecoderNotAvailableNowErr : openStatus)
        }
        guard let packet else {
            VTDecompressionSessionWaitForAsynchronousFrames(session)
            if let failure { throw failure }
            defer { waiting.removeAll() }
            return release(waiting.count)
        }
        guard let sample = compressedSample(packet.pointee) else { return [] }
        #if DEBUG
        loseSessionIfAsked()
        if let status = askedAnswer() { throw Failure.picture(status, hasDecoded: hasDecoded) }
        #endif
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
            [weak self] status, _, image, tagged, pts, duration in
            self?.receive(status: status, single: image, tagged: tagged, pts: pts, duration: duration)
        }
        if status != noErr { throw Failure.picture(status, hasDecoded: hasDecoded) }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        if let failure { throw failure }
        guard waiting.count > reorderDepth else { return [] }
        return release(waiting.count - reorderDepth)
    }

    /// The earliest `count` pictures, in timestamp order. A picture earlier
    /// than one already released is dropped, never shown out of order, and
    /// the reorder depth grows so the stream's real depth is learned.
    private func release(_ count: Int) -> [CMSampleBuffer] {
        waiting.sort { CMTimeCompare(CMSampleBufferGetPresentationTimeStamp($0), CMSampleBufferGetPresentationTimeStamp($1)) < 0 }
        let ready = waiting.prefix(count)
        waiting.removeFirst(ready.count)
        var output: [CMSampleBuffer] = []
        for sample in ready {
            let time = CMSampleBufferGetPresentationTimeStamp(sample)
            if let lastReleased, CMTimeCompare(time, lastReleased) <= 0 {
                reorderDepth = min(reorderDepth + 1, 16)
                continue
            }
            lastReleased = time
            output.append(sample)
        }
        return output
    }

    private func compressedSample(_ packet: AVPacket) -> CMSampleBuffer? {
        guard let data = packet.data, packet.size > 0 else { return nil }
        let pts = NativeEngineSamples.time(packet.pts != Int64.min ? packet.pts : packet.dts, timeBase)
        guard pts.isNumeric else { return nil }
        let length = Int(packet.size)
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: length, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: length, flags: 0,
                                                 blockBufferOut: &block) == noErr, let block,
              CMBlockBufferReplaceDataBytes(with: data, blockBuffer: block, offsetIntoDestination: 0, dataLength: length) == noErr
        else { return nil }
        let duration = NativeEngineSamples.time(packet.duration, timeBase, allowZero: false)
        var timing = CMSampleTimingInfo(duration: duration.isNumeric ? duration : period, presentationTimeStamp: pts,
                                        decodeTimeStamp: packet.dts != Int64.min ? NativeEngineSamples.time(packet.dts, timeBase) : .invalid)
        var size = length
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: compressed, sampleCount: 1,
                                        sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
                                        sampleSizeArray: &size, sampleBufferOut: &sample) == noErr else { return nil }
        return sample
    }

    private func receive(status: OSStatus, single: CVImageBuffer?, tagged: [CMTaggedBuffer]?, pts: CMTime, duration: CMTime) {
        guard status == noErr else {
            // A frame the decoder dropped (for example before the first
            // keyframe after a seek) carries no picture and no error state.
            if status == kVTInvalidSessionErr { failure = .lost(status) }
            else if single != nil || tagged != nil { failure = .decode(status) }
            return
        }
        guard let tagged else {
            // One picture for a two-view stream: the second layer isn't being decoded.
            if single != nil { failure = .secondViewMissing }
            return
        }
        var base: CVPixelBuffer?, second: CVPixelBuffer?
        for buffer in tagged {
            guard case .pixelBuffer(let image) = buffer.buffer else { continue }
            if buffer.tags.contains(.videoLayerID(0)) { base = image }
            if buffer.tags.contains(.videoLayerID(1)) { second = image }
        }
        guard let base, let second else { failure = .secondViewMissing; return }
        hasDecoded = true
        // Pictures arrive in decode order: a B-frame decoded after the first
        // picture at the target can still be earlier than it. Keep the
        // discard until the next flush, not just until the first kept picture.
        if let discard = discardBefore, pts.seconds < discard - 0.001 { return }
        guard let picture = pack(base, second) else { failure = .unsupported; return }
        if packed == nil {
            guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: picture,
                                                               formatDescriptionOut: &packed) == noErr else { failure = .unsupported; return }
        }
        var timing = CMSampleTimingInfo(duration: duration.isNumeric ? duration : period, presentationTimeStamp: pts,
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard let packed, CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: picture, formatDescription: packed,
                                                                   sampleTiming: &timing, sampleBufferOut: &sample) == noErr,
              let sample else { failure = .unsupported; return }
        waiting.append(sample)
    }

    /// The base layer's picture on the left half, the second layer's on the right.
    private func pack(_ left: CVPixelBuffer, _ right: CVPixelBuffer) -> CVPixelBuffer? {
        guard CVPixelBufferGetWidth(left) == width, CVPixelBufferGetHeight(left) == height,
              CVPixelBufferGetWidth(right) == width, CVPixelBufferGetHeight(right) == height,
              CVPixelBufferGetPixelFormatType(left) == CVPixelBufferGetPixelFormatType(right) else { return nil }
        var created: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &created) == kCVReturnSuccess, let output = created,
              CVPixelBufferGetPixelFormatType(output) == CVPixelBufferGetPixelFormatType(left),
              CVPixelBufferGetPlaneCount(output) == 2, CVPixelBufferGetPlaneCount(left) == 2, CVPixelBufferGetPlaneCount(right) == 2
        else { return nil }
        CVPixelBufferLockBaseAddress(output, [])
        CVPixelBufferLockBaseAddress(left, .readOnly)
        CVPixelBufferLockBaseAddress(right, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(right, .readOnly)
            CVPixelBufferUnlockBaseAddress(left, .readOnly)
            CVPixelBufferUnlockBaseAddress(output, [])
        }
        let bytesPerSample = CVPixelBufferGetPixelFormatType(left) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            || CVPixelBufferGetPixelFormatType(left) == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange ? 2 : 1
        for plane in 0..<2 {
            guard let destination = CVPixelBufferGetBaseAddressOfPlane(output, plane),
                  let first = CVPixelBufferGetBaseAddressOfPlane(left, plane),
                  let second = CVPixelBufferGetBaseAddressOfPlane(right, plane) else { return nil }
            let rows = CVPixelBufferGetHeightOfPlane(left, plane)
            // Luma: one sample per pixel; chroma: an interleaved pair per two pixels.
            let rowBytes = CVPixelBufferGetWidthOfPlane(left, plane) * bytesPerSample * (plane == 0 ? 1 : 2)
            let outRow = CVPixelBufferGetBytesPerRowOfPlane(output, plane)
            let leftRow = CVPixelBufferGetBytesPerRowOfPlane(left, plane), rightRow = CVPixelBufferGetBytesPerRowOfPlane(right, plane)
            guard rows <= CVPixelBufferGetHeightOfPlane(output, plane), rowBytes * 2 <= outRow,
                  rowBytes <= leftRow, rowBytes <= rightRow else { return nil }
            for row in 0..<rows {
                let target = destination + row * outRow
                memcpy(target, first + row * leftRow, rowBytes)
                memcpy(target + rowBytes, second + row * rightRow, rowBytes)
            }
        }
        CVBufferPropagateAttachments(left, output)
        CVBufferSetAttachment(output, kCVImageBufferFieldCountKey, 1 as CFNumber, .shouldPropagate)
        return output
    }
}
