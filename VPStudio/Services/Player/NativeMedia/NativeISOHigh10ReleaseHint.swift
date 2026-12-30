import Foundation

/// A release-name hint for the native ISO bridge, not evidence of a
/// playable profile. The indexed source still has to prove its video.
enum NativeISOHigh10ReleaseHint {
    static func matches(fileName: String) -> Bool {
        let name = (fileName as NSString).deletingPathExtension.lowercased()
        let tokens = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        if tokens.contains(where: { $0 == "hi10p" || $0 == "high10" }) { return true }

        func token(at index: Int) -> Substring? {
            tokens.indices.contains(index) ? tokens[index] : nil
        }

        // A bare 10-bit label also describes HEVC, AV1 and VP9. Only
        // recognise the expanded spelling next to an explicit AVC token.
        for index in tokens.indices {
            switch tokens[index] {
            case "hevc", "h265", "x265", "hev1", "hvc1", "av1", "av01", "vp9", "vp09", "xvid", "divx":
                return false
            case "h", "x":
                if token(at: index + 1) == "265" { return false }
            default:
                break
            }
        }

        func isHigh10(startingAt index: Int) -> Bool {
            let first = token(at: index), second = token(at: index + 1)
            return first == "10bit" || (first == "10" && second == "bit") ||
                (first == "high" && second == "10")
        }

        for index in tokens.indices {
            let codecLength: Int
            switch tokens[index] {
            case "avc", "avc1", "h264", "x264":
                codecLength = 1
            case "h", "x":
                guard token(at: index + 1) == "264" else { continue }
                codecLength = 2
            default:
                continue
            }
            if isHigh10(startingAt: index + codecLength) || token(at: index - 1) == "10bit" ||
                (token(at: index - 2) == "10" && token(at: index - 1) == "bit") ||
                (token(at: index - 2) == "high" && token(at: index - 1) == "10") {
                return true
            }
        }
        return false
    }
}
