import CoreGraphics
import Foundation
import Libavcodec
import Libavformat
import Libavutil

/// One displayed subtitle: text, or a positioned bitmap on the track's canvas.
struct NativeEngineCue: Equatable, @unchecked Sendable {
    let start: Double
    var end: Double
    let text: String?
    let image: CGImage?
    /// Bitmap position in canvas pixels, top-left origin.
    let frame: CGRect?
    let canvas: CGSize?
    var textPosition: VPTextPosition?

    static func == (a: Self, b: Self) -> Bool {
        a.start == b.start && a.end == b.end && a.text == b.text
            && a.textPosition == b.textPosition && a.frame == b.frame && (a.image == nil) == (b.image == nil)
    }
}

/// Every cue seen so far for one embedded subtitle track. Demuxing runs a
/// few seconds ahead of the clock, so cues exist before they are needed.
final class NativeEngineSubtitleTrack: @unchecked Sendable {
    let index: Int32
    let codec: String
    let language: String?
    let title: String?
    let isBitmap: Bool
    let isDefault: Bool
    let isForced: Bool
    /// How many of the file's streams are its own tracks (not attachments or
    /// cover pictures). FFmpeg makes one stream per Matroska TrackEntry, in
    /// order, so a matching count lets `index` name the same TrackEntry.
    /// (FFmpeg leaves a Matroska stream's `id` at 0: it is not the track number.)
    let trackStreamCount: Int?
    private let lock = NSLock()
    /// Always in order of start time; equal starts keep the order they came in.
    private var cues: [NativeEngineCue] = []
    /// When a picture track's screen was emptied. A set from before that can arrive after it (see
    /// `NativeSubtitleLookback`), and must not stay up. In order, the last ones only.
    private var clears: [Double] = []

    init(index: Int32, codec: String, language: String?, title: String?, isBitmap: Bool, isDefault: Bool, isForced: Bool,
         trackStreamCount: Int? = nil) {
        self.index = index; self.codec = codec; self.language = language; self.title = title
        self.isBitmap = isBitmap; self.isDefault = isDefault; self.isForced = isForced
        self.trackStreamCount = trackStreamCount
    }

    /// Adds a cue. A bitmap cue with no authored end lasts until the next one
    /// (PGS ends a picture with an empty display set). Re-reading after a seek
    /// doesn't duplicate cues.
    func add(_ cue: NativeEngineCue) {
        lock.withLock {
            // Found by halving, not by walking: a typeset film has tens of
            // thousands of cues, and the display reads under this same lock.
            let position = firstPosition { $0 > cue.start }
            let sameStart = firstPosition { $0 >= cue.start }..<position
            if let existing = cues[sameStart].firstIndex(where: {
                $0.text == cue.text && $0.frame == cue.frame && $0.textPosition == cue.textPosition
            }) {
                // Preroll re-decodes open-ended PGS objects. Never undo a
                // clear (or a subsequent set) already seen on the first pass.
                let end = cues[existing].end
                cues[existing].end = isBitmap ? min(end, cue.end) : max(end, cue.end)
                return
            }
            var stored = cue
            if isBitmap {
                closeEarlierSet(at: cue.start)
                // A seek can fill a gap before an already decoded display set.
                if (stored.end == .infinity || codec == "dvb_subtitle"), position < cues.count,
                   cues[position].start < stored.end { stored.end = cues[position].start }
                if stored.end == .infinity || codec == "dvb_subtitle",
                   let cleared = clears.first(where: { $0 > cue.start }), cleared < stored.end { stored.end = cleared }
            } else if stored.end == .infinity, position < cues.count {
                stored.end = cues[position].start
            }
            if !isBitmap, position > 0, cues[position - 1].end == .infinity {
                cues[position - 1].end = cue.start
            }
            cues.insert(stored, at: position)
        }
    }

    /// Ends an open-ended bitmap (an empty PGS display set).
    func clear(at time: Double) {
        lock.withLock {
            closeEarlierSet(at: time)
            guard !clears.contains(time) else { return }
            clears.insert(time, at: clears.firstIndex { $0 > time } ?? clears.count)
            if clears.count > 4_096 { clears.removeFirst() }
        }
    }

