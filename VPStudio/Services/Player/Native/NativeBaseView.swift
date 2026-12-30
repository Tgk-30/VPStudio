import Foundation
import Libavcodec

/// Keep ordinary AVC NAL units. This is not a second-view decoder:
/// discard the MVC-only extension data before submitting base pictures.
enum NativeBaseView {
    static func multiviewProfile(_ profile: Int32) -> Bool {
        profile == FF_PROFILE_H264_MULTIVIEW_HIGH || profile == FF_PROFILE_H264_STEREO_HIGH
    }

    /// A nil result means the packet can be passed through unchanged.
    /// A zero count means it contained only dependent-view data.
    static func extract(_ bytes: UnsafeBufferPointer<UInt8>, lengthSize: Int) -> [UInt8]? {
        guard bytes.count >= 4, bytes.count <= 64 * 1_024 * 1_024 else { return nil }
        var kept = [UInt8](), from = 0
        func visit(start: Int, payload: Int, end: Int) {
            guard end - payload >= 2 else { return }
            let kind = bytes[payload] & 31, extensionByte = bytes[payload + 1]
            let viewExtension = (kind == 14 || kind == 20) && end - payload >= 4 && extensionByte & 0x80 == 0
            let subset = kind == 15 && multiviewProfile(Int32(extensionByte))
            guard viewExtension || subset else { return }
            kept.append(contentsOf: bytes[from..<start])
            from = end
        }
        if (1...4).contains(lengthSize) {
            var start = 0
            while bytes.count - start >= lengthSize {
                let payload = start + lengthSize
                var size = 0
                for i in start..<payload { size = size << 8 | Int(bytes[i]) }
                guard size > 0, size <= bytes.count - payload else { return nil }
                visit(start: start, payload: payload, end: payload + size)
                start = payload + size
            }
            guard start == bytes.count else { return nil }
        } else {
            // Annex B. Search for 01 and check the preceding zeroes.
            guard let base = bytes.baseAddress else { return nil }
            var i = 2, previous: (start: Int, payload: Int)?
            while i < bytes.count, let hit = memchr(base + i, 1, bytes.count - i) {
                let end = base.distance(to: hit.assumingMemoryBound(to: UInt8.self))
                i = end + 1
                guard bytes[end - 1] == 0, bytes[end - 2] == 0 else { continue }
                let start = end >= 3 && bytes[end - 3] == 0 ? end - 3 : end - 2
                if let previous { visit(start: previous.start, payload: previous.payload, end: start) }
                previous = (start, i)
            }
            if let previous { visit(start: previous.start, payload: previous.payload, end: bytes.count) }
        }
        guard from > 0 else { return nil }
        kept.append(contentsOf: bytes[from...])
        return kept
    }
}
