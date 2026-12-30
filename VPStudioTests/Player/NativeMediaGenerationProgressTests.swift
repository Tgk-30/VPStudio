import Foundation
import Testing
@testable import VPStudio

@Suite("Native generation recovery")
struct NativeMediaGenerationProgressTests {
    @Test func productiveNativeStartupKeepsOnlyItsFiniteExistingBudget() {
        func waits(_ elapsed: TimeInterval, _ budget: TimeInterval = 24, progressing: Bool = true) -> Bool {
            NativeMediaGenerationProgressPolicy.shouldExtendStartupWait(generationProgressing: progressing,
                elapsed: elapsed, budget: budget)
        }
        #expect(waits(8) && waits(23.999))
        #expect(!waits(8, progressing: false) && !waits(24) && !waits(25))
        for value: TimeInterval in [-1, .nan, .infinity] {
            #expect(!waits(value) && !waits(0, value))
        }
        #expect(!waits(0, 0))
    }

    @Test(arguments: [0.0, 4.5, 14.999])
    func productiveGenerationHasBoundedBufferingGrace(elapsed: Double) {
        #expect(NativeMediaGenerationProgressPolicy.shouldKeepWaiting(isBuffering: true, transportWaiting: true, playbackRequested: true,
            stopped: false, activeJobs: 1, lastGenerationUptime: 100, nowUptime: 100 + elapsed))
    }

    @Test func missingStaleStoppedOrUnrequestedWorkCannotHideAFailedDecoder() {
        func waits(buffering: Bool = true, waiting: Bool = true, requested: Bool = true, stopped: Bool = false, jobs: Int = 1,
                   last: Double? = 100, now: Double = 104) -> Bool {
            NativeMediaGenerationProgressPolicy.shouldKeepWaiting(isBuffering: buffering, transportWaiting: waiting, playbackRequested: requested,
                stopped: stopped, activeJobs: jobs, lastGenerationUptime: last, nowUptime: now)
        }
        #expect(!waits(waiting: false) && !waits(buffering: false) && !waits(requested: false) && !waits(stopped: true) && !waits(jobs: 0))
        #expect(!waits(last: nil) && !waits(last: -.infinity) && !waits(last: .nan) && !waits(last: -1))
        #expect(!waits(now: 99) && !waits(now: .infinity) && !waits(now: .nan) && !waits(now: 115))
    }

    @Test func actualCompletedMediaPublishesMonotonicProgressAndShutdownRevokesIt() async throws {
        let url = try #require(Bundle(for: NativeGenerationProgressBundleMarker.self)
            .url(forResource: "NativeMediaClosedHEVCClock", withExtension: "mkv"))
        let session = try NativeMediaVODSession(readerFactory: { _ in try NativeMediaFileReader(url: url) })
        let before = ProcessInfo.processInfo.systemUptime
        do {
            _ = try await session.start(preparingSourceTime: 0)
            let state = session.snapshot, last = try #require(session.snapshot.lastGenerationUptime)
            #expect(state.generations > 0 && !state.stopped && last >= before && last <= ProcessInfo.processInfo.systemUptime)
            await session.shutdown()
            #expect(session.snapshot.stopped && session.snapshot.activeJobs == 0)
        } catch { await session.shutdown(); throw error }
    }

    @Test func retryRetainsNativeRoutingOnlyForTheSameAdmittedSource() {
        let local = Fixtures.stream(url: "file:///tmp/source.mp4", quality: .hd720p, codec: .h264, hdr: .sdr,
            fileName: "source.mp4", debridService: "local")
        #expect(!AVPlayerEngine.shouldMinimizeStalls(for: local, remuxMatroska: false))
        #expect(AVPlayerEngine.shouldMinimizeStalls(for: local, remuxMatroska: true))

        #expect(NativeMediaGenerationProgressPolicy.preferredRecoveryEngine(explicit: nil, remuxMatroska: true, matchesSource: true) == .avPlayer)
        #expect(NativeMediaGenerationProgressPolicy.preferredRecoveryEngine(explicit: .ksPlayer, remuxMatroska: true, matchesSource: true) == .ksPlayer)
        #expect(NativeMediaGenerationProgressPolicy.preferredRecoveryEngine(explicit: nil, remuxMatroska: false, matchesSource: true) == nil)
        #expect(NativeMediaGenerationProgressPolicy.preferredRecoveryEngine(explicit: .avPlayer, remuxMatroska: true, matchesSource: false) == nil)

        func remux(canAttempt: Bool = true, pending: Bool = false, matches: Bool = false,
                   requested: Bool = false, active: Bool = false) -> Bool {
            NativeMediaGenerationProgressPolicy.shouldRemux(canAttempt: canAttempt, pendingHandoffMatches: pending,
                recoveryMatches: matches, recoveryRequestsNative: requested, activeNativeItemMatches: active)
        }
        #expect(remux(pending: true) && remux(matches: true, requested: true) && remux(matches: true, active: true))
        #expect(!remux() && !remux(requested: true) && !remux(active: true) && !remux(matches: true))
        #expect(!remux(canAttempt: false, pending: true, matches: true, requested: true, active: true))
    }
}

private final class NativeGenerationProgressBundleMarker: NSObject {}