    /// All rectangles at one timestamp belong to the same display set.
    private func closeEarlierSet(at time: Double) {
        // A DVB page timeout is an upper bound, not a command to leave
        // the previous page on screen over a newer page or clear.
        var index = firstPosition { $0 >= time }
        guard index > 0 else { return }
        let latest = cues[index - 1].start
        while index > 0 {
            index -= 1
            // On a bitmap track every set was already ended by the one after
            // it, so only the latest can still be open. Text has no such rule.
            if isBitmap, cues[index].start < latest { return }
            if time < cues[index].end, cues[index].end == .infinity || codec == "dvb_subtitle" {
                cues[index].end = time
            }
        }
    }

    /// The first cue whose start passes `test`, or the end. `test` must stay
    /// true once it is true, as the cues are in order.
    private func firstPosition(where test: (Double) -> Bool) -> Int {
        var low = 0, high = cues.count
        while low < high {
            let middle = (low + high) / 2
            if test(cues[middle].start) { high = middle } else { low = middle + 1 }
        }
        return low
    }

    func cues(at time: Double) -> [NativeEngineCue] {
        lock.withLock { cues.filter { $0.start <= time && time < $0.end } }
    }

    func hasCue(startingAt time: Double) -> Bool {
        lock.withLock { cues.contains { abs($0.start - time) < 0.001 } }
    }

    var count: Int { lock.withLock { cues.count } }

    func bitmapParts() -> [VPSubtitlePart] {
        lock.withLock {
            cues.compactMap { cue in
                guard let image = cue.image, let frame = cue.frame, cue.end > cue.start else { return nil }
                return VPSubtitlePart(start: cue.start, end: cue.end, image: image,
                    origin: frame.origin, bitmapCanvasSize: cue.canvas)
            }
        }
    }
}

/// FFmpeg returns ASS events as ReadOrder,Layer,Style,…,Text. Preserve only
/// their picture anchor; the viewer's caption appearance still owns styling.
struct NativeASSPlacement {
    private var width = 384.0
    private var height = 288.0
    private var styles: [String: Int] = [:]

    init(header: String) {
        var legacy = false
        var alignmentColumn = 18
        var nameColumn = 0
        for line in header.split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            let key = pair[0].trimmingCharacters(in: .whitespaces).lowercased()
            if key == "[events]" { break }
            if key == "[v4 styles]" || key == "[v4+ styles]" {
                legacy = key == "[v4 styles]"
                alignmentColumn = legacy ? 12 : 18
                nameColumn = 0
            }
            guard pair.count == 2 else { continue }
            let value = pair[1].trimmingCharacters(in: .whitespaces)
            switch key {
            case "playresx", "playresy":
                guard let number = Double(value), number.isFinite, number > 0 else { continue }
                if key == "playresx" { width = number } else { height = number }
            case "format", "style":
                let fields = value.split(separator: ",", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                if key == "format" {
                    if let name = fields.firstIndex(of: "name"), let alignment = fields.firstIndex(of: "alignment") {
                        nameColumn = name
                        alignmentColumn = alignment
                    }
                } else if fields.indices.contains(nameColumn), fields.indices.contains(alignmentColumn),
                          let number = Int(fields[alignmentColumn]) {
                    styles[fields[nameColumn]] = Self.alignment(number, legacy: legacy)
                }
            default: break
            }
        }
    }

    private static func alignment(_ number: Int, legacy: Bool) -> Int? {
        if !legacy { return (1...9).contains(number) ? number : nil }
        switch number {
        case 1...3: return number
        case 5...7: return number + 2
        case 9...11: return number - 5
        default: return nil
        }
    }

