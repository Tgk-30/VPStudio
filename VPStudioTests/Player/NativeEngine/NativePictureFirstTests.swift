import AVFoundation
import CoreVideo
import Foundation
import Testing
@testable import VPStudio

/// Sound and picture run on one clock. After a start or a jump the pictures between the last key picture and the place asked for
/// have to be decoded first; a clock that runs meanwhile plays the sound over the old picture. Goes through a session in a window,
/// as the app does, and uses nothing but the engine's older interface, so it also runs on an engine that does not wait: there it is red.
@Suite("Sound and picture begin together", .serialized)
@MainActor
struct NativePictureFirstTests {
    /// 4K, and only its first picture is a key picture (`NativeFarFromAKeyPicture.md`).
    static let film = "far-from-a-key-picture.mp4"

    /// The number a picture carries: eight blocks across the upper half, white for a one.
    static func number(_ picture: CVPixelBuffer?) -> Int? {
        guard let grid = picture.flatMap(StereoLayoutGuess.lumaGrid) else { return nil }
        let row = StereoLayoutGuess.gridHeight / 4 * StereoLayoutGuess.gridWidth
        return (0..<8).reduce(0) { $0 | (grid[row + (2 * $1 + 1) * StereoLayoutGuess.gridWidth / 16] > 128 ? 1 << $1 : 0) }
    }

    private func mounted() throws -> VPPlaybackSession {
        let window = try VPSessionFixture.requireDisplayWindow(), session = VPPlaybackSession(muted: true)
        session.view.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        window.addSubview(session.view)
        session.view.layoutIfNeeded()
        return session
    }

    /// Waits for the first picture from `first` on and looks how far the clock is by then.
    private func expectTogether(_ what: String, _ session: VPPlaybackSession, at target: Double, first: Int) async {
        let engine = session.engine
        var seen = -1, ran = 0.0
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline {
            if let number = Self.number(engine.videoRenderer.displayedPixelBuffer()), number >= first {
                seen = number
                ran = engine.synchronizer.rate == 0 ? 0 : engine.synchronizer.currentTime().seconds - target
                break
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        print("[picture first] \(what) \(target): the clock had run \(String(format: "%.2f", ran)) s when picture \(seen) came")
        #expect((first...first + 3).contains(seen), "\(what) \(target) begins with picture \(seen): \(engine.diagnostics)")
        #expect(ran < 0.2, "\(what) \(target): \(ran) s of sound over the old picture")
        #expect(await NativeEngineFixtures.wait(10) { session.state == .playing }, "\(engine.diagnostics)")
    }

    @Test(arguments: [(0.0, 0), (8.3, 200)])
    func aStart(at target: Double, first: Int) async throws {
        let session = try mounted()
        defer { session.shutdown(); session.view.removeFromSuperview() }
        session.prepare(.init(stream: .nativeLocal(try NativeEngineFixtures.url(Self.film)), start: target, autoplay: true))
        await expectTogether("start at", session, at: target, first: first)
    }

    @Test func aJump() async throws {
        let session = try mounted()
        defer { session.shutdown(); session.view.removeFromSuperview() }
        session.prepare(.init(stream: .nativeLocal(try NativeEngineFixtures.url(Self.film)), autoplay: true))
        try #require(await NativeEngineFixtures.wait(10) { session.state == .playing && session.currentTime > 0.3 }, "\(session.diagnostics)")
        // 96 pictures to decode first, then 199.
        for (target, first) in [(4.0, 96), (8.3, 200)] {
            session.seek(to: target)
            await expectTogether("jump to", session, at: target, first: first)
        }
    }
}
