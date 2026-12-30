import CoreMedia
import CoreVideo
import Foundation
import Libavcodec
import Libavformat
import Libavutil
import VideoToolbox

/// AV1 on the headset's own decoder, where it has one (M5; not M2). One packet
/// in, at most one picture out. Any error means the film goes to dav1d:
/// `NativeEngineVideoDecoder` owns that choice.
protocol NativeAV1Hardware: AnyObject {
    /// Fills `frame` as FFmpeg's hardware decoders do (`AV_PIX_FMT_VIDEOTOOLBOX`,
    /// the pixel buffer in `data[3]`, valid until the next call), so the picture
    /// takes the path every other hardware picture takes. False: no picture yet,
    /// the packet comes before the first key packet.
    func decode(_ packet: UnsafeMutablePointer<AVPacket>, into frame: UnsafeMutablePointer<AVFrame>) throws -> Bool
    func flush()
    /// Drops the system's session; the next key packet opens a new one.
    func reopen()
}

/// Why a film is on dav1d. Whole words: the trace redacts long codes.
enum NativeAV1Refusal: Error, Equatable, CustomStringConvertible {
    /// The headset has no AV1 decoder.
    case notSupported
    /// No sequence header, so nothing to describe the film with.
    case noRecord
    /// The film has something the hardware refuses or draws wrong, or the
    /// viewer turned hardware decoding off.
    case film(String)
    case session(OSStatus), picture(OSStatus), noPicture, format

    /// The system took the session back (app suspended, headset off), which
    /// says nothing about the film or the decoder.
    var isSessionLost: Bool { self == .picture(kVTInvalidSessionErr) || self == .picture(kVTVideoDecoderMalfunctionErr) }

    var description: String {
        switch self {
        case .notSupported: "not supported here"
        case .noRecord: "no stream record"
        case .film(let what): what
        case .session(let status): "session refused \(status)"
        case .picture(let status): "picture failed \(status)"
        case .noPicture: "no picture came back"
        case .format: "unexpected picture format"
        }
    }
}

/// VideoToolbox, fed libavformat's packets. Confined to the decode thread.
///
/// Order: decoding is synchronous. No asynchronous flag is passed, the session
/// is waited on before `decode` returns, and more or fewer than one picture for
/// a packet is an error. A packet is one temporal unit, which shows exactly one
/// picture; hidden frames inside it never come out.
///
/// Copies: none. The buffer VideoToolbox drew into is the one the renderer
/// shows, in one of the four formats dav1d's pictures are packed into. Asking
/// for the film's own range matters: VideoToolbox rescales the levels without
/// an error when the ranges differ.
final class NativeAV1HardwareDecoder: NativeAV1Hardware {
    private let extradata: Data
    private var session: VTDecompressionSession?
    private var description: CMVideoFormatDescription?
    private var format: OSType = 0
    private var header: NativeAV1Stream.SequenceHeader?
    private var headerUnit = Data()
    private var hdr = NativeAV1Stream.HDRMetadata()
    private var picture: CVPixelBuffer?
    private var awaitingKey = true

    /// What the engine opens an AV1 film with. The two switches are for
    /// testing both paths on one machine; Release has neither.
    static func make(_ parameters: AVCodecParameters) throws -> any NativeAV1Hardware {
        #if DEBUG
        if QARuntimeOptions.av1Decoder == "software" { throw NativeAV1Refusal.film("debug switch") }
        if let count = QARuntimeOptions.av1FailAfterPictures {
            return NativeAV1StoppingHardware(try NativeAV1HardwareDecoder(parameters: parameters), after: count)
        }
        #endif
        return try NativeAV1HardwareDecoder(parameters: parameters)
    }

    static var ignoresSetting: Bool {
        #if DEBUG
        QARuntimeOptions.av1Decoder == "hardware"
        #else
        false
        #endif
    }

