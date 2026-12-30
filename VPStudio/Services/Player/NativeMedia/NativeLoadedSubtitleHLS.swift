import Foundation

/// A nonzero title adjustment, anchored to the embedded selection at Expand.
/// Imports have their own offsets; the ordinary window keeps its original cache.
struct NativeIndexedSubtitleTiming: Equatable, Sendable {
    let track: Int32
    let milliseconds: Int64

    init?(track: Int32?, milliseconds: Int) {
        guard let track, (0..<32).contains(track), milliseconds != 0,
              PlayerSubtitleSyncPolicy.clamped(milliseconds) == milliseconds else { return nil }
        self.track = track
        self.milliseconds = Int64(milliseconds)
    }
}

/// An alternate manifest for the same VOD generation. The picture and audio
/// always come from the original provider and cache.
struct NativeLoadedSubtitleHLS: Sendable {
    static let maximumRenditions = 8

    struct Source: Sendable {
        let id: Int
        let name: String
        let language: String
        let offset: TimeInterval
        let cues: [SubtitleParser.SubtitleCue]
        let styles: [Int: NativeWindowCaptionContent.StyledCue]
        let mediaInterval: Range<TimeInterval>?

        init(id: Int, name: String, language: String, offset: TimeInterval,
             cues: [SubtitleParser.SubtitleCue], styles: [Int: NativeWindowCaptionContent.StyledCue] = [:],
             mediaInterval: Range<TimeInterval>? = nil) {
            self.id = id
            self.name = name
            self.language = language
            self.offset = offset
            self.cues = cues
            self.styles = styles
            self.mediaInterval = mediaInterval
        }
    }

    struct Choice: Sendable {
        let id: Int
        let track: Int32
        let name: String
        let language: String

        init(source: Source, track: Int32) {
            id = source.id
            self.track = track
            let safe = source.name.unicodeScalars.prefix(96).map { scalar -> String in
                switch scalar.properties.generalCategory {
                case .control, .format, .lineSeparator, .paragraphSeparator: return " "
                default: return scalar == "\"" ? "’" : String(scalar)
                }
            }.joined().split(whereSeparator: \.isWhitespace).joined(separator: " ")
            name = safe.isEmpty ? "Loaded subtitle \(track + 1)" : "\(safe) · Loaded \(track + 1)"
            language = source.language
        }
    }

    let choices: [Choice]
    let indexedTiming: NativeIndexedSubtitleTiming?
    private let timedTracks: Set<Int32>
    private let playlists: [NativeMediaLoopbackResource: Data]
    private let boundaries: [Int64]
    private struct CueTrack: Sendable {
        let cues: [NativeSubtitleCue]
        let refreshesWhileVisible: Bool
        let forcedTrack: Int32?
    }
    private let cueTracks: [Int32: CueTrack]

