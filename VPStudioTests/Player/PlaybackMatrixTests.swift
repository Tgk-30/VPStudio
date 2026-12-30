import AVFoundation
import Foundation
import QuartzCore
import Testing
import UIKit
@testable import VPStudio

/// Plays the clips of a plan through the player window's own session and writes down what was on screen, picture by
/// picture. It judges nothing: `score.py` does that afterwards, from the numbers the pictures themselves carry.
/// Runs only when VP_MATRIX_PLAN names a plan; results are added to VP_MATRIX_OUT, one line for each cell.
@MainActor
@Suite("Playback matrix", .serialized, .enabled(if: ProcessInfo.processInfo.environment["VP_MATRIX_PLAN"] != nil))
struct PlaybackMatrixTests {
    struct Plan: Decodable { var cells: [Cell] }
    struct Cell: Decodable {
        var id: String, address: String, name: String, subtitles: Bool, steps: [Step]
        /// Looks per second. A low figure on a second run shows whether looking disturbs the film.
        var looks: Double?
        /// "apple" plays through Apple's player instead, opened as the app opens it. See `AppleFilm` for what its pictures prove.
        var route: String?
    }
    struct Step: Decodable { var op: String, at: Double?, seconds: Double?, places: [Double]? }
    /// `n` is the number in the picture, -1 when none can be read. `clock` is the film's time, which the sound follows.
    struct Look: Encodable { var t: Double, n: Int, flash: Bool, clock: Double, state: String }
    struct Event: Encodable { var t: Double, op: String, at: Double?, ok: Bool? = nil }
    struct Load: Encodable { var t: Double, megabytes: Double, ahead: Double, due: Int, dropped: Int, heat: Int, line: String, subtitleOn: Bool, subtitleParts: Int }
    /// What stands behind the picture, ten times a second. The same in every build, read from outside the app's code.
    /// `margin`: film time until the first picture not yet handed over is due; below zero it is late. `waiting`: read and not handed over.
    struct Feed: Encodable { var t: Double, waiting: Int, waitingMegabytes: Double, margin: Double?, sound: Double, handed: Int, decoderWaits: Bool }
    /// The subtitle text up from this moment on, empty when there is none.
    struct Said: Encodable { var t: Double, text: String }
    struct Result: Encodable { var id: String, route: String, opened: Double?, error: String?, looks: [Look], events: [Event], loads: [Load], said: [Said], feeds: [Feed], decodes: String }