    func position(for event: String) -> VPTextPosition? {
        let fields = event.split(separator: ",", maxSplits: 8, omittingEmptySubsequences: false)
        let style = fields.count == 9 ? fields[2].trimmingCharacters(in: .whitespaces).lowercased() : "default"
        var alignment = styles[style] ?? styles["default"]
        // Conventional bottom-centre dialogue keeps its movable window lane
        // and room ribbon. Explicit overrides, including an2, stay on picture.
        if alignment == 2 { alignment = nil }
        var body = fields.count == 9 ? fields[8] : event[...]
        while let open = body.firstIndex(of: "{") {
            body = body[body.index(after: open)...]
            guard let close = body.firstIndex(of: "}") else { break }
            for raw in body[..<close].split(separator: "\\", omittingEmptySubsequences: false).dropFirst() {
                let tag = raw.trimmingCharacters(in: .whitespaces)
                if tag.hasPrefix("pos("), tag.hasSuffix(")") {
                    let xy = tag.dropFirst(4).dropLast().split(separator: ",", omittingEmptySubsequences: false)
                    guard xy.count == 2, let x = Double(xy[0].trimmingCharacters(in: .whitespaces)),
                          let y = Double(xy[1].trimmingCharacters(in: .whitespaces)), x.isFinite, y.isFinite else { continue }
                    let column = x < width / 3 ? 0 : x < width * 2 / 3 ? 1 : 2
                    let row = y < height / 3 ? 2 : y < height * 2 / 3 ? 1 : 0
                    return Self.position(row * 3 + column + 1)
                }
                let modern = tag.hasPrefix("an")
                if tag.hasPrefix("a"), let number = Int(tag.dropFirst(modern ? 2 : 1)),
                   let anchor = Self.alignment(number, legacy: !modern) {
                    alignment = anchor
                }
            }
            body = body[body.index(after: close)...]
        }
        return alignment.map(Self.position)
    }

    private static func position(_ alignment: Int) -> VPTextPosition {
        let horizontal: [VPTextPosition.Horizontal] = [.leading, .center, .trailing]
        let vertical: [VPTextPosition.Vertical] = [.bottom, .center, .top]
        return VPTextPosition(horizontal: horizontal[(alignment - 1) % 3], vertical: vertical[(alignment - 1) / 3])
    }
}

/// Decodes one subtitle stream's packets into cues.
final class NativeEngineSubtitleDecoder {
    let track: NativeEngineSubtitleTrack
    private var context: UnsafeMutablePointer<AVCodecContext>?
    private let timeBase: AVRational
    private let placement: NativeASSPlacement?
    private var remainingBitmapPixels: Int?
    private(set) var exceededBitmapBudget = false

    static let bitmapCodecs: Set<UInt32> = [AV_CODEC_ID_HDMV_PGS_SUBTITLE.rawValue, AV_CODEC_ID_DVD_SUBTITLE.rawValue,
                                            AV_CODEC_ID_DVB_SUBTITLE.rawValue, AV_CODEC_ID_XSUB.rawValue]

    /// - Parameter track: where the lines go when another decoder already keeps them.
    init?(stream: UnsafeMutablePointer<AVStream>, bitmapPixelLimit: Int? = nil, trackStreamCount: Int? = nil,
          track existing: NativeEngineSubtitleTrack? = nil) {
        remainingBitmapPixels = bitmapPixelLimit
        guard let parameters = stream.pointee.codecpar, parameters.pointee.codec_type == AVMEDIA_TYPE_SUBTITLE else { return nil }
        // Both 6.1 ASS/SSA decoders register under ASS.
        let codecID = parameters.pointee.codec_id == AV_CODEC_ID_SSA ? AV_CODEC_ID_ASS : parameters.pointee.codec_id
        guard let codec = avcodec_find_decoder(codecID),
              let context = avcodec_alloc_context3(codec) else { return nil }
        guard avcodec_parameters_to_context(context, parameters) >= 0 else {
            var owned: UnsafeMutablePointer<AVCodecContext>? = context; avcodec_free_context(&owned); return nil
        }
        context.pointee.codec_id = codecID
        context.pointee.pkt_timebase = stream.pointee.time_base
        guard avcodec_open2(context, codec, nil) >= 0 else {
            var owned: UnsafeMutablePointer<AVCodecContext>? = context; avcodec_free_context(&owned); return nil
        }
        self.context = context
        timeBase = stream.pointee.time_base
        func tag(_ key: String) -> String? {
            av_dict_get(stream.pointee.metadata, key, nil, 0)?.pointee.value.map { String(cString: $0) }
        }
        let id = parameters.pointee.codec_id
        if id == AV_CODEC_ID_ASS || id == AV_CODEC_ID_SSA {
            let size = Int(parameters.pointee.extradata_size)
            var header = ""
            if let data = parameters.pointee.extradata, (1...1_048_576).contains(size) {
                header = String(decoding: UnsafeBufferPointer(start: data, count: size), as: UTF8.self)
            }
            placement = NativeASSPlacement(header: header)
        } else {
            placement = nil
        }
        track = existing ?? NativeEngineSubtitleTrack(
            index: stream.pointee.index, codec: avcodec_get_name(id).map { String(cString: $0) } ?? "subtitle",
            language: tag("language"), title: tag("title"), isBitmap: Self.bitmapCodecs.contains(id.rawValue),
            isDefault: stream.pointee.disposition & AV_DISPOSITION_DEFAULT != 0,
            isForced: stream.pointee.disposition & AV_DISPOSITION_FORCED != 0,
            trackStreamCount: trackStreamCount)
    }

