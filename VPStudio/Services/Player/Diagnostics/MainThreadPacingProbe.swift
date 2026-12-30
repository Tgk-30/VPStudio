#if DEBUG
import Foundation
import QuartzCore

/// Debug builds (the simulator needs `VPSTUDIO_QA_MAIN_THREAD_PROBE=1`): a main-thread display link
/// that reports, every five seconds in the playback trace, how many vsyncs the
/// main thread missed and how often the player view's body ran. A late tick
/// means something held the main thread for more than a frame and a half;
/// every picture pushed from the main thread waited that long too.
@MainActor
enum MainThreadPacingProbe {
    private static var link: CADisplayLink?
    private static var stats = RoomMirrorStats()
    enum Section { case player, events, core, stage, overlays, controls, deck }
    private static var bodies: [Section: Int] = [:]

    static func startIfRequested() {
        #if targetEnvironment(simulator)
        guard ProcessInfo.processInfo.environment["VPSTUDIO_QA_MAIN_THREAD_PROBE"] == "1" else { return }
        #endif
        // On the headset (debug builds) it always runs: lag and slow taps
        // there can only be diagnosed from the log.
        guard link == nil else { return }
        let link = CADisplayLink(target: Target(), selector: #selector(Target.tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        MainThreadWork.start()
    }

    /// Whether the player's body should have its changes counted (`PlayerRedrawCauses`).
    static var namesChanges: Bool { link != nil }

    /// Observation can invalidate a section without evaluating PlayerView.body.
    /// These are evaluations, not frames; nested counts are not additive.
    static func noteBody(_ section: Section = .player) {
        guard link != nil else { return }
        bodies[section, default: 0] += 1
        if section == .player { MainThreadWork.drew(.player) }
    }

    fileprivate static func tick(_ link: CADisplayLink) {
        MainThreadWork.refresh(link)
        let now = RoomMirrorStats.now()
        if let summary = stats.record(tickStart: now, end: now, linkTimestamp: link.timestamp,
                                      linkDuration: link.duration, mirrored: false) {
            func count(_ section: Section) -> Int { bodies[section] ?? 0 }
            PlaybackTrace.emit("main pacing \(summary) playerBodies=\(count(.player))"
                + " eventsBodies=\(count(.events)) coreBodies=\(count(.core)) stageBodies=\(count(.stage))"
                + " overlayBodies=\(count(.overlays)) controlsBodies=\(count(.controls)) deckBodies=\(count(.deck))")
            bodies.removeAll(keepingCapacity: true)
            PlaybackTrace.emit(MainThreadWork.takeLine())
            if let causes = PlayerRedrawCauses.takeLine() { PlaybackTrace.emit(causes) }
        }
    }

    private final class Target: NSObject {
        @objc func tick(_ link: CADisplayLink) { MainActor.assumeIsolated { MainThreadPacingProbe.tick(link) } }
    }
}
#endif