    init(plan: NativeMediaVODPlan, sources: [Source], requiredID: Int?, sourceTime: TimeInterval,
         indexedTiming: NativeIndexedSubtitleTiming? = nil) throws {
        var plan = plan
        try plan.preferStartup(at: sourceTime)
        let used = Set(plan.manifest.tracks.map(\.index))
        let slots = (0...31).map(Int32.init).filter { !used.contains($0) }
        guard let duration = plan.boundaries.last,
              let master = plan.playlists[.master],
              let video = plan.playlists[.playlist(track: plan.videoIndex)],
              let masterText = String(data: master, encoding: .utf8),
              let videoText = String(data: video, encoding: .utf8) else { throw NativeMediaVODPlan.Failure.unsupportedInventory }
        let shift = Double(plan.manifest.timestampShiftMicroseconds) / 1_000
        let boundaries = plan.boundaries.map { Int64(($0 * 1_000 + shift).rounded()) }
        guard boundaries.count >= 2, boundaries[0] >= 0 else { throw NativeMediaVODPlan.Failure.invalidTiming }
        var cueTracks: [Int32: CueTrack] = [:]
        var choices: [Choice] = []
        let limit = min(Self.maximumRenditions, slots.count)
        for source in sources.prefix(Self.maximumRenditions) where choices.count < limit {
            let track = slots[choices.count]
            do {
                let forcedTrack = try plan.forcedTrack(forLoadedLanguage: source.language)
                cueTracks[track] = try Self.prepare(source, track: track, duration: duration, shift: shift,
                                                   boundaries: boundaries, forcedTrack: forcedTrack)
                choices.append(.init(source: source, track: track))
            } catch {
                try Task.checkCancellation()
                // An unrelated cue file must not take down the selected
                // rendition. Never silently choose a different required track.
                if source.id == requiredID { throw error }
            }
        }
        if let indexedTiming {
            let tracks = Set(plan.subtitleRenditions.values.map(\.track))
            guard requiredID == nil, tracks.contains(indexedTiming.track) else {
                throw NativeMediaVODPlan.Failure.unsupportedInventory
            }
            timedTracks = tracks
        } else {
            timedTracks = []
        }
        self.indexedTiming = indexedTiming
        guard indexedTiming != nil || !choices.isEmpty, requiredID.map({ id in choices.contains(where: { $0.id == id }) }) ?? true
        else { throw NativeMediaVODPlan.Failure.unsupportedInventory }
        var playlists = plan.playlists
        if !choices.isEmpty {
            playlists[.master] = try Self.master(masterText, choices: choices)
            let captionPlaylist = try Self.captionPlaylist(videoText, count: boundaries.count - 1)
            for choice in choices { playlists[.playlist(track: choice.track)] = captionPlaylist }
        }
        self.choices = choices
        self.cueTracks = cueTracks
        self.boundaries = boundaries
        self.playlists = playlists
    }

    private static func prepare(_ source: Source, track: Int32, duration: TimeInterval, shift: Double,
                                boundaries: [Int64], forcedTrack: Int32?) throws -> CueTrack {
        let schedule = try NativeLoadedTextTrack(cues: source.cues, duration: duration, offset: source.offset,
                                                styles: source.styles, mediaInterval: source.mediaInterval)
        // WebVTT has a coarser clock than tx3g. Round the episode edges
        // inward again so quantization can't reopen a cue across a seam.
        let clipStart = source.mediaInterval.map { Int64((min(duration, $0.lowerBound) * 1_000 + shift).rounded(.up)) }
        let clipEnd = source.mediaInterval.map { Int64((min(duration, $0.upperBound) * 1_000 + shift).rounded(.down)) }
        var cues: [NativeSubtitleCue] = []
        for sample in schedule.samples where !sample.text.isEmpty {
            let start = max(clipStart ?? .min, Int64((Double(sample.start) / 60 + shift).rounded()))
            let end = min(clipEnd ?? .max, Int64((Double(sample.end) / 60 + shift).rounded()))
            guard end > start else { continue }
            func append(_ description: String, runs: [NativeWindowCaptionContent.Run]?, settings: String? = nil) throws {
                let text = try Self.payload(description, runs: runs)
                let usesStructuredWebVTT = settings != nil || runs?.contains(where: { $0.rubyReading != nil }) == true
                let webVTT = usesStructuredWebVTT ? try NativeWebVTTCue(identifier: nil, settings: settings, text: text) : nil
                cues.append(NativeSubtitleCue(trackIndex: track, start: start, duration: end - start,
                    timeBase: .init(numerator: 1, denominator: 1_000), text: text, webVTT: webVTT))
            }
            if sample.positioned.isEmpty {
                try append(sample.text, runs: sample.dialogue)
            } else {
                // All boxes in this snapshot share the same interval. Split
                // them for WebVTT without changing the seek/refresh clock.
                if let dialogue = sample.dialogue, !dialogue.isEmpty {
                    try append(dialogue.map(\.text).joined(), runs: dialogue)
                }
                for position in sample.positioned {
                    try append(position.runs.map(\.text).joined(), runs: position.runs,
                               settings: position.placement.webVTTSettings)
                }
            }
        }
        guard !cues.isEmpty || source.mediaInterval != nil else { throw NativeMediaVODPlan.Failure.invalidTiming }
        // Before exposing anything, validate dense windows without storing a
        // second copy of every segment. Normal playback authors just its cues.
        var refreshesWhileVisible = true
        for i in 0..<(boundaries.count - 1) {
            try Task.checkCancellation()
            let window = try Self.cues(cues, for: i, boundaries: boundaries)
            let bytes = window.reduce(0) { $0 + cueByteBudget($1) }
            let budget = NativeMediaLoopbackResource.subtitle(track: track, sequence: i).maximumBytes - 128
            guard window.count <= 1_024, bytes <= budget
            else { throw NativeSubtitleWebVTT.Failure.tooLarge }
            if refreshesWhileVisible,
               Self.refreshedCues(window, in: boundaries[i]..<boundaries[i + 1], byteBudget: budget) == nil {
                // Keep the original valid track if frequent refreshes would
                // exceed its segment budget. Never mix schedules across seams.
                refreshesWhileVisible = false
            }
        }
        return CueTrack(cues: cues, refreshesWhileVisible: refreshesWhileVisible, forcedTrack: forcedTrack)
    }

