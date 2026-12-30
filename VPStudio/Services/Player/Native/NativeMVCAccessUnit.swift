import Foundation
import Libavcodec
import Libavformat
import Libavutil

enum NativeMVCFallback: Error, Equatable, Sendable {
    case unsupported, interlaced, incomplete, tooSlow

    var explanation: String {
        switch self {
        case .unsupported: "Playing in 2D. This 3D format isn’t supported."
        case .interlaced: "Playing in 2D. This video uses interlaced 3D."
        case .incomplete: "Playing in 2D. The second view is missing or incomplete."
        case .tooSlow: "Playing in 2D. This device couldn't play both views smoothly."
        }
    }
}

/// Bytes include the NAL header, never the Annex B or avcC delimiter.
/// An MVC prefix can be on either track; it belongs before the base slice.
struct NativeMVCNAL {
    let bytes: [UInt8]
    var kind: UInt8 { bytes[0] & 31 }
    var baseSlice: Bool { kind == 1 || kind == 5 }
    var parameter: Bool { kind == 7 || kind == 8 || kind == 15 }
    var viewID: Int? {
        guard kind == 14 || kind == 20, bytes.count >= 4, bytes[1] & 0x80 == 0 else { return nil }
        return Int(bytes[2]) << 2 | Int(bytes[3] >> 6)
    }
    var dependent: Bool { kind == 20 && viewID != nil }
    var subset: Bool { kind == 15 && bytes.count > 1 && NativeBaseView.multiviewProfile(Int32(bytes[1])) }

    init(_ bytes: [UInt8]) throws {
        guard !bytes.isEmpty, bytes[0] & 0x80 == 0 else { throw NativeMVCFallback.incomplete }
        self.bytes = bytes
    }

    static func split(_ data: UnsafeBufferPointer<UInt8>, lengthSize: Int) throws -> [Self] {
        guard let bytes = data.baseAddress, (1...8_388_608).contains(data.count),
              (0...4).contains(lengthSize) else { throw NativeMVCFallback.incomplete }
        var result = [Self]()
        func emit(_ begin: Int, _ end: Int) throws {
            guard result.count < 512, begin < end else { throw NativeMVCFallback.incomplete }
            try result.append(Self(Array(data[begin..<end])))
        }
        if lengthSize > 0 {
            var offset = 0
            while offset < data.count {
                guard data.count - offset >= lengthSize else { throw NativeMVCFallback.incomplete }
                var n = 0
                for i in offset..<(offset + lengthSize) { n = n << 8 | Int(bytes[i]) }
                offset += lengthSize
                guard n <= data.count - offset else { throw NativeMVCFallback.incomplete }
                try emit(offset, offset + n)
                offset += n
            }
        } else {
            var offset = 2, start: Int?
            while offset < data.count, let one = memchr(bytes + offset, 1, data.count - offset) {
                let i = bytes.distance(to: one.assumingMemoryBound(to: UInt8.self))
                offset = i + 1
                guard bytes[i - 2] == 0, bytes[i - 1] == 0 else { continue }
                if let start {
                    var end = i - 2
                    while end > start && bytes[end - 1] == 0 { end -= 1 }
                    try emit(start, end)
                }
                start = offset
            }
            guard let start else { throw NativeMVCFallback.incomplete }
            try emit(start, data.count)
        }
        return result
    }

    static func packet(_ packet: AVPacket, lengthSize: Int) throws -> [Self] {
        guard let data = packet.data, packet.size > 0 else { throw NativeMVCFallback.incomplete }
        return try split(UnsafeBufferPointer(start: data, count: Int(packet.size)), lengthSize: lengthSize)
    }
}

struct NativeMVCTrack {
    let index: Int32
    let timeBase: AVRational
    let lengthSize: Int
    let parameters: [NativeMVCNAL]

    init(_ stream: UnsafeMutablePointer<AVStream>) {
        index = stream.pointee.index
        timeBase = stream.pointee.time_base
        let codec = stream.pointee.codecpar.pointee
        guard let bytes = codec.extradata, (4...1_048_576).contains(codec.extradata_size) else {
            lengthSize = 0
            parameters = []
            return
        }
        let data = UnsafeBufferPointer(start: bytes, count: Int(codec.extradata_size))
        if data[0] == 1 && data.count >= 7 {
            lengthSize = Int(data[4] & 3) + 1
            parameters = Self.configuration(data)
        } else {
            lengthSize = 0
            parameters = (try? NativeMVCNAL.split(data, lengthSize: 0).filter(\.parameter)) ?? []
        }
    }

