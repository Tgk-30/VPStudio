import Darwin
import Foundation
import os
import QuartzCore

/// QA-only responsiveness instruments. Each is off unless its launch variable
/// is set, and none starts outside Debug builds, like the app's other QA
/// switches (`QARuntimeOptions` gives Release an empty environment on
/// purpose). An optimised build that keeps the DEBUG condition can still be
/// measured. None changes navigation, playback or anything a viewer can see.
///
/// - `VPSTUDIO_QA_HANG_TRACE=1`: a background thread pings the main thread. A
///   ping left unanswered for 250 ms is a stall; one `VPSTUDIO_QA_HANG` line
///   goes to standard error with the stall's length and the main thread's
///   stack as it was at the 250 ms mark.
/// - `VPSTUDIO_QA_HANG_ABORT_SECONDS=60`: for test commands only. When the main
///   thread has not answered for that long, the stack is written once more and the
///   process ends, so a hang costs one test and a minute instead of the whole run.
///   Only this variable arms it, never the trace variable. Ten seconds is the least.
/// - `VPSTUDIO_QA_FRAME_TRACE=1`: a main-thread display link counts the
///   display refreshes the main thread missed. One `VPSTUDIO_QA_FRAMES` line
///   every five seconds, and one per journey when a mark is posted.
///
/// - `VPSTUDIO_QA_LAUNCH_TRACE=1`: one `VPSTUDIO_QA_LAUNCH` line per launch
///   step, with the time since the process started and since the step before.
///
/// The lines carry symbol names, counts and times only: no titles, URLs,
/// identifiers or keys.
enum QAResponsivenessTrace {
    static let hangVariable = "VPSTUDIO_QA_HANG_TRACE"
    static let hangAbortVariable = "VPSTUDIO_QA_HANG_ABORT_SECONDS"
    static let frameVariable = "VPSTUDIO_QA_FRAME_TRACE"
    static let launchVariable = "VPSTUDIO_QA_LAUNCH_TRACE"
    /// Posted with a `String` object to close the current frame window under
    /// that name (the press driver does it around a journey).
    static let frameMark = Notification.Name("VPStudioQAFrameTraceMark")

    private static let logger = Logger(subsystem: "com.vpstudio", category: "responsiveness")

    /// Call once, on the main thread, as early in launch as possible.
    @MainActor
    static func startIfRequested(environment: [String: String] = ProcessInfo.processInfo.environment) {
        #if DEBUG
        let abortAfter = hangAbortLimit(in: environment)
        if environment[hangVariable] == "1" || abortAfter != nil { QAHangTrace.shared.start(abortAfter: abortAfter) }
        if environment[frameVariable] == "1" { QAFrameTrace.shared.start() }
        #endif
    }

    /// How long the main thread may stay silent before the process is ended, or nil (the
    /// default) for never. Release never ends itself, whatever its environment says.
    static func hangAbortLimit(in environment: [String: String]) -> Double? {
        #if DEBUG
        guard let raw = environment[hangAbortVariable], let seconds = Double(raw), seconds.isFinite, seconds >= 10 else { return nil }
        return seconds
        #else
        return nil
        #endif
    }

    static func emit(_ line: String) {
        FileHandle.standardError.write(Data((line + "\n").utf8))
        logger.log("\(line, privacy: .public)")
    }

    /// Seconds since boot on the clock both traces stamp their lines with.
    static func uptime() -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }

    // MARK: Launch steps

    #if DEBUG
    private static let tracesLaunch = ProcessInfo.processInfo.environment[launchVariable] == "1"
    #else
    private static let tracesLaunch = false
    #endif
    private static let launchClock = OSAllocatedUnfairLock(initialState: QALaunchClock())

    /// Names one finished launch step. A literal only, so a step can never
    /// carry a title or an address. Costs one comparison when the trace is off.
    static func launchStep(_ name: StaticString) {
        guard tracesLaunch else { return }
        let now = uptime()
        let line = launchClock.withLock { $0.line(step: "\(name)", now: now, processStart: processStartUptime()) }
        emit(line)
    }

    /// When this process was created, on the `uptime()` clock.
    static func processStartUptime() -> Double {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var query: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&query, 4, &info, &size, nil, 0) == 0 else { return uptime() }
        let started = info.kp_proc.p_starttime
        let age = Date().timeIntervalSince1970 - (Double(started.tv_sec) + Double(started.tv_usec) / 1e6)
        return uptime() - max(0, age)
    }
}