    deinit { avcodec_free_context(&context) }

    /// The streams that are the file's own tracks: not attachments (fonts)
    /// or attached cover pictures, which FFmpeg adds after the tracks.
    static func trackStreamCount(_ streams: [UnsafeMutablePointer<AVStream>]) -> Int {
        streams.filter { stream in
            stream.pointee.codecpar?.pointee.codec_type != AVMEDIA_TYPE_ATTACHMENT
                && stream.pointee.disposition & AV_DISPOSITION_ATTACHED_PIC == 0
        }.count
    }

    /// A line taken from the file by its index, in the stream's own ticks.
    func decode(_ line: Data, at start: Int64, for duration: Int64) {
        guard let count = Int32(exactly: line.count), count > 0, let packet = av_packet_alloc() else { return }
        defer { var owned: UnsafeMutablePointer<AVPacket>? = packet; av_packet_free(&owned) }
        guard av_new_packet(packet, count) >= 0 else { return }
        line.copyBytes(to: packet.pointee.data, count: line.count)
        packet.pointee.pts = start; packet.pointee.dts = start; packet.pointee.duration = duration
        decode(packet)
    }

    func decode(_ packet: UnsafeMutablePointer<AVPacket>) {
        guard let context, !exceededBitmapBudget else { return }
        // XSUB contains absolute millisecond clocks. The 6.1 decoder
        // assumes packet PTS are microseconds, which isn't true for AVI.
        // Let it use the authored clocks without subtracting a second base.
        let absolute = context.pointee.codec_id == AV_CODEC_ID_XSUB
        guard absolute || packet.pointee.pts != Int64.min || packet.pointee.dts != Int64.min else { return }
        var subtitle = AVSubtitle()
        var got: Int32 = 0
        var input = packet.pointee
        if absolute { input.pts = Int64.min }
        guard avcodec_decode_subtitle2(context, &subtitle, &got, &input) >= 0 else { return }
        defer { if got != 0 { avsubtitle_free(&subtitle) } }
        let ticks = packet.pointee.pts != Int64.min ? packet.pointee.pts : packet.pointee.dts
        let base = absolute ? 0 : Double(ticks) * Double(timeBase.num) / Double(timeBase.den)
        guard base.isFinite else { return }
        let start = base + Double(subtitle.start_display_time) / 1_000
        let packetEnd = packet.pointee.duration > 0
            ? base + Double(packet.pointee.duration) * Double(timeBase.num) / Double(timeBase.den) : nil
        var end: Double
        if subtitle.end_display_time > 0, subtitle.end_display_time != UInt32.max {
            end = base + Double(subtitle.end_display_time) / 1_000
        } else if let packetEnd, !track.isBitmap {
            end = packetEnd
        } else {
            end = .infinity
        }
        // An incomplete display set isn't a clear event.
        guard got != 0 else { return }
        if subtitle.num_rects == 0 {
            if track.isBitmap { track.clear(at: start) }
            return
        }
        if end <= start { end = start + 0.04 }
        let width = Double(context.pointee.width > 0 ? context.pointee.width : 1_920)
        let height = Double(context.pointee.height > 0 ? context.pointee.height : 1_080)
        var texts: [String] = []
        for index in 0..<Int(subtitle.num_rects) {
            guard let rect = subtitle.rects?[index]?.pointee else { continue }
            switch rect.type {
            case SUBTITLE_BITMAP:
                if let remainingBitmapPixels {
                    let pixels = Int(rect.w) * Int(rect.h)
                    guard pixels > 0, pixels <= remainingBitmapPixels, pixels <= 4 * 1_024 * 1_024,
                          track.count < SubtitleParser.maximumCueCount else {
                        exceededBitmapBudget = true
                        return
                    }
                    self.remainingBitmapPixels = remainingBitmapPixels - pixels
                }
                if let image = Self.image(rect) {
                    track.add(NativeEngineCue(start: start, end: end, text: nil, image: image,
                        frame: CGRect(x: Int(rect.x), y: Int(rect.y), width: Int(rect.w), height: Int(rect.h)),
                        canvas: CGSize(width: width, height: height)))
                }
            case SUBTITLE_ASS:
                guard let ass = rect.ass else { continue }
                let event = String(cString: ass)
                let text = Self.plainText(fromASS: event)
                if !text.isEmpty, let position = placement?.position(for: event) {
                    track.add(NativeEngineCue(start: start, end: end, text: text, image: nil, frame: nil,
                                              canvas: nil, textPosition: position))
                } else {
                    texts.append(text)
                }
            case SUBTITLE_TEXT:
                if let text = rect.text { texts.append(String(cString: text)) }
            default:
                break
            }
        }
        let text = texts.filter { !$0.isEmpty }.joined(separator: "\n")
        if !text.isEmpty {
            track.add(NativeEngineCue(start: start, end: end, text: text, image: nil, frame: nil, canvas: nil))
        }
    }

