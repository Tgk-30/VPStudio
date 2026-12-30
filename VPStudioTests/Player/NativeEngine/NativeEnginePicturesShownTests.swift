import AVFoundation
import CoreVideo
import os
import Testing
@testable import VPStudio

/// Two silent films of 240 pictures whose pictures come two and more places before their turn, in runs of eight and seven.
/// Every picture carries its number. Uses nothing but the engine's older interface, so it also runs on an engine without
/// `NativeEnginePictureOrder`: there it is red.
@Suite("Every picture is shown", .serialized)
@MainActor
struct NativeEnginePicturesShownTests {
    /// Eight blocks across the upper half, white for a one.
    static func number(_ picture: CVPixelBuffer?) -> Int? {
        guard let grid = picture.flatMap(StereoLayoutGuess.lumaGrid) else { return nil }
        let row = StereoLayoutGuess.gridHeight / 4 * StereoLayoutGuess.gridWidth
        return (0..<8).reduce(0) { $0 | (grid[row + (2 * $1 + 1) * StereoLayoutGuess.gridWidth / 16] > 128 ? 1 << $1 : 0) }
    }

    /// Read off the screen, picture by picture. In the YAWF Player 80 and 72 of the 240 were missing, in groups of up to six,
    /// always those before the middle one of a run. A busy Mac can miss reading a few: the system's own count is printed too.
    @Test(arguments: ["layered-pictures.mp4", "layered-pictures-hevc.mkv"])
    func aFilmInLayersIsShownWhole(_ film: String) async throws {
        let player = NativeEnginePlayer(muted: true)
        let view = try ContainerFixtures.mount(player.displayLayer)
        defer { player.close(); view.removeFromSuperview() }
        await player.open(try await NativeEngineFixtures.input(film))
        try #require(player.info?.decodesVideo == false, "the system decodes it: \(player.diagnostics)")
        var shown: [Int] = [], last: CVPixelBuffer?
        let deadline = ContinuousClock.now + .seconds(20)
        while player.state != .ended, ContinuousClock.now < deadline {
            if let picture = player.videoRenderer.displayedPixelBuffer(), picture !== last {
                last = picture
                if let number = Self.number(picture), number != shown.last { shown.append(number) }
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(player.state == .ended, "\(player.diagnostics)")
        let missing = Set(0..<240).subtracting(shown).sorted()
        let count = OSAllocatedUnfairLock(initialState: "no answer")
        #if DEBUG
        player.askShownPictures(player.videoRenderer) { totals in
            count.withLock { $0 = totals.map { "due=\($0.due) dropped=\($0.dropped)" } ?? "not offered" }
        }
        _ = await NativeEngineFixtures.wait(2) { count.withLock { $0 } != "no answer" }
        #endif
        print("[pictures shown] \(film) read=\(240 - missing.count) missing=\(missing) system: \(count.withLock { $0 })")
        #expect(missing.count <= 24, "missing \(missing.count): \(missing)")
        #expect(shown == shown.sorted(), "each in its turn")
        // The film is over 50 ms before its end, which can be just before its last picture.
        #expect(shown.last ?? 0 >= 238)

        // Paused, a jump still shows its own picture and none that is decoded before it.
        player.pause()
        player.seek(to: 5)
        #expect(await NativeEngineFixtures.wait(10) {
            player.state == .paused && Self.number(player.videoRenderer.displayedPixelBuffer()) == 120
        }, "\(Self.number(player.videoRenderer.displayedPixelBuffer()) ?? -1) \(player.diagnostics)")
    }
}
