import CoreGraphics
import Foundation
import Testing
@testable import VPStudio

@MainActor
@Suite("Saved YAWF server website")
struct YAWFServerWebsiteTests {
    @Test func onlyTheSavedHTTPSRootIsSharedAndHasAnAddressSpecificPaddedQR() throws {
        let address = try endpoint(" HTTPS://Media.Example.Test:8443/ ")
        #expect(address.url.absoluteString == "https://media.example.test:8443")
        #expect(address.shareText == "https://media.example.test:8443")
        let image = try #require(YAWFServerWebsiteQR.code(for: address))
        let data = try #require(image.dataProvider?.data) as Data
        try #require(image.bitsPerPixel == 8 && image.width > 64 && image.width == image.height)
        try #require(data.count >= image.bytesPerRow * image.height)
        // Vision scanning is separately checked on the Mac from the exact
        // simulator render; this invariant also works in headless app tests.
        var quietZoneIsWhite = true
        var marks = 0
        for y in 0..<image.height {
            for x in 0..<image.width {
                let pixel = data[y * image.bytesPerRow + x]
                if min(x, y, image.width - x - 1, image.height - y - 1) < 32 {
                    quietZoneIsWhite = quietZoneIsWhite && pixel == 255
                } else if pixel == 0 {
                    marks += 1
                }
            }
        }
        #expect(quietZoneIsWhite && marks > 0)
        let other = try #require(YAWFServerWebsiteQR.code(for: try endpoint("https://other.example.test:8443")))
        let otherData = try #require(other.dataProvider?.data) as Data
        #expect(otherData != data)
    }

    @Test func reverseProxyKeepsTheBrowserPathWithoutAnExportPayload() throws {
        let address = try endpoint("https://media.example.test/services/yawf/")
        #expect(address.url.absoluteString == "https://media.example.test/services/yawf")
        #expect(address.shareText == nil)
        #expect(YAWFServerWebsiteQR.code(for: address) == nil)
    }

    @Test(arguments: [
        "https://sample:password@media.example.test",
        "https://media.example.test/?invite=private-fixture",
        "https://media.example.test/#token=private-fixture",
        "file:///test/web",
        "media.example.test"
    ])
    func unsafeOrAmbiguousInputIsNeverExposed(value: String) {
        #expect(YAWFServerWebsiteState.savedAddress(value) == .invalid)
    }

    @Test func distinguishesMissingLocalAndInsecureAddresses() throws {
        #expect(YAWFServerWebsiteState.savedAddress(nil) == .missing)
        #expect(YAWFServerWebsiteState.savedAddress(" ") == .missing)
        #expect(YAWFServerWebsiteState.savedAddress("http://media.example.test") == .httpsRequired)
        for base in ["localhost", "127.0.0.9", "[::1]"] {
            #expect(YAWFServerWebsiteState.savedAddress("https://\(base)") == .loopback)
        }
        // A public name that only starts like this device's address.
        let lookAlike = try endpoint("https://127.0.0.1.example.com")
        #expect(YAWFServerWebsiteState.savedAddress("https://127.0.0.1.example.com") == .ready(lookAlike))
    }

    @Test func changedOrDeletedAddressNeverOpensAnOlderSnapshot() async throws {
        let model = YAWFServerWebsiteModel()
        let a = try endpoint("https://first.example.test")
        let b = try endpoint("https://second.example.test")
        await model.load { a.url.absoluteString }
        #expect(model.state == .ready(a))
        #expect(await model.checkedURL(expected: a) { b.url.absoluteString } == nil)
        #expect(model.state == .ready(b) && model.notice != nil)
        #expect(await model.checkedURL(expected: b) { b.url.absoluteString } == b.url)
        #expect(await model.checkedURL(expected: b) { nil } == nil)
        #expect(model.state == .missing && model.qrCode == nil && model.notice == nil)
    }

    @Test func resetRetiresAHeldAddressAndRetryUsesOnlyTheNewValue() async throws {
        let model = YAWFServerWebsiteModel()
        let gate = WebsiteReadGate()
        let stale = Task { await model.load { await gate.read() } }
        let deadline = ContinuousClock.now + .seconds(2)
        while await !gate.isWaiting, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        let wasWaiting = await gate.isWaiting
        model.invalidate()
        await gate.finish("https://obsolete.example.test")
        await stale.value
        #expect(wasWaiting)
        #expect(model.state == .loading && model.qrCode == nil)

        struct Unavailable: Error {}
        await model.load { throw Unavailable() }
        #expect(model.state == .readFailed && model.qrCode == nil)
        let current = try endpoint("https://current.example.test")
        await model.load { current.url.absoluteString }
        #expect(model.state == .ready(current) && model.qrCode != nil)
        model.reportRejectedOpen(try endpoint("https://obsolete.example.test").url)
        #expect(model.notice == nil)
        model.reportRejectedOpen(current.url)
        #expect(model.notice?.contains("couldn’t open") == true)
    }

    private func endpoint(_ url: String) throws -> YAWFServerWebsiteAddress {
        guard case .ready(let address) = YAWFServerWebsiteState.savedAddress(url) else {
            throw WebsiteFixtureError.invalidFixture
        }
        return address
    }
}

private enum WebsiteFixtureError: Error { case invalidFixture }

private actor WebsiteReadGate {
    private var continuation: CheckedContinuation<String?, Never>?
    private var value: String?
    var isWaiting: Bool { continuation != nil }

    func read() async -> String? {
        if let value { return value }
        return await withCheckedContinuation { continuation = $0 }
    }

    func finish(_ value: String) {
        self.value = value
        continuation?.resume(returning: value)
        continuation = nil
    }
}
