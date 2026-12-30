import AVFoundation
import Foundation
import Testing
@testable import VPStudio

@Suite("Audio Timing adjustment lifecycle")
struct PlayerAudioTimingSliderTests {
    @Test func returningToTheStartingValueDoesNotApplyAnything() {
        var edit = PlayerAudioTimingSliderEdit()
        edit.begin(at: -200)
        #expect(edit.setValue(4_000, applied: -200) == nil)
        edit.begin(at: -200)
        #expect(edit.preview == 4_000)
        #expect(edit.setValue(-200, applied: -200) == nil)
        #expect(edit.end(at: -200) == nil)
        #expect(edit.preview == nil)
    }

    @Test func interruptionAndANewerAppliedValueBothRefuseThePreviousDrag() {
        var edit = PlayerAudioTimingSliderEdit()
        edit.begin(at: 800)
        #expect(edit.setValue(2_500, applied: 800) == nil)
        edit.interrupt()
        #expect(edit.preview == nil)
        #expect(edit.setValue(3_000, applied: 800) == nil)
        #expect(edit.end(at: 800) == nil)

        edit.begin(at: 800)
        #expect(edit.setValue(2_500, applied: 800) == nil)
        #expect(edit.end(at: -200) == nil)
        edit.begin(at: -200)
        #expect(edit.setValue(-300, applied: -200) == nil)
        #expect(edit.end(at: -200) == -300)
    }

    @Test func discreteAdjustmentsAreImmediateAndBoundedWithoutAnEditingCallback() {
        var edit = PlayerAudioTimingSliderEdit()
        #expect(edit.setValue(100, applied: 0) == 100)
        #expect(edit.setValue(100, applied: 100) == nil)
        #expect(edit.setValue(-Double.greatestFiniteMagnitude, applied: 0) == -10_000)
        #expect(edit.setValue(.infinity, applied: 0) == nil)
        #expect(edit.setValue(.nan, applied: 0) == nil)
        #expect(edit.preview == nil)
    }
}

private final class FlushProbe: AVSampleBufferAudioRenderer {
    private let lock = NSLock()
    private var count = 0

    var flushes: Int { lock.withLock { count } }

    override func flush() {
        lock.withLock { count += 1 }
    }
}