    static func configuration(_ data: UnsafeBufferPointer<UInt8>) -> [NativeMVCNAL] {
        guard data.count >= 7, data[0] == 1 else { return [] }
        var at = 5, result = [NativeMVCNAL]()
        for mask: UInt8 in [31, 255] {
            guard at < data.count else { return [] }
            let count = data[at] & mask
            at += 1
            for _ in 0..<count {
                guard at + 2 <= data.count else { return [] }
                let n = Int(data[at]) << 8 | Int(data[at + 1])
                at += 2
                guard n > 0, n <= data.count - at,
                      let unit = try? NativeMVCNAL(Array(data[at..<(at + n)])) else { return [] }
                if unit.parameter { result.append(unit) }
                at += n
            }
        }
        return result
    }

    func time(_ stamp: Int64, in base: AVRational) throws -> Int64 {
        guard stamp != Int64.min, timeBase.num > 0, timeBase.den > 0, base.num > 0, base.den > 0 else {
            throw NativeMVCFallback.incomplete
        }
        let ticks = av_rescale_q(stamp, timeBase, base)
        guard ticks != Int64.min, av_compare_ts(stamp, timeBase, ticks, base) == 0 else {
            throw NativeMVCFallback.incomplete
        }
        return ticks
    }
}

/// Packets from different tracks can arrive in either order. Only the
/// order of primary pictures is decode order; neither DTS nor PTS sorting
/// recovers that order after a track switch. One instance per generation.
struct NativeMVCPairing {
    struct Unit {
        let pts: Int64
        let duration: Int64
        let nals: [NativeMVCNAL]
    }

    private var base = [Unit]()
    private var other = [Int64: [NativeMVCNAL]]()
    private var bytes = 0
    private var dependentID: Int?
    var hasPending: Bool { !base.isEmpty || !other.isEmpty }

    mutating func append(_ nals: [NativeMVCNAL], pts: Int64, duration: Int64,
                         secondary: Bool = false) throws -> [Unit] {
        let primary = nals.contains(where: \.baseSlice)
        let extensionSlice = nals.contains(where: \.dependent)
        guard pts != Int64.min, primary || extensionSlice,
              !secondary || (!primary && extensionSlice) else { throw NativeMVCFallback.incomplete }
        guard !nals.contains(where: { ($0.kind == 14 || $0.kind == 20) && $0.viewID == nil }) else {
            throw NativeMVCFallback.unsupported
        }
        for unit in nals where unit.dependent {
            guard let id = unit.viewID, id != 0, dependentID == nil || dependentID == id else {
                throw NativeMVCFallback.unsupported
            }
            dependentID = id
        }
        bytes += nals.reduce(0) { $0 + $1.bytes.count }
        if primary {
            guard !base.contains(where: { $0.pts == pts }) else { throw NativeMVCFallback.incomplete }
            base.append(Unit(pts: pts, duration: duration, nals: nals.filter { !$0.dependent }))
        }
        if extensionSlice {
            guard other[pts] == nil else { throw NativeMVCFallback.incomplete }
            other[pts] = primary ? nals.filter(\.dependent) : nals
        }
        guard base.count <= 16, other.count <= 16, bytes <= 16 * 1_024 * 1_024 else {
            throw NativeMVCFallback.incomplete
        }
        var complete = [Unit]()
        while let first = base.first, let second = other.removeValue(forKey: first.pts) {
            base.removeFirst()
            let all = first.nals + second
            bytes -= all.reduce(0) { $0 + $1.bytes.count }
            // Keep multiple base slice prefixes adjacent to their slices.
            // A separate dependent track may carry the prefix instead.
            let parameters = all.filter(\.parameter)
            let prefixes = first.nals.contains(where: { $0.kind == 14 }) ? [] : second.filter { $0.kind == 14 }
            let slices = first.nals.filter { $0.baseSlice || $0.kind == 14 }
            let ordered = parameters + prefixes + slices + second.filter(\.dependent)
            complete.append(Unit(pts: first.pts, duration: first.duration, nals: ordered))
        }
        return complete
    }
}

struct NativeMVCBudget {
    private var samples = [Double]()
    private var previousOverrun = false

    /// Only decoder work goes into this window. Two consecutive over-budget
    /// windows avoid abandoning stereo for a single expensive keyframe.
    mutating func exceeded(seconds: Double, duration: Double) -> Bool {
        guard seconds.isFinite, duration.isFinite, duration > 0 else { return false }
        samples.append(seconds / duration)
        guard samples.count == 8 else { return false }
        let over = samples.reduce(0, +) > 8 * 1.10
        samples.removeAll(keepingCapacity: true)
        defer { previousOverrun = over }
        return previousOverrun && over
    }
}