    func usesIndexedTiming(_ resource: NativeMediaLoopbackResource) -> Bool {
        guard case .subtitle(let track, _) = resource else { return false }
        return timedTracks.contains(track)
    }

    func indexedResponse(_ resource: NativeMediaLoopbackResource, plan: NativeMediaVODPlan,
                         from reader: any NativeMediaByteReader) throws -> Data {
        guard case .subtitle(let track, let sequence) = resource, usesIndexedTiming(resource),
              let indexedTiming, let duration = plan.boundaries.last else {
            throw NativeMediaVODPlan.Failure.resourceUnavailable
        }
        // Read where the window looks, but keep the requested segment's
        // timestamp map. Advancing just the cues already in it loses lines.
        let interval = try plan.interval(sequence: sequence)
        let captions = try plan.subtitleInterval(track: track, interval: interval, timing: indexedTiming, from: reader)
        let adjustment = try NativeSubtitleWebVTT.Adjustment(timing: indexedTiming,
            clockOffset: captions.clockOffsetSeconds, duration: duration)
        return try NativeSubtitleWebVTT.data(cues: captions.cues, intervalStartMilliseconds: captions.startMilliseconds,
            intervalEndMilliseconds: captions.endMilliseconds, adjustment: adjustment)
    }

    func forcedResources(sequence: Int) -> [NativeMediaLoopbackResource] {
        choices.filter { cueTracks[$0.track]?.forcedTrack != nil }.map { .subtitle(track: $0.track, sequence: sequence) }
    }

    func forcedTrack(for resource: NativeMediaLoopbackResource) -> Int32? {
        guard case .subtitle(let track, _) = resource else { return nil }
        return cueTracks[track]?.forcedTrack
    }