    /// ASS dialogue payload → display text: drop the 8 leading fields and override tags.
    static func plainText(fromASS line: String) -> String {
        var fields = line.split(separator: ",", maxSplits: 8, omittingEmptySubsequences: false)
        let body = fields.count == 9 ? String(fields.removeLast()) : line
        var out = ""
        var depth = 0
        var iterator = body.makeIterator()
        while let character = iterator.next() {
            if character == "{" { depth += 1; continue }
            if character == "}" { depth = max(0, depth - 1); continue }
            if depth > 0 { continue }
            if character == "\\" {
                guard let next = iterator.next() else { break }
                switch next {
                case "N", "n": out.append("\n")
                case "h": out.append("\u{00A0}")
                default: out.append(character); out.append(next)
                }
                continue
            }
            out.append(character)
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Palette-indexed bitmap → premultiplied RGBA image.
    static func image(_ rect: AVSubtitleRect) -> CGImage? {
        let width = Int(rect.w), height = Int(rect.h)
        guard width > 0, height > 0, width <= 8_192, height <= 8_192,
              let indices = rect.data.0, let palette = rect.data.1, rect.linesize.0 >= rect.w else { return nil }
        let colours = UnsafeRawPointer(palette).assumingMemoryBound(to: UInt32.self)
        let count = max(1, min(256, Int(rect.nb_colors)))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let index = Int(indices[y * Int(rect.linesize.0) + x])
                guard index < count else { continue }
                // FFmpeg palettes are native-endian 0xAARRGGBB.
                let argb = colours[index]
                let a = UInt32((argb >> 24) & 0xFF)
                let offset = (y * width + x) * 4
                pixels[offset] = UInt8(((argb >> 16) & 0xFF) * a / 255)
                pixels[offset + 1] = UInt8(((argb >> 8) & 0xFF) * a / 255)
                pixels[offset + 2] = UInt8((argb & 0xFF) * a / 255)
                pixels[offset + 3] = UInt8(a)
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
