import Foundation

/// Timing only. Do not carry server addresses, display strings or IDs onto
/// the playback clock. These markers offer a button, never automatic Next.
struct ServerSkipMarker: Sendable, Hashable {
    enum Kind: Sendable { case intro, credits }
    let kind: Kind
    let start: Double
    let end: Double

    static func merge(_ segments: [Self], into authored: [PlayerSkipMarkerPolicy.Marker],
                      duration: Double) -> [PlayerSkipMarkerPolicy.Marker] {
        guard duration.isFinite, duration > 0, !segments.isEmpty else { return authored }
        var result = authored
        for segment in segments.prefix(64) {
            guard segment.start.isFinite, segment.end.isFinite, segment.start >= 0, segment.end <= duration,
                  segment.end - segment.start >= PlayerSkipMarkerPolicy.minimumSegmentDuration else { continue }
            let position = segment.start / duration
            switch segment.kind {
            case .intro:
                guard PlayerSkipMarkerPolicy.isWithinLeadingWindow(startTime: segment.start, position: position),
                      segment.end - segment.start <= PlayerSkipMarkerPolicy.maximumLeadingSegmentDuration else { continue }
            case .credits:
                guard position >= PlayerSkipMarkerPolicy.trailingWindowFraction else { continue }
            }
            guard !result.contains(where: { $0.startTime < segment.end && $0.endTime > segment.start }) else { continue }
            result.append(.init(kind: segment.kind == .intro ? .intro : .credits,
                                startTime: segment.start, endTime: segment.end))
        }
        return result.sorted { $0.startTime < $1.startTime }
    }
}

/// Optional server metadata must never make a playable file disappear.
struct ServerMarkerRows: Decodable {
    private struct Row: Decodable {
        let type: String?
        let startTimeOffset, endTimeOffset: Int64?
        let ItemId, `Type`: String?
        let StartTicks, EndTicks: Int64?
        let MarkerType: String?
        let StartPositionTicks: Int64?
    }

    private var rows: [Row] = []

    init(from decoder: Decoder) {
        guard var list = try? decoder.unkeyedContainer(), (list.count ?? 0) <= 512 else { return }
        while !list.isAtEnd, rows.count < 512 {
            guard let row = try? list.decode(Row.self) else { rows = []; return }
            rows.append(row)
        }
    }

    var plex: [ServerSkipMarker] {
        rows.compactMap { row in
            guard let start = row.startTimeOffset, let end = row.endTimeOffset,
                  row.type == "intro" || row.type == "credits" else { return nil }
            return .init(kind: row.type == "intro" ? .intro : .credits,
                         start: Double(start) / 1000, end: Double(end) / 1000)
        }
    }

    func emby(runtime: Int64?) -> [ServerSkipMarker] {
        var segments: [ServerSkipMarker] = []
        var intro: Int64?
        for row in rows {
            guard let time = row.StartPositionTicks, time >= 0 else { continue }
            switch row.MarkerType {
            case "IntroStart": intro = time
            case "IntroEnd":
                if let start = intro, start < time {
                    segments.append(.init(kind: .intro, start: Double(start) / 10_000_000, end: Double(time) / 10_000_000))
                }
                intro = nil
            case "CreditsStart":
                if let runtime, time < runtime {
                    segments.append(.init(kind: .credits, start: Double(time) / 10_000_000, end: Double(runtime) / 10_000_000))
                }
            default: break
            }
        }
        return segments
    }

    static func jellyfinID(_ value: String) -> String? {
        if let uuid = UUID(uuidString: value) { return uuid.uuidString.replacingOccurrences(of: "-", with: "").lowercased() }
        guard value.utf8.count == 32, value.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return value.lowercased()
    }

    static func jellyfin(_ data: Data, itemID: String) -> [ServerSkipMarker] {
        struct Reply: Decodable { let Items: ServerMarkerRows }
        guard let id = jellyfinID(itemID), let reply = try? JSONDecoder().decode(Reply.self, from: data) else { return [] }
        return reply.Items.rows.compactMap { row in
            guard let owner = row.ItemId, jellyfinID(owner) == id,
                  let start = row.StartTicks, let end = row.EndTicks,
                  row.Type == "Intro" || row.Type == "Outro" else { return nil }
            return .init(kind: row.Type == "Intro" ? .intro : .credits,
                         start: Double(start) / 10_000_000, end: Double(end) / 10_000_000)
        }
    }
}

extension ServerLibrary {
    /// One optional, bounded read of the opened item. Other server types
    /// already provide their markers in the library or part response.
    func skipMarkers(for video: ServerVideo) async -> [ServerSkipMarker] {
        guard kind == .jellyfin else { return video.markers }
        guard let item = ServerMarkerRows.jellyfinID(video.itemID),
              var lookup = try? request("MediaSegments/" + item) else { return [] }
        lookup.timeoutInterval = 2
        guard let reply = try? await http.send(lookup, maximum: 128 * 1024) else { return [] }
        return ServerMarkerRows.jellyfin(reply.data, itemID: item)
    }
}
