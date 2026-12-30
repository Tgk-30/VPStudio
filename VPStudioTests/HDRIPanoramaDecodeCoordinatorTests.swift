import Foundation
import Testing
@testable import VPStudio

#if os(visionOS)
import CoreGraphics

@Suite("HDRI Panorama Decode Coordinator")
struct HDRIPanoramaDecodeCoordinatorTests {
    @Test
    func sameKeyCoalescesConcurrentRequestsToSingleDecode() async {
        let coordinator = HDRIPanoramaDecodeCoordinator()
        let callLog = ThreadSafeLog()
        let startGate = DispatchSemaphore(value: 0)
        let expected = makeDecodedImages(gray: 32)
        let key = HDRICacheKey(assetID: "coalesced", modificationDate: nil, fileSizeBytes: nil)
        let decodeURL = URL(fileURLWithPath: "/tmp/decode-coalesced.url")

        let request = { (_: URL) -> HDRISkyboxDecodedImages? in
            callLog.append("started")
            guard startGate.wait(timeout: .now() + 10) == .success else { return nil }
            return expected
        }

        let first = Task {
            await coordinator.decodedImages(for: key, url: decodeURL, decode: request)
        }
        let second = Task {
            await coordinator.decodedImages(for: key, url: decodeURL, decode: request)
        }
        let third = Task {
            await coordinator.decodedImages(for: key, url: decodeURL, decode: request)
        }

        await waitUntil({ await coordinator.pendingRequestCount(for: key) == 3 }, timeout: 2_000, pollInterval: 5)
        #expect(await coordinator.pendingRequestCount(for: key) == 3)
        // Release even a broken coalescing implementation so it fails, not hangs.
        for _ in 0..<3 { startGate.signal() }

        let results = await [
            await first.value,
            await second.value,
            await third.value
        ]

        #expect(callLog.snapshotCount() == 1)
        #expect(results.allSatisfy { $0?.sky === expected.sky && $0?.imageBasedLighting === expected.imageBasedLighting })
        #expect(results.allSatisfy { $0 != nil })
        #expect(await coordinator.pendingRequestCount(for: key) == 0)
    }

    @Test
    func differentKeysDecodeSerially() async {
        let coordinator = HDRIPanoramaDecodeCoordinator()
        let callLog = ThreadSafeLog()
        let gateA = DispatchSemaphore(value: 0)
        let gateB = DispatchSemaphore(value: 0)
        let keyA = HDRICacheKey(assetID: "serial-a", modificationDate: nil, fileSizeBytes: nil)
        let keyB = HDRICacheKey(assetID: "serial-b", modificationDate: nil, fileSizeBytes: nil)
        let decodeA = URL(fileURLWithPath: "/tmp/decode-serial-a.url")
        let decodeB = URL(fileURLWithPath: "/tmp/decode-serial-b.url")
        let firstImage = makeDecodedImages(gray: 32)
        let secondImage = makeDecodedImages(gray: 64)
        let request = { (url: URL) -> HDRISkyboxDecodedImages? in
            switch url.lastPathComponent {
            case decodeA.lastPathComponent:
                callLog.append("start-a")
                guard gateA.wait(timeout: .now() + 10) == .success else { return nil }
                callLog.append("done-a")
                return firstImage
            default:
                callLog.append("start-b")
                guard gateB.wait(timeout: .now() + 10) == .success else { return nil }
                callLog.append("done-b")
                return secondImage
            }
        }

        let first = Task { await coordinator.decodedImages(for: keyA, url: decodeA, decode: request) }
        await waitUntil({ await callLog.snapshot() == ["start-a"] }, timeout: 500, pollInterval: 5)
        #expect(callLog.snapshot() == ["start-a"])

        let second = Task { await coordinator.decodedImages(for: keyB, url: decodeB, decode: request) }
        try? await Task.sleep(for: .milliseconds(25))
        #expect(callLog.snapshot() == ["start-a"])

        gateA.signal()
        await waitUntil({ await callLog.snapshot().contains("done-a") }, timeout: 500, pollInterval: 5)
        gateB.signal()

        let values = await [
            await first.value,
            await second.value
        ]
        let log = await callLog.snapshot()
        #expect(log.prefix(2) == ["start-a", "done-a"])
        #expect(log.last == "done-b")
        #expect(log.contains("start-b"))
        #expect(values[0]?.sky === firstImage.sky)
        #expect(values[0]?.imageBasedLighting === firstImage.imageBasedLighting)
        #expect(values[1]?.sky === secondImage.sky)
        #expect(values[1]?.imageBasedLighting === secondImage.imageBasedLighting)
    }

    @Test
    func cancellingOneAwaiterDoesNotCancelSharedDecode() async {
        let coordinator = HDRIPanoramaDecodeCoordinator()
        let callLog = ThreadSafeLog()
        let startGate = DispatchSemaphore(value: 0)
        let expected = makeDecodedImages(gray: 128)
        let key = HDRICacheKey(assetID: "cancelable", modificationDate: nil, fileSizeBytes: nil)
        let decodeURL = URL(fileURLWithPath: "/tmp/decode-cancelable.url")

        let request = { (_: URL) -> HDRISkyboxDecodedImages? in
            callLog.append("started")
            guard startGate.wait(timeout: .now() + 10) == .success else { return nil }
            return expected
        }

        let first = Task {
            await coordinator.decodedImages(for: key, url: decodeURL, decode: request)
        }
        let second = Task {
            await coordinator.decodedImages(for: key, url: decodeURL, decode: request)
        }

        await waitUntil({ await coordinator.pendingRequestCount(for: key) == 2 }, timeout: 2_000, pollInterval: 5)
        #expect(await coordinator.pendingRequestCount(for: key) == 2)
        first.cancel()
        for _ in 0..<2 { startGate.signal() }

        let primary = await first.value
        let secondary = await second.value
        let count = await callLog.snapshotCount()

        #expect(count == 1)
        #expect(secondary != nil)
        #expect(primary == nil || (primary?.sky === expected.sky && primary?.imageBasedLighting === expected.imageBasedLighting))
    }
}

private final class ThreadSafeLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []

    func append(_ value: String) {
        lock.lock()
        entries.append(value)
        lock.unlock()
    }

    func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    func snapshotCount() -> Int {
        snapshot().count
    }
}

private func makeGrayImage(gray: UInt8) -> CGImage {
    let colorSpace = CGColorSpaceCreateDeviceGray()
    let context = CGContext(
        data: nil,
        width: 1,
        height: 1,
        bitsPerComponent: 8,
        bytesPerRow: 1,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.none.rawValue
    )!
    context.setFillColor(gray: CGFloat(gray) / 255.0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
    if let image = context.makeImage() {
        return image
    }
    fatalError("Expected in-memory CGImage creation to succeed.")
}

private func makeDecodedImages(gray: UInt8) -> HDRISkyboxDecodedImages {
    let image = makeGrayImage(gray: gray)
    return HDRISkyboxDecodedImages(sky: image, imageBasedLighting: image, isHDR: false)
}

private func waitUntil(
    _ predicate: @Sendable @escaping () async -> Bool,
    timeout: UInt64,
    pollInterval: UInt64
) async {
    let end = Date().addingTimeInterval(Double(timeout) / 1_000)
    while Date() < end {
        if await predicate() {
            return
        }
        try? await Task.sleep(for: .milliseconds(pollInterval))
    }
}

#endif
