import Foundation
import CryptoKit
import Libavutil

/// Author complete cue intervals in the native media clock, including cues
/// that began before this segment. Never infer an end from the following cue.
enum NativeSubtitleWebVTT {
    enum Failure: Error, Equatable { case invalidTiming, tooLarge, unsupportedMarkup }

    // Indexed reads and sequential packets must produce the same payload so
    // a restored spanning cue isn't emitted a second time by the demuxer.
    static func subRipPayload(_ source: String) -> (text: String, webVTT: NativeWebVTTCue?) {
        let (body, alignment) = SubtitleParser.subRipAlignment(source)
        let normalized = SubtitleParser.normalizedSubRipMarkup(body)
        guard let settings = alignment.flatMap(NativeASSDialogue.staticAlignmentSettings),
              let cue = try? NativeWebVTTCue(identifier: nil, settings: settings, text: payload(normalized))
        else { return (normalized, nil) }
        return (cue.text, cue)
    }

    struct Adjustment {
        let timing: NativeIndexedSubtitleTiming
        let movie: Range<Int64>

        init(timing: NativeIndexedSubtitleTiming, clockOffset: Double, duration: Double) throws {
            guard let first = Int64(exactly: (clockOffset * 1_000).rounded()), first >= 0,
                  let last = Int64(exactly: ((clockOffset + duration) * 1_000).rounded()), last > first else {
                throw Failure.invalidTiming
            }
            self.timing = timing
            movie = first..<last
        }

        func displayTime(_ authored: Int64) throws -> Int64 {
            let shifted = authored.subtractingReportingOverflow(timing.milliseconds)
            guard !shifted.overflow else { throw Failure.invalidTiming }
            return shifted.partialValue
        }

        func boundary(_ authored: Int64) throws -> Int64 {
            // Clip at the ends of the movie, never at a segment seam.
            let available = min(movie.upperBound, max(movie.lowerBound, authored))
            return try min(movie.upperBound, max(movie.lowerBound, displayTime(available)))
        }
    }