    func response(_ resource: NativeMediaLoopbackResource, forced: NativeSubtitleInterval? = nil) throws -> Data? {
        if let data = playlists[resource] { return data }
        switch resource {
        case .subtitle(let track, let sequence):
            guard let rendition = cueTracks[track] else { return nil }
            guard (rendition.forcedTrack == nil) == (forced == nil),
                  sequence >= 0, sequence < boundaries.count - 1 else { throw NativeMediaVODPlan.Failure.resourceUnavailable }
            let start = forced?.startMilliseconds ?? boundaries[sequence]
            let end = forced?.endMilliseconds ?? boundaries[sequence + 1]
            guard end > start else { throw NativeMediaVODPlan.Failure.invalidTiming }
            let interval = start..<end
            let window = Self.cues(rendition.cues, in: interval)
            let inherited: [NativeSubtitleCue]
            if let forced {
                let regular = NativeSubtitleInterval(cues: Array(window), startMilliseconds: start, endMilliseconds: end,
                                                    clockOffsetSeconds: forced.clockOffsetSeconds)
                inherited = try regular.addingForcedCues(from: forced).cues.filter { $0.trackIndex != track }
            } else {
                inherited = []
            }
            var output: [NativeSubtitleCue]
            if rendition.refreshesWhileVisible {
                guard let refreshed = Self.refreshedCues(window, in: interval, byteBudget: resource.maximumBytes - 128)
                else { throw NativeSubtitleWebVTT.Failure.tooLarge }
                output = refreshed
            } else {
                output = Array(window)
            }
            if !inherited.isEmpty {
                // The imported offset and refresh cadence belong to the
                // import, never to the embedded translated sign.
                output += inherited
                func startTime(_ cue: NativeSubtitleCue) -> Double {
                    Double(cue.start) * Double(cue.timeBase.numerator) / Double(cue.timeBase.denominator)
                }
                output = output.enumerated().sorted {
                    (startTime($0.element), $0.offset) < (startTime($1.element), $1.offset)
                }.map(\.element)
            }
            return try NativeSubtitleWebVTT.data(cues: output, intervalStartMilliseconds: start, intervalEndMilliseconds: end)
        case .segment(let track, _), .initialization(let track):
            if cueTracks[track] != nil { throw NativeMediaVODPlan.Failure.resourceUnavailable }
            return nil
        default: return nil
        }
    }

    /// AVKit can discard an already presented cue when re-enabling its track.
    /// Give loaded text another presentation point every half-second, without
    /// seeking the movie. These disjoint display intervals preserve the same
    /// text, onset, and clear; each retains its full bounds across HLS seams.
    static func refreshedCues(_ cues: ArraySlice<NativeSubtitleCue>, in interval: Range<Int64>,
                              byteBudget: Int) -> [NativeSubtitleCue]? {
        let cadence: Int64 = 500
        var bytes = 0
        var output: [NativeSubtitleCue] = []
        var needsOrderRepair = false
        for cue in cues {
            let end = cue.start + cue.duration
            let lower = max(cue.start, interval.lowerBound)
            let upper = min(end, interval.upperBound)
            guard lower < upper else { continue }
            let size = cueByteBudget(cue)
            var start = lower - (lower - cue.start) % cadence
            while start < upper {
                guard output.count < 1_024, size <= byteBudget - bytes else { return nil }
                let length = min(cadence, end - start)
                if let previous = output.last, previous.start > start { needsOrderRepair = true }
                output.append(.init(trackIndex: cue.trackIndex, start: start, duration: length,
                                    timeBase: cue.timeBase, text: cue.text, webVTT: cue.webVTT,
                                    webVTTClockOffsetMilliseconds: cue.webVTTClockOffsetMilliseconds))
                start += length
                bytes += size
            }
        }
        guard needsOrderRepair else { return output }
        return output.enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
    }

    private static func cueByteBudget(_ cue: NativeSubtitleCue) -> Int {
        cue.text.utf8.count + (cue.webVTT?.settings?.utf8.count ?? 0) + 128
    }

    private static func cues(_ cues: [NativeSubtitleCue], for index: Int, boundaries: [Int64]) throws -> ArraySlice<NativeSubtitleCue> {
        guard index >= 0, index < boundaries.count - 1 else { throw NativeMediaVODPlan.Failure.resourceUnavailable }
        let start = boundaries[index], end = boundaries[index + 1]
        guard end > start else { throw NativeMediaVODPlan.Failure.invalidTiming }
        return Self.cues(cues, in: start..<end)
    }

    private static func cues(_ cues: [NativeSubtitleCue], in interval: Range<Int64>) -> ArraySlice<NativeSubtitleCue> {
        let start = interval.lowerBound, end = interval.upperBound
        // Snapshots are disjoint and each of their boxes shares one pair of
        // boundaries. Both starts and ends are ordered for the window search.
        var low = 0, high = cues.count
        while low < high {
            let middle = (low + high) / 2
            if cues[middle].start + cues[middle].duration <= start { low = middle + 1 }
            else { high = middle }
        }
        var last = low
        while last < cues.count, cues[last].start < end { last += 1 }
        return cues[low..<last]
    }

