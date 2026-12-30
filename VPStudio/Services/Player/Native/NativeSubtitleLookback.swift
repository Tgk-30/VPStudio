import Foundation

/// A second way into the film that is playing, for the lines a skip passed over. Its requests wait for the film's own
/// where the link allows one at a time.
struct NativeSubtitleSideSource: Sendable {
    /// Hands over what interrupts a reader, before it reads anything.
    typealias Watch = (@escaping @Sendable () -> Void) -> Void
    /// A Matroska film's own index, when it lists every line of its text tracks.
    let index: NativeMatroskaCueCatalog?
    /// Small reads, for lines the index names.
    let lines: @Sendable (Watch) throws -> any NativeMediaByteReader
    let film: @Sendable (Watch) throws -> NativeMediaInput
}

/// Finds the lines that began before a skip's target and are still up there.
///
/// Reading ten seconds of film for them before the skip kept its picture waiting: 6 s and more at twice the film's
/// bitrate. So the film goes on first, and this looks behind it, on a thread of its own. It never moves the film's own
/// reader, reads only while there is film in hand, and stops at once when the viewer goes elsewhere.
final class NativeSubtitleLookback: @unchecked Sendable {
    struct Place: Sendable {
        var target: Double
        var tracks: Set<Int32>
        /// The stream that tells how far reading has come, and the file's clock.
        var timing: Int32
        var timeline: NativeEngineTimeline?
    }
    struct Film: Sendable {
        var inHand: Double
        var playhead: Double?
        /// Nothing more is read for now, so nothing is taken from the film.
        var isResting: Bool
    }

    /// Film in hand before a line named by the index is fetched (a few kB), and before film is read for one.
    static let inHandForLine = 1.0, inHandForFilm = 3.0
    /// Lines up at one moment. A typeset film can have many; the first ones are enough.
    static let maximumLines = 16
    /// The most one search reads: the ten seconds before a skip at 100 Mbit/s.
    static let maximumBytes = 128 * 1_024 * 1_024

    private let video: Int32
    private let decoders: [Int32: NativeEngineSubtitleDecoder]
    private let film: @Sendable () -> Film?
    private let queue = DispatchQueue(label: "VPStudio subtitle lookback", qos: .utility)
    private let lock = NSLock()
    private var current = 0
    private var isClosed = false
    /// What stops each of the two readers. Gone with its reader: every one left here would keep its reader's bytes.
    private enum Reader { case lines, film }
    private var interrupts: [Reader: [@Sendable () -> Void]] = [:]
    private var last: Place?
    private var read: [(span: ClosedRange<Double>, tracks: Set<Int32>)] = []
    private var sideInput: NativeMediaInput?
    private var completed = 0
    // Only on `queue`.
    /// Nil once closed: it holds the source's grant, and whoever still holds this must not keep that.
    private var source: NativeSubtitleSideSource?
    private var lineReader: (any NativeMediaByteReader)?
    private var side: NativeEnginePipeline?

    init(source: NativeSubtitleSideSource, video: Int32, decoders: [Int32: NativeEngineSubtitleDecoder],
         film: @escaping @Sendable () -> Film?) {
        self.source = source; self.video = video; self.decoders = decoders; self.film = film
    }

    /// Searches that ran to their end (tests and diagnostics).
    var completedCount: Int { lock.withLock { completed } }

    func find(_ place: Place) {
        let id: Int? = lock.withLock {
            guard !isClosed else { return nil }
            current += 1
            last = place
            let span = max(0, place.target - NativeEnginePipeline.subtitlePreroll)...place.target
            let known = read.contains { $0.tracks.isSuperset(of: place.tracks) && $0.span.contains(span.lowerBound) && $0.span.contains(span.upperBound) }
            return known ? nil : current
        }
        guard let id else { return }
        queue.async { [weak self] in self?.search(place, id) }
    }

    /// A skip while no line was on screen: nothing to look for yet.
    func remember(_ place: Place) {
        lock.withLock {
            guard !isClosed else { return }
            current += 1
            last = place
            last?.tracks = []
        }
    }

    /// Another track was chosen soon after a skip, or the subtitles were turned on: a line may lie behind it too.
    /// Nil: every track.
    func show(_ tracks: Set<Int32>?) {
        let tracks = tracks ?? Set(decoders.keys)
        guard var place = lock.withLock({ last }), !tracks.isSubset(of: place.tracks) else { return }
        // The clock can stand a little before the place it was sent to.
        let now = film()?.playhead ?? place.target
        guard now > place.target - 1, now < place.target + NativeEnginePipeline.subtitlePreroll else { return }
        place.target = max(now, place.target)
        place.tracks = tracks
        find(place)
    }