/// The arithmetic of the launch trace, apart from clocks.
struct QALaunchClock: Equatable {
    private(set) var start: Double?
    private(set) var previous: Double?

    mutating func line(step: String, now: Double, processStart: @autoclosure () -> Double) -> String {
        let origin = start ?? processStart()
        start = origin
        let last = previous ?? origin
        previous = now
        func ms(_ seconds: Double) -> Int { Int((max(0, seconds) * 1000).rounded()) }
        return "VPSTUDIO_QA_LAUNCH step=\(step) ms=\(ms(now - origin)) step_ms=\(ms(now - last))"
    }
}

// MARK: - Hangs

/// What the watchdog decides on each wake, kept apart from threads and
/// clocks so it can be tested with plain numbers.
struct QAHangWatch: Equatable {
    enum Event: Equatable {
        /// The ping has waited past the threshold: take the main thread's stack now.
        case capture
        /// A stall ended; `seconds` is how long the ping waited.
        case stalled(seconds: Double)
        /// The main thread has not answered for `seconds` and may never do so.
        case stillStalled(seconds: Double)
        /// The limit has passed: write what is known and end the process.
        case giveUp(seconds: Double)
    }

    var threshold = 0.25
    var longStall = 5.0
    /// Nil (the default) never gives up.
    var abortAfter: Double?
    /// The most one wake may add to the time counted towards `abortAfter`. A process that
    /// was suspended whole, or a watchdog that got no processor time, wakes to find minutes
    /// gone by; the main thread had no chance to answer in them, so they do not count.
    var countedPerWake = 1.0
    /// The stack is taken this long before the threshold, so a stall that
    /// ends just past it has still been sampled.
    var captureLead = 0.05
    private(set) var sentAt: Double?
    private var captured = false
    private var reportedLong = false
    private var gaveUp = false
    private var lastCheck = 0.0
    private var witnessed = 0.0

    /// True when the caller should send a new ping (and has just been asked to).
    mutating func needsPing(now: Double) -> Bool {
        guard sentAt == nil else { return false }
        sentAt = now
        captured = false
        reportedLong = false
        gaveUp = false
        lastCheck = now
        witnessed = 0
        return true
    }

    /// `answeredAt` is when the main thread ran the ping, or nil while it waits.
    mutating func check(now: Double, answeredAt: Double?) -> [Event] {
        guard let sentAt else { return [] }
        if let answeredAt {
            self.sentAt = nil
            let waited = answeredAt - sentAt
            return waited >= threshold ? [.stalled(seconds: waited)] : []
        }
        var events: [Event] = []
        let waited = now - sentAt
        witnessed += min(max(now - lastCheck, 0), countedPerWake)
        lastCheck = now
        if waited >= max(threshold - captureLead, threshold / 2), !captured {
            captured = true
            events.append(.capture)
        }
        if waited >= longStall, !reportedLong {
            reportedLong = true
            events.append(.capture)
            events.append(.stillStalled(seconds: waited))
        }
        if let abortAfter, witnessed >= abortAfter, !gaveUp {
            gaveUp = true
            events.append(.capture)
            events.append(.giveUp(seconds: waited))
        }
        return events
    }
}

final class QAHangTrace: @unchecked Sendable {
    static let shared = QAHangTrace()