    static func master(_ source: String, choices: [Choice]) throws -> Data {
        let lines = source.components(separatedBy: "\n")
        guard lines.first == "#EXTM3U", let firstVariant = lines.firstIndex(where: { $0.hasPrefix("#EXT-X-STREAM-INF:") })
        else { throw NativeMediaVODPlan.Failure.unsupported }
        let entries = choices.map { choice in
            let tag = NativeMediaVODPlan.language(choice.language).flatMap { $0.isEmpty ? nil : $0 }
            var entry = "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"SUBTITLES\",NAME=\"\(choice.name)\",DEFAULT=NO,AUTOSELECT=NO,FORCED=NO"
            if let tag { entry += ",LANGUAGE=\"\(tag)\"" }
            return entry + ",URI=\"t\(choice.track)/index.m3u8\""
        }
        var output = Array(lines[..<firstVariant]) + entries
        for var line in lines[firstVariant...] {
            if line.hasPrefix("#EXT-X-STREAM-INF:") {
                let reference = ",SUBTITLES=\"SUBTITLES\""
                if !line.hasSuffix(reference) {
                    guard let start = line.range(of: ",CODECS=\""),
                          let end = line[start.upperBound...].firstIndex(of: "\"")
                    else { throw NativeMediaVODPlan.Failure.unsupported }
                    line.insert(contentsOf: ",wvtt", at: end)
                    line += reference
                }
            }
            output.append(line)
        }
        return try playlistData(output, resource: .master)
    }

    static func captionPlaylist(_ video: String, count: Int) throws -> Data {
        // Reuse the exact video EXTINF clock, VOD tags and current start hint.
        var next = 0
        let lines = try video.components(separatedBy: "\n").compactMap { line -> String? in
            if line == "#EXT-X-INDEPENDENT-SEGMENTS" || line.hasPrefix("#EXT-X-MAP:") { return nil }
            if line.hasSuffix(".m4s") {
                guard line == "s\(next).m4s" else { throw NativeMediaVODPlan.Failure.unsupported }
                defer { next += 1 }
                return "s\(next).vtt"
            }
            return line
        }
        guard lines.first == "#EXTM3U", next == count else { throw NativeMediaVODPlan.Failure.unsupported }
        return try playlistData(lines, resource: .master)
    }

    private static func playlistData(_ lines: [String], resource: NativeMediaLoopbackResource) throws -> Data {
        let value = Data(lines.joined(separator: "\n").utf8)
        guard value.count <= resource.maximumBytes else { throw NativeMediaVODPlan.Failure.tooLarge }
        return value
    }

    private static func payload(_ plain: String, runs: [NativeWindowCaptionContent.Run]?) throws -> String {
        // Escape display strings before re-authoring only the portable
        // emphasis our window renderer admitted. Never copy raw sidecar markup.
        func escape(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        let escaped = (runs?.map { run in
            var text = escape(run.text)
            if let reading = run.rubyReading { text = "<ruby>\(text)<rt>\(escape(reading))</rt></ruby>" }
            if run.emphasis.contains(.underline) { text = "<u>\(text)</u>" }
            if run.emphasis.contains(.italic) { text = "<i>\(text)</i>" }
            if run.emphasis.contains(.bold) { text = "<b>\(text)</b>" }
            return text
        }.joined() ?? escape(plain)).replacingOccurrences(of: "\r\n", with: "\n")
        let lines = escaped.split(separator: "\n", omittingEmptySubsequences: false).map { $0.isEmpty ? "&nbsp;" : String($0) }
        let text = lines.joined(separator: "\n")
        guard text.utf8.count <= 32_768,
              !text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control && $0 != "\n" && $0 != "\t" })
        else { throw NativeSubtitleWebVTT.Failure.unsupportedMarkup }
        return text
    }
}
