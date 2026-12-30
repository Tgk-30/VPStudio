import Foundation

/// Read the writer's actual tfdt/trun clock, not an estimated source duration.
/// Each NativeFragmentMuxer owns one track; ambiguous/malformed output fails.
struct NativeFragmentTiming: Equatable, Sendable {
    enum Failure: Error { case invalidFragment }
    let decodeTime: Int64
    let duration: Int64
    let sampleCount: Int
    let minimumSampleDuration: Int64
    let sequenceNumber: UInt32?

    init(fragment: Data) throws {
        let reader = Reader(data: fragment)
        let top = try reader.boxes(in: 0..<fragment.count)
        let moofs = top.filter { $0.type == "moof" }
        guard moofs.count == 1, top.contains(where: { $0.type == "mdat" }) else { throw Failure.invalidFragment }
        let children = try reader.boxes(in: moofs[0].payload)
        let fragmentHeaders = children.filter { $0.type == "mfhd" }
        guard fragmentHeaders.count <= 1 else { throw Failure.invalidFragment }
        if let header = fragmentHeaders.first {
            guard header.payload.count == 8,
                  try reader.integer(at: header.payload.lowerBound, width: 4, in: header.payload) == 0 else { throw Failure.invalidFragment }
            let number = try reader.integer(at: header.payload.lowerBound + 4, width: 4, in: header.payload)
            guard number > 0 else { throw Failure.invalidFragment }
            sequenceNumber = UInt32(number)
        } else { sequenceNumber = nil }
        let trafs = children.filter { $0.type == "traf" }
        guard trafs.count == 1 else { throw Failure.invalidFragment }
        let boxes = try reader.boxes(in: trafs[0].payload)
        let headers = boxes.filter { $0.type == "tfhd" }, clocks = boxes.filter { $0.type == "tfdt" }
        let runs = boxes.filter { $0.type == "trun" }
        guard headers.count == 1, clocks.count == 1, !runs.isEmpty else { throw Failure.invalidFragment }
        let header = headers[0].payload
        let headerFull = try reader.integer(at: header.lowerBound, width: 4, in: header)
        let flags = headerFull & 0xFF_FFFF
        guard headerFull >> 24 == 0, flags & ~0x02_003B == 0 else { throw Failure.invalidFragment }
        var cursor = header.lowerBound + 8
        if flags & 1 != 0 { cursor += 8 }
        if flags & 2 != 0 { cursor += 4 }
        let defaultDuration = flags & 8 != 0 ? try reader.integer(at: cursor, width: 4, in: header) : nil
        if flags & 8 != 0 { cursor += 4 }
        if flags & 0x10 != 0 { cursor += 4 }
        if flags & 0x20 != 0 { cursor += 4 }
        guard cursor == header.upperBound else { throw Failure.invalidFragment }
        let clock = clocks[0].payload
        let version = try reader.integer(at: clock.lowerBound, width: 1, in: clock)
        guard version <= 1, clock.count == (version == 1 ? 12 : 8) else { throw Failure.invalidFragment }
        let start = try reader.integer(at: clock.lowerBound + 4, width: version == 1 ? 8 : 4, in: clock)
        var total: UInt64 = 0, samples = 0, minimum = UInt64.max
        for run in runs {
            let range = run.payload
            let full = try reader.integer(at: range.lowerBound, width: 4, in: range)
            let flags = full & 0xFF_FFFF
            guard full >> 24 <= 1, flags & ~0xF05 == 0 else { throw Failure.invalidFragment }
            let count = try reader.integer(at: range.lowerBound + 4, width: 4, in: range)
            guard count > 0, count <= UInt64(65_536 - samples) else { throw Failure.invalidFragment }
            samples += Int(count)
            var cursor = range.lowerBound + 8
            if flags & 1 != 0 { cursor += 4 }
            if flags & 4 != 0 { cursor += 4 }
            for _ in 0..<Int(count) {
                let duration: UInt64
                if flags & 0x100 != 0 {
                    duration = try reader.integer(at: cursor, width: 4, in: range)
                    cursor += 4
                } else if let defaultDuration { duration = defaultDuration }
                else { throw Failure.invalidFragment }
                guard duration > 0 else { throw Failure.invalidFragment }
                minimum = min(minimum, duration)
                let sum = total.addingReportingOverflow(duration)
                guard !sum.overflow else { throw Failure.invalidFragment }
                total = sum.partialValue
                if flags & 0x200 != 0 { cursor += 4 }
                if flags & 0x400 != 0 { cursor += 4 }
                if flags & 0x800 != 0 { cursor += 4 }
            }
            guard cursor == range.upperBound else { throw Failure.invalidFragment }
        }
        let end = start.addingReportingOverflow(total)
        guard !end.overflow, end.partialValue <= UInt64(Int64.max) else { throw Failure.invalidFragment }
        decodeTime = Int64(start)
        duration = Int64(total)
        sampleCount = samples
        minimumSampleDuration = Int64(minimum)
    }

    private struct Reader {
        struct Box { let type: String; let payload: Range<Int> }
        let data: Data
        func integer(at offset: Int, width: Int, in range: Range<Int>) throws -> UInt64 {
            guard offset >= range.lowerBound, width <= range.upperBound - offset, offset <= range.upperBound else { throw Failure.invalidFragment }
            return (offset..<(offset + width)).reduce(0) { ($0 << 8) | UInt64(data[data.startIndex + $1]) }
        }
        func boxes(in range: Range<Int>) throws -> [Box] {
            var cursor = range.lowerBound, result: [Box] = []
            while cursor < range.upperBound {
                guard result.count < 256 else { throw Failure.invalidFragment }
                let shortSize = try integer(at: cursor, width: 4, in: range)
                let header = shortSize == 1 ? 16 : 8
                let size = shortSize == 1 ? try integer(at: cursor + 8, width: 8, in: range) : shortSize
                guard size >= UInt64(header), size <= UInt64(range.upperBound - cursor) else { throw Failure.invalidFragment }
                let typeBytes = try integer(at: cursor + 4, width: 4, in: range)
                let type = String(bytes: (0..<4).map { UInt8((typeBytes >> (24 - $0 * 8)) & 255) }, encoding: .ascii) ?? ""
                result.append(Box(type: type, payload: (cursor + header)..<(cursor + Int(size))))
                cursor += Int(size)
            }
            return result
        }
    }
}