    private let answered = OSAllocatedUnfairLock<Double?>(initialState: nil)
    private var started = false
    /// Whether the watchdog thread is running (it never stops once started).
    @MainActor var isWatching: Bool { started }
    /// Nil unless `VPSTUDIO_QA_HANG_ABORT_SECONDS` armed it at launch.
    @MainActor private(set) var abortAfter: Double?
    private var mainThread: thread_t = 0
    private static let maximumFrames = 48
    private let frames = UnsafeMutablePointer<UInt64>.allocate(capacity: QAHangTrace.maximumFrames)
    private var frameCount = 0
    /// Set by a test: what would be a line in the log goes here instead, as its kind
    /// (`stall`, `still-stalled`, …) and its length in seconds.
    private let hook: (@Sendable (String, Double) -> Void)?
    private let stopped = OSAllocatedUnfairLock(initialState: false)

    init(hook: (@Sendable (String, Double) -> Void)? = nil) { self.hook = hook }

    deinit { frames.deallocate() }

    /// Ends a test's own watchdog. The app's never stops.
    func stop() { stopped.withLock { $0 = true } }

    /// Must be called on the main thread: the thread it is called on is the one sampled.
    @MainActor
    func start(threshold: Double = 0.25, interval: Double = 0.05, longStall: Double = 5, abortAfter: Double? = nil) {
        guard !started else { return }
        started = true
        self.abortAfter = abortAfter
        mainThread = pthread_mach_thread_np(pthread_self())
        let thread = Thread { [self] in run(threshold: threshold, interval: interval, longStall: longStall, abortAfter: abortAfter) }
        thread.name = "VPStudio QA hang watchdog"
        thread.qualityOfService = .userInteractive
        thread.start()
        guard hook == nil else { return }
        QAResponsivenessTrace.emit("VPSTUDIO_QA_HANG watching threshold_ms=\(Int(threshold * 1000))"
            + (abortAfter.map { " abort_after_s=\(Int($0))" } ?? ""))
    }

    private func run(threshold: Double, interval: Double, longStall: Double, abortAfter: Double?) {
        var watch = QAHangWatch()
        watch.threshold = threshold
        watch.longStall = longStall
        watch.abortAfter = abortAfter
        // Run the capture path once against this thread, without holding it,
        // so nothing in it is resolved for the first time while the main
        // thread is held.
        frameCount = capture(pthread_mach_thread_np(pthread_self()), holding: false)
        _ = Self.describe(frames, count: frameCount)
        frameCount = 0
        while !stopped.withLock({ $0 }) {
            let now = QAResponsivenessTrace.uptime()
            let reply = answered.withLock { $0 }
            for event in watch.check(now: now, answeredAt: reply) {
                switch event {
                case .capture:
                    frameCount = capture(mainThread, holding: true)
                case .stalled(let seconds):
                    report("stall", seconds: seconds, at: now)
                case .stillStalled(let seconds):
                    report("still-stalled", seconds: seconds, at: now)
                case .giveUp(let seconds):
                    report("ending-the-process", seconds: seconds, at: now)
                    abort()
                }
            }
            if watch.needsPing(now: now) {
                frameCount = 0
                answered.withLock { $0 = nil }
                ask()
            }
            usleep(useconds_t(interval * 1_000_000))
        }
    }

    /// Asks the main thread twice, through its queue and through its run loop; the first
    /// answer counts. Code that turns the run loop from inside a main-queue block (a
    /// synchronous test waiting for a page, a modal session) holds the queue back while the
    /// main thread goes on handling events: it is not stuck, and must not be ended for it.
    private func ask() {
        let answer: @Sendable () -> Void = { [answered] in
            let at = QAResponsivenessTrace.uptime()
            // An answer to an earlier ping can arrive late; it is still an answer.
            answered.withLock { if $0 == nil { $0 = at } }
        }
        DispatchQueue.main.async(execute: answer)
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue, answer)
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    private func report(_ kind: String, seconds: Double, at now: Double) {
        if let hook { return hook(kind, seconds) }
        let stack = Self.describe(frames, count: frameCount)
        QAResponsivenessTrace.emit(
            "VPSTUDIO_QA_HANG \(kind) ms=\(Int((seconds * 1000).rounded())) t=\(String(format: "%.3f", now))"
            + " frames=\(frameCount) stack=\(stack)")
    }

    // MARK: Stack of another thread

