import Foundation
import Testing
@testable import VPStudio

@Suite("Window startup and room motion")
struct MotionHandoffTests {
    @Test func coldWaitOnlyAfterThreshold() {
        #expect(ColdStartPolicy.mark(waiting: true, cold: true, elapsed: .milliseconds(419), reduced: false) == .hidden)
        #expect(ColdStartPolicy.mark(waiting: true, cold: true, elapsed: .milliseconds(420), reduced: false) == .animated)
        #expect(ColdStartPolicy.reveal == 0.27)
    }

    @Test func readyWinsEvenDuringRevealAndWarmReturnsNeverRepeat() {
        for elapsed in [Duration.zero, .milliseconds(421), .seconds(2)] {
            for reduced in [false, true] {
                #expect(ColdStartPolicy.mark(waiting: false, cold: true, elapsed: elapsed, reduced: reduced) == .hidden)
                #expect(ColdStartPolicy.mark(waiting: true, cold: false, elapsed: elapsed, reduced: reduced) == .hidden)
            }
        }
    }

    @Test func reducedMotionWaitsWithoutAnIntro() {
        #expect(ColdStartPolicy.mark(waiting: true, cold: true, elapsed: .milliseconds(420), reduced: true) == .still)
        #expect(ColdStartPolicy.mark(waiting: false, cold: true, elapsed: .milliseconds(421), reduced: true) == .hidden)
    }

    @Test func pickerFollowsTheVisibleMovie() {
        #expect(RoomPickerRoute(open: true, nativeExpanded: false, roomShowsMovie: true) == .room)
        #expect(RoomPickerRoute(open: false, nativeExpanded: false, roomShowsMovie: true) == .window)
        #expect(RoomPickerRoute(open: true, nativeExpanded: false, roomShowsMovie: false) == .window)
        #expect(RoomPickerRoute(open: true, nativeExpanded: true, roomShowsMovie: true) == .system)
    }

    @Test func holdUntilReadyThenDipAndRevealInOneSecond() throws {
        var switcher = RoomSwitchPolicy()
        let ticket = switcher.begin()
        let id = try #require(ticket)
        #expect(switcher.levels(elapsed: 40, reduced: false) == .init(old: 1, new: 0))
        let ready = switcher.ready(id)
        #expect(ready)
        #expect(switcher.levels(elapsed: 0.18, reduced: false) == .init(old: 0.5, new: 0))
        #expect(switcher.levels(elapsed: 0.36, reduced: false) == .init(old: 0, new: 0))
        #expect(switcher.levels(elapsed: 0.68, reduced: false) == .init(old: 0, new: 0.5))
        #expect(switcher.levels(elapsed: 1, reduced: false) == .init(old: 0, new: 1))
        #expect(switcher.levels(elapsed: 0, reduced: true) == .init(old: 0, new: 1))
        let saved = switcher.save(id)
        #expect(saved)
        let rejected = switcher.begin()
        #expect(rejected == nil)
    }

    @Test func failureOrCancellationRestoresTheOriginalAtEveryStage() throws {
        for stage in 0...2 {
            var switcher = RoomSwitchPolicy()
            let ticket = switcher.begin()
            let id = try #require(ticket)
            if stage >= 1 {
                let ready = switcher.ready(id)
                #expect(ready)
            }
            if stage == 2 {
                let saved = switcher.save(id)
                #expect(saved)
            }
            switcher.finish(id)
            #expect(switcher.levels(elapsed: 1, reduced: false) == .init(old: 1, new: 0))
            let staleReady = switcher.ready(id)
            let staleSave = switcher.save(id)
            #expect(!staleReady)
            #expect(!staleSave)
        }
    }

    @Test func secondLoadSupersedesTheFirstButCannotInterruptTheFade() throws {
        var switcher = RoomSwitchPolicy()
        let first = switcher.begin()
        let second = switcher.begin()
        let a = try #require(first), b = try #require(second)
        let stale = switcher.ready(a)
        #expect(!stale)
        switcher.finish(a)
        let latest = switcher.ready(b)
        #expect(latest)
        let rejected = switcher.begin()
        #expect(rejected == nil)
        #expect(switcher.phase == .fading(b))
    }
}