    /// The subtitles were turned off. The place stays known for when they are turned on again.
    func rest() {
        let input = lock.withLock { current += 1; last?.tracks = []; return sideInput }
        input?.abandonReadAhead()
    }

    /// The viewer is going elsewhere. Any thread; what is on its way for the old place is not waited for.
    func abandon() {
        let input = lock.withLock { current += 1; last = nil; return sideInput }
        input?.abandonReadAhead()
    }

    func close() {
        let toStop = lock.withLock { () -> [@Sendable () -> Void] in
            isClosed = true
            current += 1
            defer { interrupts = [:] }
            return interrupts.values.flatMap { $0 }
        }
        toStop.forEach { $0() }
        queue.async { [self] in
            closeSide()
            closeLines()
            source = nil
        }
    }

    private func closeSide() {
        side?.stop()
        side = nil
        lock.withLock { sideInput = nil; interrupts[.film] = nil }
    }

    private func closeLines() {
        lineReader?.cancel()
        lineReader = nil
        lock.withLock { interrupts[.lines] = nil }
    }

    private func isWanted(_ id: Int) -> Bool { lock.withLock { current == id && !isClosed } }

    /// Waits until the film has this much in hand. False when nobody wants the line any more: another skip, the
    /// film has gone on so far that a line from before the target is over, or there is no film any more.
    private func mayRead(_ id: Int, _ place: Place, inHand seconds: Double) -> Bool {
        while isWanted(id) {
            guard let film = film() else { return false }
            if let playhead = film.playhead, playhead > place.target + NativeEnginePipeline.subtitlePreroll { return false }
            if film.inHand >= seconds || film.isResting { return true }
            Thread.sleep(forTimeInterval: 0.03)
        }
        return false
    }

    private func watch(_ reader: Reader, _ interrupt: @escaping @Sendable () -> Void) {
        let isLate = lock.withLock { () -> Bool in
            if !isClosed { interrupts[reader, default: []].append(interrupt) }
            return isClosed
        }
        if isLate { interrupt() }
    }

    private func search(_ place: Place, _ id: Int) {
        guard mayRead(id, place, inHand: Self.inHandForLine) else { return }
        var tracks = place.tracks
        if let index = source?.index { tracks = tracks.filter { !fetchLines(of: $0, index, place, id) } }
        if !tracks.isEmpty {
            guard mayRead(id, place, inHand: Self.inHandForFilm), let side = openSide() else { return }
            guard side.readLines(before: place, tracks: tracks, goOn: { self.mayRead(id, place, inHand: Self.inHandForFilm) }) else {
                // A reader that failed refuses everything after it. The next skip opens another.
                if lock.withLock({ sideInput?.sourceHasFailed }) == true { closeSide() }
                return
            }
        }
        lock.withLock {
            guard current == id else { return }
            completed += 1
            if read.count >= 64 { read.removeFirst() }
            read.append((max(0, place.target - NativeEnginePipeline.subtitlePreroll)...place.target, place.tracks))
        }
    }

    /// The index says when each line begins, how long it stays and where it is, so nothing else is read.
    /// False: this track needs another way.
    private func fetchLines(of track: Int32, _ index: NativeMatroskaCueCatalog, _ place: Place, _ id: Int) -> Bool {
        guard let decoder = decoders[track], let count = decoder.track.trackStreamCount,
              let ordinal = index.textTrackIndex(streamIndex: track, codec: decoder.track.codec, trackStreamCount: count),
              let lines = index.lines(ofTrack: ordinal, at: place.target) else { return false }
        // Decided before the first is added: signs that begin together would otherwise hide one another.
        let missing = lines.filter { !decoder.track.hasCue(startingAt: index.seconds($0.start)) }
        for line in missing.prefix(Self.maximumLines) {
            guard mayRead(id, place, inHand: Self.inHandForLine) else { return false }
            do {
                if lineReader == nil { lineReader = try source?.lines { self.watch(.lines, $0) } }
                guard let lineReader else { return false }
                decoder.decode(try index.packet(of: line, from: lineReader), at: line.start, for: line.duration ?? 0)
            } catch {
                closeLines()
                return false
            }
        }
        return true
    }

    private func openSide() -> NativeEnginePipeline? {
        if let side { return side }
        guard let input = try? source?.film({ watch(.film, $0) }) else { closeSide(); return nil }
        input.setFilmInHand { [film] in film()?.inHand }
        let opened = NativeEnginePipeline(input: input)
        guard (try? opened.openForLines(tracks: decoders.mapValues(\.track), video: video)) != nil else {
            opened.stop()
            closeSide()
            return nil
        }
        lock.withLock { sideInput = input }
        side = opened
        return opened
    }
}
