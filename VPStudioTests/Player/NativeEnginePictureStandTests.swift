import Foundation
import Testing
@testable import VPStudio

@Suite("What stands behind the picture")
struct NativeEnginePictureStandTests {
    @Test func tellsALateReadFromALateHandOver() {
        var short = NativeEnginePictureStand()
        short.look(now: 10, next: nil, waiting: 0, readTo: 10.1, ended: false)
        #expect(short.empty == 1 && short.late == 0 && abs(short.leastInHand - 0.1) < 1e-9)
        var held = NativeEnginePictureStand()
        held.look(now: 10, next: 9.9, waiting: 12, readTo: 25, ended: false)
        #expect(held.empty == 0 && held.late == 1 && held.leastInHand == 15 && held.leastMargin < 0)
    }

    @Test func keepsTheWorstOfAWindowAndStartsAnew() {
        var stand = NativeEnginePictureStand()
        for (next, waiting) in [(11.5, 40), (10.4, 9), (12.0, 60)] {
            stand.look(now: 10, next: next, waiting: waiting, readTo: 30, ended: false)
        }
        #expect(stand.takeLine(heat: .fair) == "picture stand looks=3 margin=0.40s waiting=9 hand=20.00s empty=0 late=0 heat=1")
        #expect(stand.takeLine() == nil)
    }

    @Test func anEndedFilmIsNoShortage() {
        var stand = NativeEnginePictureStand()
        stand.look(now: 10, next: nil, waiting: 0, readTo: 10, ended: true)
        #expect(stand.looks == 0)
    }
}