    /// Holds the thread only for the register read and the frame walk.
    /// Nothing between suspend and resume allocates, locks or calls into a
    /// runtime: the held thread may own any of those locks.
    private func capture(_ thread: thread_t, holding: Bool) -> Int {
        #if arch(arm64)
        guard thread != 0 else { return 0 }
        if holding { guard thread_suspend(thread) == KERN_SUCCESS else { return 0 } }
        var state = arm_thread_state64_t()
        var count = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &state) { pointer in
            pointer.withMemoryRebound(to: natural_t.self, capacity: Int(count)) {
                thread_get_state(thread, ARM_THREAD_STATE64, $0, &count)
            }
        }
        var written = 0
        if result == KERN_SUCCESS {
            frames[0] = Self.code(state.__pc)
            frames[1] = Self.code(state.__lr)
            written = Self.walk(framePointer: state.__fp, into: frames, from: 2, capacity: Self.maximumFrames)
        }
        if holding { thread_resume(thread) }
        return written
        #else
        return 0
        #endif
    }

    /// Return addresses up the frame-pointer chain, read through the kernel
    /// so a bad pointer ends the walk instead of the process.
    private static func walk(framePointer: UInt64, into frames: UnsafeMutablePointer<UInt64>,
                             from start: Int, capacity: Int) -> Int {
        var written = start
        var pointer = framePointer
        var pair: (UInt64, UInt64) = (0, 0)
        while written < capacity, pointer != 0, pointer & 0x7 == 0 {
            var size: vm_size_t = 0
            let read = withUnsafeMutablePointer(to: &pair) {
                vm_read_overwrite(mach_task_self_, vm_address_t(pointer), 16,
                                  vm_address_t(UInt(bitPattern: $0)), &size)
            }
            guard read == KERN_SUCCESS, size == 16 else { break }
            let address = code(pair.1)
            guard address != 0 else { break }
            frames[written] = address
            written += 1
            // The stack grows down: a caller's frame is always higher.
            guard pair.0 > pointer else { break }
            pointer = pair.0
        }
        return written
    }

    /// A code address without pointer-authentication bits.
    private static func code(_ address: UInt64) -> UInt64 { address & 0x0000_000F_FFFF_FFFF }

    /// `image symbol+offset` per frame, innermost first, joined with " < ".
    static func describe(_ frames: UnsafeMutablePointer<UInt64>, count: Int) -> String {
        guard count > 0 else { return "unavailable" }
        var parts: [String] = []
        parts.reserveCapacity(count)
        for index in 0..<count {
            let address = frames[index]
            var info = Dl_info()
            guard dladdr(UnsafeRawPointer(bitPattern: UInt(address)), &info) != 0 else {
                parts.append("0x" + String(address, radix: 16))
                continue
            }
            let image = info.dli_fname.map { String(cString: $0) }.map { ($0 as NSString).lastPathComponent } ?? "?"
            if let symbol = info.dli_sname, let base = info.dli_saddr {
                let name = demangled(String(cString: symbol))
                parts.append("\(image) \(name)+\(address - UInt64(UInt(bitPattern: base)))")
            } else if let base = info.dli_fbase {
                parts.append("\(image)+0x" + String(address - UInt64(UInt(bitPattern: base)), radix: 16))
            } else {
                parts.append(image)
            }
        }
        return parts.joined(separator: " < ")
    }

    private static func demangled(_ name: String) -> String {
        guard name.hasPrefix("$s") || name.hasPrefix("_$s") || name.hasPrefix("_T") else { return name }
        guard let pointer = name.withCString({ qaSwiftDemangle($0, UInt(strlen($0)), nil, nil, 0) }) else { return name }
        defer { free(pointer) }
        let text = String(cString: pointer)
        // Generic SwiftUI types run to thousands of characters.
        return text.count > 180 ? String(text.prefix(180)) + "…" : text
    }
}

@_silgen_name("swift_demangle")
private func qaSwiftDemangle(_ mangledName: UnsafePointer<CChar>?, _ mangledNameLength: UInt,
                             _ outputBuffer: UnsafeMutablePointer<CChar>?,
                             _ outputBufferSize: UnsafeMutablePointer<UInt>?,
                             _ flags: UInt32) -> UnsafeMutablePointer<CChar>?