    @Test(.timeLimit(.minutes(60))) func playsThePlan() async throws {
        let environment = ProcessInfo.processInfo.environment
        let plan = try JSONDecoder().decode(Plan.self, from: Data(contentsOf: URL(fileURLWithPath: #require(environment["VP_MATRIX_PLAN"]))))
        let out = URL(fileURLWithPath: try #require(environment["VP_MATRIX_OUT"]))
        if !FileManager.default.fileExists(atPath: out.path) { FileManager.default.createFile(atPath: out.path, contents: nil) }
        let file = try FileHandle(forWritingTo: out)
        defer { try? file.close() }
        for cell in plan.cells {
            let result = try await play(cell)
            try file.seekToEnd()
            try file.write(contentsOf: JSONEncoder().encode(result) + Data("\n".utf8))
        }
    }

    private func play(_ cell: Cell) async throws -> Result {
        let window = try VPSessionFixture.requireDisplayWindow()
        let url = try #require(URL(string: cell.address))
        let stream = url.isFileURL ? StreamInfo.nativeLocal(url)
            : Fixtures.stream(url: url.absoluteString, fileName: cell.name).markingTrustedConfiguredServerURL()
        let film: any Film = cell.route == "apple" ? AppleFilm(in: window) : OwnFilm(in: window)
        defer { film.close() }
        let recorder = Recorder(film, looksPerSecond: cell.looks ?? 0)
        defer { recorder.stop() }
        var events: [Event] = [], opened: Double?
        let began = CACurrentMediaTime()
        func now() -> Double { CACurrentMediaTime() - began }
        recorder.start(at: began)
        film.open(stream, subtitles: cell.subtitles)
        _ = await wait(90) { recorder.looks.contains { $0.n >= 0 } && film.isPlaying || film.failure != nil }
        if film.failure == nil, film.isPlaying { opened = now() }
        if cell.subtitles, opened != nil { film.chooseSubtitles() }
        for step in cell.steps where opened != nil && film.failure == nil {
            events.append(Event(t: now(), op: step.op, at: step.at))
            let index = events.count - 1
            switch step.op {
            case "seek": film.seek(to: step.at ?? 0) { ok in if index < events.count { events[index].ok = ok } }
            case "burst":
                for place in step.places ?? [] {
                    events.append(Event(t: now(), op: "seek", at: place))
                    film.seek(to: place) { _ in }
                    try await Task.sleep(for: .milliseconds(150))
                }
            case "pause": film.pause()
            case "play": film.play()
            default: break // "watch"
            }
            try await Task.sleep(for: .seconds(step.seconds ?? 0))
        }
        return Result(id: cell.id, route: film.route, opened: opened, error: film.failure, looks: recorder.looks, events: events, loads: recorder.loads, said: recorder.said,
                      feeds: recorder.feeds, decodes: film.decodes)
    }

    private func wait(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
        let end = CACurrentMediaTime() + seconds
        while CACurrentMediaTime() < end {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    /// Asks at every refresh which picture is up.
    @MainActor
    final class Recorder: NSObject {
        private(set) var looks: [Look] = [], loads: [Load] = [], said: [Said] = [], feeds: [Feed] = []
        private let film: any Film, gap: Double
        private var link: CADisplayLink?, began = 0.0, lastLoad = -1.0, lastLook = -1.0, lastFeed = -1.0
        private var due = 0, dropped = 0

        fileprivate init(_ film: any Film, looksPerSecond: Double) {
            self.film = film
            gap = looksPerSecond > 0 ? 1 / looksPerSecond : 0
        }

        func start(at time: Double) {
            began = time
            let link = CADisplayLink(target: self, selector: #selector(look))
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        func stop() { link?.invalidate(); link = nil }

        @objc private func look() {
            let t = CACurrentMediaTime() - began
            if t - lastLook >= gap {
                lastLook = t
                let clock = film.clock, mark = film.mark()
                looks.append(Look(t: t, n: mark?.number ?? -1, flash: mark?.flash ?? false,
                                  clock: clock.isFinite ? clock : -1, state: film.state))
                let text = film.subtitleText
                if text != said.last?.text ?? "" { said.append(Said(t: t, text: text)) }
            }
            if t - lastFeed >= 0.1, let feed = film.feed(at: t) { lastFeed = t; feeds.append(feed) }
            guard t - lastLoad >= 1 else { return }
            lastLoad = t
            film.count { [weak self] due, dropped in self?.due = due; self?.dropped = dropped }
            loads.append(Load(t: t, megabytes: Self.footprint(), ahead: film.ahead, due: due, dropped: dropped,
                              heat: ProcessInfo.processInfo.thermalState.rawValue, line: film.line,
                              subtitleOn: film.subtitleOn, subtitleParts: film.subtitleParts))
        }

        private static func footprint() -> Double {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            let status = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
            }
            return status == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
        }
    }
}

/// One way of playing a clip, as the steps and the recorder see it.
@MainActor
private protocol Film: AnyObject {
    var route: String { get }
    var failure: String? { get }
    var isPlaying: Bool { get }
    var state: String { get }
    /// The film's time, which the sound follows.
    var clock: Double { get }
    var ahead: Double { get }
    var line: String { get }
    var subtitleOn: Bool { get }
    var subtitleParts: Int { get }
    var subtitleText: String { get }
    /// Who makes the pictures, as far as the app says.
    var decodes: String { get }
    func feed(at t: Double) -> PlaybackMatrixTests.Feed?
    func open(_ stream: StreamInfo, subtitles: Bool)
    func chooseSubtitles()
    func seek(to seconds: Double, done: @escaping (Bool) -> Void)
    func play()
    func pause()
    func mark() -> (number: Int, flash: Bool)?
    func count(_ result: @escaping @MainActor (_ due: Int, _ dropped: Int) -> Void)
    func close()
}

/// VPStudio Player. The picture is the one its renderer says is up.
@MainActor
private final class OwnFilm: Film {
    let route = "own"
    private(set) var failure: String?
    private let session = VPPlaybackSession(muted: true)

    init(in window: UIWindow) {
        session.view.frame = CGRect(x: 0, y: 0, width: 640, height: 360)
        window.addSubview(session.view)
        session.onFinish = { [weak self] in if let failure = $0 { self?.failure = "\(type(of: failure))" } }
    }

    var isPlaying: Bool { session.isPlaying }
    var state: String { String("\(session.engine.state)".prefix(9)) }
    var clock: Double { session.displayedPictureRenderer.timebase.time.seconds }
    var ahead: Double { session.bufferedTime - session.currentTime }
    var line: String { session.diagnostics }
    var subtitleOn: Bool { session.engine.showsSubtitles }
    var subtitleParts: Int { session.subtitles.parts.count }
    var subtitleText: String { session.subtitles.parts.compactMap { $0.text?.string }.joined(separator: "\n") }
    /// The app says "hardware" once it could ask for it. Whether the pictures then come from it is not told.
    var decodes: String {
        guard let info = session.engine.info else { return "unknown" }
        return "\(info.width)x\(info.height) \(info.decodesVideo ? "app" : "system") hardwareAsked=\(info.hardwareDecode)"
    }
    func feed(at t: Double) -> PlaybackMatrixTests.Feed? {
        guard let pipeline = session.engine.pipeline else { return nil }
        let level = pipeline.video.level, now = clock
        let next = pipeline.video.toCome.earliest?.seconds
        return .init(t: t, waiting: level.count, waitingMegabytes: Double(level.bytes) / 1_048_576,
                     margin: next.flatMap { ($0 - now).isFinite ? $0 - now : nil }, sound: session.engine.audioLead,
                     handed: session.engine.enqueuedVideoFrames, decoderWaits: pipeline.decoderHasWork)
    }

    func open(_ stream: StreamInfo, subtitles: Bool) {
        session.prepare(.init(stream: stream, autoplay: true, startsWithSubtitlesOff: !subtitles))
    }

    /// The track list switches lines off until one is chosen, as the player's own menu does.
    func chooseSubtitles() { session.subtitles.select(session.subtitles.tracks.first) }
    func seek(to seconds: Double, done: @escaping (Bool) -> Void) { session.seek(to: seconds) { done($0) } }
    func play() { session.play() }
    func pause() { session.pause() }
    func mark() -> (number: Int, flash: Bool)? { session.displayedPictureRenderer.displayedPixelBuffer().flatMap(PlaybackMark.read) }

    func count(_ result: @escaping @MainActor (Int, Int) -> Void) {
        session.displayedPictureRenderer.loadVideoPerformanceMetrics { metrics in
            let due = metrics?.totalNumberOfFrames ?? -1, dropped = metrics?.numberOfDroppedFrames ?? -1
            Task { @MainActor in result(due, dropped) }
        }
    }

    func close() { session.close(); session.view.removeFromSuperview() }
}

/// Apple's player, with the bridge where the app would use it. The picture is the one the item's own output gives for
/// this moment: it proves what was decoded and due, not what the layer put on screen. Not covered here: the player
/// page's controls, its retries, and subtitles, which a cell on this route must leave off.
@MainActor
private final class AppleFilm: Film {
    let route = "apple"
    private(set) var failure: String?
    private let layer = AVPlayerLayer()
    private let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int]()
    ])
    private var player: AVPlayer?, opening: Task<Void, Never>?, request: AVPlayerSeekRequest?
    private var last: (number: Int, flash: Bool)?

    init(in window: UIWindow) {
        layer.frame = CGRect(x: 0, y: 0, width: 640, height: 360)
        window.layer.addSublayer(layer)
    }

    var isPlaying: Bool { player?.timeControlStatus == .playing }
    var state: String {
        if player?.currentItem?.status == .failed { return "failed" }
        return switch player?.timeControlStatus {
        case .playing: "playing"
        case .waitingToPlayAtSpecifiedRate: "waiting"
        case .paused: "paused"
        default: "opening"
        }
    }
    var clock: Double { player?.currentTime().seconds ?? -1 }
    var ahead: Double {
        guard let player, let item = player.currentItem else { return 0 }
        let now = player.currentTime()
        return item.loadedTimeRanges.map(\.timeRangeValue).filter { $0.containsTime(now) }.map { ($0.end - now).seconds }.max() ?? 0
    }
    var line: String { "\(state) bridge=\(player?.currentItem is NativeMediaVODPlayerItem) stalls=\(events.reduce(0) { $0 + max(0, $1.numberOfStalls) })" }
    var subtitleOn: Bool { false }
    var subtitleParts: Int { 0 }
    var subtitleText: String { "" }
    var decodes: String { "system bridge=\(player?.currentItem is NativeMediaVODPlayerItem)" }
    func feed(at t: Double) -> PlaybackMatrixTests.Feed? { nil }
    private var events: [AVPlayerItemAccessLogEvent] { player?.currentItem?.accessLog()?.events ?? [] }

    func open(_ stream: StreamInfo, subtitles: Bool) {
        guard !subtitles else { failure = "harness: subtitles are not scored on this route"; return }
        opening = Task { [weak self] in
            do {
                let prepared = try await AVPlayerEngine(resolveStream: { $0 }).prepare(
                    stream: stream, remuxMatroska: PlayerEngineSelector().supportsNativeBridge(for: stream))
                guard let player = prepared.avPlayer, let item = player.currentItem else { throw CancellationError() }
                guard let self, !Task.isCancelled else { await Self.end(player); return }
                player.isMuted = true
                item.add(output)
                self.player = player
                layer.player = player
                try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 60)
                player.play()
            } catch {
                guard let self, !Task.isCancelled else { return }
                failure = "\(type(of: error))"
            }
        }
    }

    func chooseSubtitles() {}

    func seek(to seconds: Double, done: @escaping (Bool) -> Void) {
        guard let player else { done(false); return }
        let request = AVPlayerSeekRequest(player: player, to: seconds)
        self.request = request
        Task { done(await request.wait() == .completed) }
    }

    func play() { player?.play() }
    func pause() { player?.pause() }

    /// The output hands each picture over once, so the last one stands until the next is due.
    func mark() -> (number: Int, flash: Bool)? {
        if failure == nil, player?.currentItem?.status == .failed { failure = "item failed" }
        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        if time.isNumeric, output.hasNewPixelBuffer(forItemTime: time),
           let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
            last = PlaybackMark.read(buffer)
        }
        return last
    }

    /// Apple counts the pictures it dropped, not those that were due.
    func count(_ result: @escaping @MainActor (Int, Int) -> Void) {
        result(-1, events.isEmpty ? -1 : events.reduce(0) { $0 + max(0, $1.numberOfDroppedVideoFrames) })
    }

    func close() {
        opening?.cancel()
        layer.player = nil
        layer.removeFromSuperlayer()
        if let player { Task { await Self.end(player) } }
        player = nil
    }

    private static func end(_ player: AVPlayer) async {
        player.pause()
        let item = player.currentItem as? NativeMediaVODPlayerItem
        player.replaceCurrentItem(with: nil)
        await item?.nativeMediaSession.shutdown()
    }
}

/// The mark in the clips of `make_clips.py`: twelve bands across the top half, the lowest bit on the left, and a lower half that is
/// white for the first tenth of each second. Brightness only, read in the middle of each band.
enum PlaybackMark {
    static func read(_ buffer: CVPixelBuffer) -> (number: Int, flash: Bool)? {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let format = CVPixelBufferGetPixelFormatType(buffer), planar = CVPixelBufferIsPlanar(buffer)
        guard let base = planar ? CVPixelBufferGetBaseAddressOfPlane(buffer, 0) : CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let row = planar ? CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) : CVPixelBufferGetBytesPerRow(buffer)
        let deep = planar && row >= width * 2
        guard planar || format == kCVPixelFormatType_32BGRA else { return nil }
        func light(_ x: Int, _ y: Int) -> Int {
            let line = base.advanced(by: y * row)
            if deep { return Int(line.assumingMemoryBound(to: UInt16.self)[x] >> 8) }
            return Int(line.assumingMemoryBound(to: UInt8.self)[planar ? x : x * 4 + 1])
        }
        var number = 0
        for bit in 0..<12 where light((2 * bit + 1) * width / 24, height / 4) > 125 { number |= 1 << bit }
        return (number, light(width / 2, height * 3 / 4) > 172)
    }
}