    static var isSupported: Bool { VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) }

    init(parameters: AVCodecParameters, isSupported: Bool = NativeAV1HardwareDecoder.isSupported) throws {
        guard isSupported else { throw NativeAV1Refusal.notSupported }
        extradata = parameters.extradata.map { Data(bytes: $0, count: Int(parameters.extradata_size)) } ?? Data()
        // A film the hardware can't take is known now when the record is whole.
        if extradata.count > 4, let known = extradata.withUnsafeBytes({ NativeAV1Stream.record(extradata: extradata, packet: .init(rebasing: $0[0..<0])) }),
           let reason = known.header.softwareReason { throw NativeAV1Refusal.film(reason) }
    }

    deinit { if let session { VTDecompressionSessionInvalidate(session) } }

    /// The session survives a seek; it needs the next key packet, as dav1d does.
    func flush() {
        if let session { VTDecompressionSessionWaitForAsynchronousFrames(session) }
        picture = nil
        awaitingKey = true
    }

    func reopen() {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        picture = nil
        awaitingKey = true
    }

    func decode(_ packet: UnsafeMutablePointer<AVPacket>, into frame: UnsafeMutablePointer<AVFrame>) throws -> Bool {
        guard packet.pointee.size > 0, let base = packet.pointee.data else { return false }
        let bytes = UnsafeRawBufferPointer(start: base, count: Int(packet.pointee.size))
        let units = NativeAV1Stream.units(in: bytes) ?? []
        let begins = packet.pointee.flags & AV_PKT_FLAG_KEY != 0 || units.contains { $0.type == NativeAV1Stream.sequenceHeaderType }
        if awaitingKey, !begins { return false }
        if begins { try prepare(for: bytes) }
        for unit in units where unit.type == NativeAV1Stream.metadataType {
            hdr.read(UnsafeRawBufferPointer(rebasing: bytes[unit.payload]))
        }
        let image = try decode(bytes)
        awaitingKey = false
        fill(frame, with: image, from: packet)
        return true
    }

    // MARK: Session

    /// A new sequence header starts a new session: the running one fails every
    /// later picture when the bit depth changes.
    private func prepare(for bytes: UnsafeRawBufferPointer) throws {
        let found = NativeAV1Stream.sequenceHeader(in: bytes)
        if session != nil, found == nil || found?.unit == headerUnit { return }
        // The packet's own header wins: a film resumed in the middle can be in
        // a later sequence than the one its container describes.
        let own = found.map { (record: Data($0.header.recordPrefix) + $0.unit, header: $0.header) }
        guard let known = own ?? NativeAV1Stream.record(extradata: extradata, packet: bytes) else { throw NativeAV1Refusal.noRecord }
        if let reason = known.header.softwareReason { throw NativeAV1Refusal.film(reason) }
        // The app's own check of the record, before the system sees it.
        guard (try? NativeAV1Configuration(known.record)) != nil else { throw NativeAV1Refusal.noRecord }
        if session != nil { hdr = .init() }
        try open(known.record, known.header)
        headerUnit = found?.unit ?? Data()
        header = known.header
    }

    private func open(_ record: Data, _ header: NativeAV1Stream.SequenceHeader) throws {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        let extensions: [CFString: Any] = [
            kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: ["av1C": record] as CFDictionary,
            kCMFormatDescriptionExtension_FullRangeVideo: header.fullRange,
        ]
        var created: CMVideoFormatDescription?
        var status = CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_AV1, width: Int32(header.width),
            height: Int32(header.height), extensions: extensions as CFDictionary, formatDescriptionOut: &created)
        guard status == noErr, let created else { throw NativeAV1Refusal.session(status) }
        format = header.bitDepth > 8
            ? (header.fullRange ? kCVPixelFormatType_420YpCbCr10BiPlanarFullRange : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
            : (header.fullRange ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        let buffers: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: format, kCVPixelBufferMetalCompatibilityKey: true,
                                        kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        // Hardware or nothing: software is dav1d's job.
        let decoder = [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true] as CFDictionary
        var opened: VTDecompressionSession?
        status = VTDecompressionSessionCreate(allocator: nil, formatDescription: created, decoderSpecification: decoder,
            imageBufferAttributes: buffers as CFDictionary, outputCallback: nil, decompressionSessionOut: &opened)
        guard status == noErr, let opened else { throw NativeAV1Refusal.session(status) }
        session = opened
        description = created
    }

    /// Holds one packet's result; the output handler may run on another thread.
    private final class Output: @unchecked Sendable {
        private let lock = NSLock()
        private var pictures: [CVPixelBuffer] = []
        private var status: OSStatus = noErr

        func receive(_ status: OSStatus, _ image: CVImageBuffer?) {
            lock.withLock {
                if status != noErr, self.status == noErr { self.status = status }
                if let image { pictures.append(image) }
            }
        }

        var result: (OSStatus, [CVPixelBuffer]) { lock.withLock { (status, pictures) } }
    }

    private func decode(_ bytes: UnsafeRawBufferPointer) throws -> CVPixelBuffer {
        guard let session, let description, let base = bytes.baseAddress else { throw NativeAV1Refusal.noRecord }
        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes.count, blockAllocator: nil,
            customBlockSource: nil, offsetToData: 0, dataLength: bytes.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard status == noErr, let block else { throw NativeAV1Refusal.picture(status) }
        status = CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes.count)
        guard status == noErr else { throw NativeAV1Refusal.picture(status) }
        var size = bytes.count, sample: CMSampleBuffer?
        status = CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: description, sampleCount: 1,
            sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        guard status == noErr, let sample else { throw NativeAV1Refusal.picture(status) }
        let output = Output()
        status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
            output.receive(status, image)
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        guard status == noErr else { throw NativeAV1Refusal.picture(status) }
        let (failure, pictures) = output.result
        guard failure == noErr else { throw NativeAV1Refusal.picture(failure) }
        guard pictures.count == 1, let image = pictures.first else { throw NativeAV1Refusal.noPicture }
        guard CVPixelBufferGetPixelFormatType(image) == format else { throw NativeAV1Refusal.format }
        return image
    }

    // MARK: Picture

    /// The same fields FFmpeg's dav1d wrapper sets, so the colour, HDR and
    /// timing code after the decoder can't tell the two apart.
    private func fill(_ frame: UnsafeMutablePointer<AVFrame>, with image: CVPixelBuffer, from packet: UnsafeMutablePointer<AVPacket>) {
        av_frame_unref(frame)
        picture = image
        // VideoToolbox doesn't read colour from the film. It guesses from the
        // size (HDR10 and HLG films come back tagged BT.709) and adds a pixel
        // aspect of its own. The caller tags this picture as it tags dav1d's.
        CVBufferRemoveAllAttachments(image)
        frame.pointee.format = AV_PIX_FMT_VIDEOTOOLBOX.rawValue
        frame.pointee.data.3 = Unmanaged.passUnretained(image).toOpaque().assumingMemoryBound(to: UInt8.self)
        frame.pointee.width = Int32(CVPixelBufferGetWidth(image))
        frame.pointee.height = Int32(CVPixelBufferGetHeight(image))
        frame.pointee.pts = packet.pointee.pts
        frame.pointee.best_effort_timestamp = packet.pointee.pts != Int64.min ? packet.pointee.pts : packet.pointee.dts
        frame.pointee.duration = packet.pointee.duration
        if let header {
            frame.pointee.color_primaries = AVColorPrimaries(UInt32(header.primaries))
            frame.pointee.color_trc = AVColorTransferCharacteristic(UInt32(header.transfer))
            frame.pointee.colorspace = AVColorSpace(UInt32(header.matrix))
            frame.pointee.color_range = header.fullRange ? AVCOL_RANGE_JPEG : AVCOL_RANGE_MPEG
            frame.pointee.chroma_location = header.chromaPosition == 1 ? AVCHROMA_LOC_LEFT
                : header.chromaPosition == 2 ? AVCHROMA_LOC_TOPLEFT : AVCHROMA_LOC_UNSPECIFIED
        }
        if let mastering = hdr.mastering, let side = av_mastering_display_metadata_create_side_data(frame) { side.pointee = mastering }
        if let light = hdr.light, let side = av_content_light_metadata_create_side_data(frame) { side.pointee = light }
    }
}

#if DEBUG
/// `VPSTUDIO_QA_AV1_FAIL_AFTER`: the real decoder, until it stops.
private final class NativeAV1StoppingHardware: NativeAV1Hardware {
    private let real: any NativeAV1Hardware
    private var left: Int

    init(_ real: any NativeAV1Hardware, after count: Int) { self.real = real; left = count }

    func decode(_ packet: UnsafeMutablePointer<AVPacket>, into frame: UnsafeMutablePointer<AVFrame>) throws -> Bool {
        guard left > 0 else { throw NativeAV1Refusal.film("debug switch") }
        let shown = try real.decode(packet, into: frame)
        if shown { left -= 1 }
        return shown
    }

    func flush() { real.flush() }
    func reopen() { real.reopen() }
}
#endif