// MARK: - Frames

/// Frame pacing as the main thread sees it. Times are the display link's own
/// refresh times, so an interval is a whole number of refreshes: one refresh
/// is on time, more than one means the main thread missed the ones between.
struct QAFramePacing: Equatable {
    private(set) var frames = 0
    private(set) var missed = 0
    private(set) var hitchSeconds = 0.0
    private(set) var worstInterval = 0.0
    private(set) var expected = 0.0
    private(set) var firstTimestamp: Double?
    private(set) var lastTimestamp: Double?

    var seconds: Double {
        guard let firstTimestamp, let lastTimestamp else { return 0 }
        return lastTimestamp - firstTimestamp
    }

    /// Milliseconds of lateness per second of the window (Apple's hitch time ratio).
    var hitchRatio: Double { seconds > 0 ? hitchSeconds * 1000 / seconds : 0 }

    mutating func record(timestamp: Double, refresh: Double) {
        defer { lastTimestamp = timestamp }
        guard refresh > 0 else { return }
        expected = refresh
        guard let lastTimestamp else {
            firstTimestamp = timestamp
            return
        }
        let interval = timestamp - lastTimestamp
        guard interval > 0 else { return }
        frames += 1
        worstInterval = max(worstInterval, interval)
        let skipped = Int((interval / refresh).rounded()) - 1
        if skipped > 0 {
            missed += skipped
            hitchSeconds += interval - refresh
        }
    }

    func line(journey: String, at now: Double) -> String {
        func ms(_ value: Double) -> String { String(format: "%.1f", value * 1000) }
        return "VPSTUDIO_QA_FRAMES journey=\(journey) t=\(String(format: "%.3f", now))"
            + " seconds=\(String(format: "%.2f", seconds)) frames=\(frames) refresh_ms=\(ms(expected))"
            + " missed=\(missed) hitch_ms_per_s=\(String(format: "%.1f", hitchRatio)) worst_ms=\(ms(worstInterval))"
    }
}

@MainActor
final class QAFrameTrace {
    static let shared = QAFrameTrace()

    private var window = QAFramePacing()
    private var observer: NSObjectProtocol?
    private static let windowSeconds = 5.0

    /// Letters, digits, dot and dash only, so a mark can never carry a title or an address.
    nonisolated static func journeyName(_ raw: String) -> String {
        let kept = raw.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || $0 == "." || $0 == "-"
        }
        let name = String(String.UnicodeScalarView(kept.prefix(40)))
        return name.isEmpty ? "mark" : name
    }

    private func close(journey: String) {
        guard window.frames > 0 else { return }
        QAResponsivenessTrace.emit(window.line(journey: journey, at: QAResponsivenessTrace.uptime()))
        window = QAFramePacing()
    }

    #if os(macOS)
    // No per-window display link to follow on the Mac build.
    var isWatching: Bool { false }
    func start() {}
    #else
    private var link: CADisplayLink?
    var isWatching: Bool { link != nil }

    func start() {
        guard link == nil else { return }
        let link = CADisplayLink(target: Target(), selector: #selector(Target.tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        observer = NotificationCenter.default.addObserver(
            forName: QAResponsivenessTrace.frameMark, object: nil, queue: .main
        ) { note in
            let name = (note.object as? String).map(QAFrameTrace.journeyName) ?? "mark"
            MainActor.assumeIsolated { QAFrameTrace.shared.close(journey: name) }
        }
        QAResponsivenessTrace.emit("VPSTUDIO_QA_FRAMES watching window_s=\(Int(Self.windowSeconds))")
    }

    fileprivate func tick(_ link: CADisplayLink) {
        window.record(timestamp: link.timestamp, refresh: link.targetTimestamp - link.timestamp)
        if window.seconds >= Self.windowSeconds { close(journey: "window") }
    }

    private final class Target: NSObject {
        @objc func tick(_ link: CADisplayLink) { MainActor.assumeIsolated { QAFrameTrace.shared.tick(link) } }
    }
    #endif
}
