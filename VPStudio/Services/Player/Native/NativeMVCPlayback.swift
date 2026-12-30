import CoreMedia
import Foundation
import Libavcodec
import Libavformat
import Libavutil

/// One lifetime per open. All mutable state after open belongs to runDecode,
/// not to the demuxer, the display callbacks or the main actor.
final class NativeMVCPlayback {
    let primary: NativeMVCTrack
    let secondary: NativeMVCTrack?
    let disc: NativeMVCDiscView?
    private let width: Int
    private let height: Int
    private let period: CMTime
    private let fullRange: Bool
    private let metadata: NativeEngineFrameMetadata
    private var decoder: NativeMVCDecoder?
    private var joining = NativeMVCPairing()
    private var budget = NativeMVCBudget()
    private var discardBefore: Double?
    private var lastStereo: CMTime?
    private var reserve = [CMSampleBuffer]()
    private(set) var reason: NativeMVCFallback?

    init(stream: UnsafeMutablePointer<AVStream>, other: UnsafeMutablePointer<AVStream>?, disc: NativeMVCDiscView?) throws {
        let codec = stream.pointee.codecpar.pointee
        guard !NativeEngineVideoFormat.isInterlaced(codec) else { throw NativeMVCFallback.interlaced }
        guard (2...1920).contains(codec.width), (2...1088).contains(codec.height),
              codec.bits_per_raw_sample <= 8 else { throw NativeMVCFallback.unsupported }
        self.primary = NativeMVCTrack(stream)
        self.secondary = other.map(NativeMVCTrack.init)
        self.disc = disc
        self.width = Int(codec.width)
        self.height = Int(codec.height)
        self.fullRange = codec.color_range == AVCOL_RANGE_JPEG
        self.metadata = NativeEngineFrameMetadata(stream: stream)
        let rate = stream.pointee.avg_frame_rate.num > 0 && stream.pointee.avg_frame_rate.den > 0
            ? stream.pointee.avg_frame_rate : stream.pointee.r_frame_rate
        self.period = rate.num > 0 && rate.den > 0 ? CMTime(value: Int64(rate.den), timescale: rate.num)
            : CMTime(value: 1, timescale: 24)
    }

    func flush(target: Double, fallback: NativeMVCFallback?) {
        decoder = nil
        reason = fallback
        disc?.reset()
        joining = NativeMVCPairing()
        budget = NativeMVCBudget()
        reserve.removeAll()
        lastStereo = nil
        discardBefore = target > 0 ? target : nil
    }

    private func keep(_ sample: CMSampleBuffer) -> Bool {
        guard let lastStereo else { return true }
        return CMTimeCompare(CMSampleBufferGetPresentationTimeStamp(sample), lastStereo) > 0
    }

