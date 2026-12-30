import CoreGraphics
import Foundation
import Testing
import UIKit
import VideoToolbox
@testable import VPStudio

/// Opens a VPStudio Player session paused on screen and returns the decoded
/// picture it shows (the window player's own path, replacing direct
/// KSPlayer decoder reads in older tests).
@MainActor
enum VPSessionFixture {
    struct Opened {
        let session: VPPlaybackSession
        let picture: CGImage
        let close: () -> Void
    }

    // Don't take key status or lengthen a picture wait to fix a bad mount.
    private static weak var mounted: UIWindow?

    static func requireDisplayWindow() throws -> UIWindow {
        let window = try #require(VisibleTestWindow.current, "No visible player window: \(VisibleTestWindow.inventory)")
        return recordMount(window)
    }

    private static func recordMount(_ window: UIWindow) -> UIWindow {
        mounted = window
        print("[picture mount] \(VisibleTestWindow.describe(window))")
        return window
    }

    static func reportTimeout() {
        if let mounted { print("[picture timeout] \(VisibleTestWindow.describe(mounted))") }
    }

    static func displayWindow() async throws -> UIWindow {
        let deadline = ContinuousClock.now + .seconds(3)
        while true {
            try Task.checkCancellation()
            if let window = VisibleTestWindow.current { return recordMount(window) }
            guard ContinuousClock.now < deadline else {
                print("[picture mount timeout] \(VisibleTestWindow.inventory)")
                throw FixtureError.noVisibleWindow
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    static func status(_ session: VPPlaybackSession, in window: UIWindow) -> String {
        // A failure's associated message may contain a provider request.
        let phase = session.decoderState == .error ? "failed" : String(describing: session.state)
        return "state=\(phase) ready=\(session.isReadyToPlay) displayed=\(session.hasDisplayedPicture) "
            + "attached=\(session.view.window === window) hidden=\(window.isHidden) key=\(window.isKeyWindow) "
            + "active=\(window.windowScene?.activationState == .foregroundActive)"
    }

    static func openPaused(_ request: VPPlaybackSession.Request, timeout: Double = 10) async throws -> Opened {
        let window = try await displayWindow()
        let session = VPPlaybackSession(muted: true)
        session.view.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        window.addSubview(session.view)
        let close = { session.shutdown(); session.view.removeFromSuperview() }
        var handedOff = false
        defer { if !handedOff { close() } }
        var request = request
        request.autoplay = false
        session.prepare(request)
        let deadline = ContinuousClock.now + .seconds(timeout)
        while true {
            try Task.checkCancellation()
            if session.decoderState == .error { break }
            if session.isReadyToPlay, session.hasDisplayedPicture, let picture = session.thumbnail() {
                handedOff = true
                return Opened(session: session, picture: picture, close: close)
            }
            if ContinuousClock.now >= deadline { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw FixtureError.noPicture(status(session, in: window))
    }

    enum FixtureError: Error { case noVisibleWindow, noPicture(String) }
}

extension CVPixelBuffer {
    /// The decoded picture as an image (test pixel checks).
    func cgImage() -> CGImage? {
        var image: CGImage?
        return VTCreateCGImageFromCVPixelBuffer(self, options: nil, imageOut: &image) == noErr ? image : nil
    }
}