    static func data(cues: [NativeSubtitleCue], intervalStartMilliseconds: Int64,
                     intervalEndMilliseconds: Int64, adjustment: Adjustment? = nil) throws -> Data {
        guard intervalStartMilliseconds >= 0, intervalEndMilliseconds > intervalStartMilliseconds else { throw Failure.invalidTiming }
        let modulus: UInt64 = 1 << 33
        let mpeg = ((UInt64(intervalStartMilliseconds) % modulus) * 90) % modulus
        var output = "WEBVTT\nX-TIMESTAMP-MAP=LOCAL:\(stamp(intervalStartMilliseconds)),MPEGTS:\(mpeg)\n\n"
        var count = 0
        for cue in cues {
            guard cue.timeBase.isPositive, cue.duration > 0 else { throw Failure.invalidTiming }
            let end = cue.start.addingReportingOverflow(cue.duration)
            guard !end.overflow else { throw Failure.invalidTiming }
            let startTime = av_rescale_q_rnd(cue.start, cue.timeBase.avValue, AVRational(num: 1, den: 1_000), AV_ROUND_NEAR_INF)
            let endTime = av_rescale_q_rnd(end.partialValue, cue.timeBase.avValue, AVRational(num: 1, den: 1_000), AV_ROUND_NEAR_INF)
            guard startTime != Int64.min, endTime > startTime else { throw Failure.invalidTiming }
            let first = try adjustment?.boundary(startTime) ?? startTime
            let last = try adjustment?.boundary(endTime) ?? endTime
            guard last > first, last > intervalStartMilliseconds, first < intervalEndMilliseconds else { continue }
            guard count < 1_024, cue.text.utf8.count <= 32_768 else { throw Failure.tooLarge }
            let text = try renderedPayload(for: cue, startMilliseconds: startTime, endMilliseconds: endTime, adjustment: adjustment)
            let identity = cue.webVTT?.settings.map { cue.text + "\0" + $0 } ?? cue.text
            let hash = SHA256.hash(data: Data(identity.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
            let identifier = cue.webVTT?.identifier ?? "vp-\(cue.trackIndex)-\(first)-\(last)-\(hash)"
            let settings = cue.webVTT?.settings.map { " " + $0 } ?? ""
            output += "\(identifier)\n\(stamp(max(0, first))) --> \(stamp(last))\(settings)\n\(text)\n\n"
            guard output.utf8.count <= 512 * 1_024 else { throw Failure.tooLarge }
            count += 1
        }
        return Data(output.utf8)
    }

    static func renderedPayload(for cue: NativeSubtitleCue, startMilliseconds: Int64, endMilliseconds: Int64,
                                adjustment: Adjustment? = nil) throws -> String {
        guard cue.text.utf8.count <= 32_768 else { throw Failure.tooLarge }
        guard let webVTT = cue.webVTT else { return try payload(cue.text) }
        guard webVTT.text == cue.text else { throw Failure.unsupportedMarkup }
        return try webVTT.authoredText(offsetMilliseconds: cue.webVTTClockOffsetMilliseconds,
            startMilliseconds: max(0, startMilliseconds), endMilliseconds: endMilliseconds, adjustment: adjustment)
    }

    private static func stamp(_ value: Int64) -> String {
        String(format: "%02lld:%02lld:%02lld.%03lld", value / 3_600_000, value / 60_000 % 60, value / 1_000 % 60, value % 1_000)
    }

    private static func payload(_ source: String) throws -> String {
        let source = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        guard !source.hasPrefix("\n"), !source.hasSuffix("\n"), !source.contains("\n\n"),
              !source.unicodeScalars.contains(where: { $0.properties.generalCategory == .control && $0 != "\n" && $0 != "\t" }) else { throw Failure.unsupportedMarkup }
        var output = "", stack: [String] = [], index = source.startIndex
        while index < source.endIndex {
            let character = source[index]
            if character == "<", let end = source[index...].firstIndex(of: ">") {
                let token = source[source.index(after: index)..<end].trimmingCharacters(in: .whitespaces).lowercased()
                if ["b", "i", "u"].contains(token) {
                    stack.append(token)
                    output += "<\(token)>"
                    index = source.index(after: end)
                    continue
                } else if token.hasPrefix("/"), ["b", "i", "u"].contains(String(token.dropFirst())) {
                    let tag = String(token.dropFirst())
                    guard stack.popLast() == tag else { throw Failure.unsupportedMarkup }
                    output += "</\(tag)>"
                    index = source.index(after: end)
                    continue
                } else if token == "br" || token == "br/" || token == "br /" {
                    output += "\n"
                    index = source.index(after: end)
                    continue
                } else if token.first?.isLetter == true || token.first == "/" || token.first == "!" {
                    throw Failure.unsupportedMarkup
                }
            }
            if character == "&", let end = source[index...].prefix(16).firstIndex(of: ";") {
                let token = String(source[index...end])
                if ["&amp;", "&lt;", "&gt;", "&nbsp;", "&lrm;", "&rlm;"].contains(token) {
                    output += token
                    index = source.index(after: end)
                    continue
                }
                let scalar: Unicode.Scalar?
                if token == "&quot;" { scalar = "\"" }
                else if token == "&apos;" { scalar = "'" }
                else if token.hasPrefix("&#") {
                    let digits = token.dropFirst(2).dropLast()
                    let isHex = digits.first == "x" || digits.first == "X"
                    let value = UInt32(isHex ? digits.dropFirst() : digits, radix: isHex ? 16 : 10)
                    guard let value, let decoded = Unicode.Scalar(value), decoded.properties.generalCategory != .control else { throw Failure.unsupportedMarkup }
                    scalar = decoded
                } else { scalar = nil }
                if let scalar {
                    switch scalar {
                    case "&": output += "&amp;"
                    case "<": output += "&lt;"
                    case ">": output += "&gt;"
                    default: output.unicodeScalars.append(scalar)
                    }
                    index = source.index(after: end)
                    continue
                }
            }
            switch character {
            case "&": output += "&amp;"
            case "<": output += "&lt;"
            case ">": output += "&gt;"
            default: output.append(character)
            }
            index = source.index(after: index)
        }
        guard stack.isEmpty, !output.hasPrefix("\n"), !output.hasSuffix("\n"), !output.contains("\n\n") else { throw Failure.unsupportedMarkup }
        return output
    }
}

#if DEBUG && targetEnvironment(simulator)
/// Bounded fixture diagnostics, never subtitle text or source authorization.
final class NativeCaptionResourceTrace: @unchecked Sendable {
    enum Owner: Int { case generation, transport }
    enum Phase: Int { case generated = 1, response, headerProcessed, bodyProcessed, headerFailed, bodyFailed }

    let fileURL: URL?
    private let owner: Owner
    private let lock = NSLock()
    private var count = 0
    private var reportedWriteFailure = false

    init(owner: Owner, enabled: Bool? = nil, directory: URL? = nil) {
        self.owner = owner
        let enabled = enabled ?? (FunctionalSimulatorQA.isEnabled
            && ProcessInfo.processInfo.environment["VPSTUDIO_QA_NATIVE_CAPTION_RESOURCE_TRACE"] == "1")
        let directory = enabled ? directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("VPStudio/qa-native-caption-resources", isDirectory: true) : nil
        fileURL = directory?.appendingPathComponent("caption-\(owner.rawValue)-\(UUID().uuidString).jsonl")
    }

    func record(_ resource: NativeMediaLoopbackResource, phase: Phase, bytes: Data,
                requestID: UUID? = nil, status: Int? = nil, isHead: Bool = false,
                bodyRange: Range<Int>? = nil) {
        guard let fileURL, case .subtitle(let track, let sequence) = resource,
              bytes.count <= resource.maximumBytes else { return }
        guard phase != .bodyProcessed || !isHead else { return }
        lock.withLock {
            guard count < 128 else { return }
            count += 1
            var record: [String: Any] = ["owner": owner.rawValue, "phase": phase.rawValue,
                "ordinal": count, "track": track, "sequence": sequence,
                "uptimeMilliseconds": Int64((ProcessInfo.processInfo.systemUptime * 1_000).rounded(.down)),
                "bytes": bytes.count, "sha256": Self.digest(bytes), "head": isHead]
            if let requestID { record["request"] = requestID.uuidString }
            if let status { record["status"] = status }
            if let bodyRange { record["bodyStart"] = bodyRange.lowerBound; record["bodyEnd"] = bodyRange.upperBound }
            if let text = String(data: bytes, encoding: .utf8) {
                let cues = SubtitleParser.parseVTT(text)
                record["cueCount"] = cues.count
                record["cueSampleTruncated"] = cues.count > 64
                record["cues"] = cues.prefix(64).map { cue -> [String: Any] in
                    ["startMilliseconds": Int64((cue.startTime * 1_000).rounded()),
                     "endMilliseconds": Int64((cue.endTime * 1_000).rounded()),
                     "textBytes": cue.text.utf8.count, "textSHA256": Self.digest(Data(cue.text.utf8))]
                }
            }
            do {
                try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                if !FileManager.default.fileExists(atPath: fileURL.path) {
                    guard FileManager.default.createFile(atPath: fileURL.path, contents: nil) else { return }
                }
                let file = try FileHandle(forWritingTo: fileURL)
                defer { try? file.close() }
                _ = try file.seekToEnd()
                try file.write(contentsOf: JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]) + Data([10]))
            } catch {
                if !reportedWriteFailure {
                    reportedWriteFailure = true
                    PlaybackTrace.emit("QA caption resource diagnostics write failed")
                }
            }
        }
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
#endif