    /// Keep the usual base decoder warm and only retain its pictures not
    /// already presented as pairs. Failure needs no re-seek, audio flush,
    /// extra clock, or decoding a long GOP on the playback thread.
    func decode(_ packet: UnsafeMutablePointer<AVPacket>?, base: NativeEngineVideoDecoder,
                cancelled: () -> Bool) throws -> [CMSampleBuffer] {
        var start = ProcessInfo.processInfo.systemUptime
        let isBase = packet == nil || packet?.pointee.stream_index == primary.index
        var nals: [NativeMVCNAL]?
        if let packet, reason == nil {
            nals = try? NativeMVCNAL.packet(packet.pointee, lengthSize: isBase ? primary.lengthSize : secondary?.lengthSize ?? 0)
        }
        if isBase {
            var submit = true
            if let packet, let data = packet.pointee.data, packet.pointee.size > 0,
               let stripped = NativeBaseView.extract(UnsafeBufferPointer(start: data, count: Int(packet.pointee.size)),
                                                     lengthSize: primary.lengthSize) {
                submit = !stripped.isEmpty && av_packet_make_writable(packet) >= 0
                if submit {
                    stripped.withUnsafeBufferPointer { packet.pointee.data.update(from: $0.baseAddress!, count: $0.count) }
                    av_shrink_packet(packet, Int32(stripped.count))
                }
            }
            if submit { reserve += ((try? base.decode(packet)) ?? []).filter(keep) }
        }
        if reason != nil { return releaseBase() }

        do {
            guard reserve.count <= 24 else { throw NativeMVCFallback.incomplete }
            if decoder == nil {
                decoder = try NativeMVCDecoder(width: width, height: height, timeBase: primary.timeBase,
                    period: period, parameters: primary.parameters + (secondary?.parameters ?? []),
                    fullRange: fullRange, metadata: metadata)
            }
            guard let decoder else { throw NativeMVCFallback.unsupported }
            var output = [CMSampleBuffer]()
            if let packet {
                guard let nals, let track = isBase ? primary : secondary else { throw NativeMVCFallback.incomplete }
                let pts = try track.time(packet.pointee.pts, in: primary.timeBase)
                var units = try joining.append(nals, pts: pts, duration: packet.pointee.duration, secondary: !isBase)
                if let disc, isBase, units.isEmpty {
                    let wait = ProcessInfo.processInfo.systemUptime
                    let other = try disc.read(pts: pts, cancelled: cancelled)
                    start += ProcessInfo.processInfo.systemUptime - wait
                    units += try joining.append(other, pts: pts, duration: 0, secondary: true)
                }
                for unit in units { output += try decoder.decode(unit) }
                if !units.isEmpty {
                    let elapsed = ProcessInfo.processInfo.systemUptime - start
                    let seconds = units.reduce(0.0) { total, unit in
                        let duration = NativeEngineSamples.time(unit.duration, primary.timeBase, allowZero: false)
                        return total + (duration.isNumeric ? duration.seconds : period.seconds)
                    }
                    if budget.exceeded(seconds: elapsed, duration: seconds) { throw NativeMVCFallback.tooSlow }
                }
            } else {
                guard !joining.hasPending else { throw NativeMVCFallback.incomplete }
                output = try decoder.decode(nil)
            }
            output.removeAll { sample in
                guard let discardBefore else { return false }
                return CMSampleBufferGetPresentationTimeStamp(sample).seconds < discardBefore - 0.001
            }
            if let last = output.last {
                lastStereo = CMSampleBufferGetPresentationTimeStamp(last)
                reserve = reserve.filter(keep)
            }
            return output
        } catch NativeDiscSource.Failure.encrypted {
            throw NativeDiscSource.Failure.encrypted
        } catch {
            if cancelled() { return [] }
            reason = error as? NativeMVCFallback ?? .incomplete
            joining = NativeMVCPairing()
            decoder = nil
            disc?.reset()
            return releaseBase()
        }
    }

    private func releaseBase() -> [CMSampleBuffer] {
        defer { reserve.removeAll() }
        return reserve
    }
}

/// Cues and filename guesses are insufficient: some MKV files place
/// dependent NALs in the primary AVC track, others have another video track.
/// Peek a bounded prefix only, keeping the original packets for a non-seekable
/// stream. A normal AVC title usually stops at its first picture.
struct NativeMVCProbe {
    var primary: Int32
    var secondary: Int32?
    var identified = false

    init(context: UnsafeMutablePointer<AVFormatContext>, selected: Int32,
         videos: [UnsafeMutablePointer<AVStream>], stash: inout [UnsafeMutablePointer<AVPacket>]) {
        primary = selected
        let tracks = videos.prefix(8).compactMap { stream -> NativeMVCTrack? in
            let id = stream.pointee.codecpar.pointee.codec_id
            return id == AV_CODEC_ID_H264 || id == AV_CODEC_ID_NONE ? NativeMVCTrack(stream) : nil
        }
        guard let chosen = tracks.first(where: { $0.index == selected }) else { return }
        identified = chosen.parameters.contains(where: \.subset)
        var base = Set<Int32>(), extensions = Set<Int32>()
        var total = 0
        for _ in 0..<128 {
            guard total < 4 * 1_024 * 1_024, let packet = av_packet_alloc() else { break }
            guard av_read_frame(context, packet) >= 0 else {
                var owned: UnsafeMutablePointer<AVPacket>? = packet
                av_packet_free(&owned)
                break
            }
            stash.append(packet)
            total += max(0, Int(packet.pointee.size))
            let idx = packet.pointee.stream_index
            guard let track = tracks.first(where: { $0.index == idx }),
                  let nals = try? NativeMVCNAL.packet(packet.pointee, lengthSize: track.lengthSize) else { continue }
            if nals.contains(where: \.baseSlice) { base.insert(idx) }
            if nals.contains(where: \.dependent) { extensions.insert(idx) }
            if idx == selected, nals.contains(where: { $0.subset || ($0.kind == 14 && $0.viewID != nil) }) {
                identified = true
            }
            if base.contains(selected), extensions.contains(selected) { identified = true; return }
            if base.contains(selected), let other = extensions.first(where: { !base.contains($0) }) {
                secondary = other
                identified = true
                return
            }
            if extensions.contains(selected), !base.contains(selected), let other = base.first {
                primary = other
                secondary = selected
                identified = true
                return
            }
            if base.count == tracks.count { return }
        }
    }
}
