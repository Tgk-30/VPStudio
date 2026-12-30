import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import Observation

struct YAWFServerWebsiteAddress: Equatable, Sendable {
    let url: URL

    fileprivate init(url: URL) { self.url = url }

    // Don't distribute arbitrary reverse-proxy paths. The browser can open
    // the user's exact saved base URL, but sharing is for server roots only.
    var shareText: String? {
        guard URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath.isEmpty == true else { return nil }
        return url.absoluteString
    }
}

enum YAWFServerWebsiteState: Equatable, Sendable {
    case loading, missing, invalid, httpsRequired, loopback, readFailed
    case ready(YAWFServerWebsiteAddress)

    static func savedAddress(_ value: String?) -> Self {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .missing }
        do {
            let url = try YAWFStreamURLPolicy.normalizedServerURL(value, allowsInsecureHTTP: false)
            if LocalNetworkAddress.kind(of: url.host) == .thisDevice { return .loopback }
            return .ready(.init(url: url))
        } catch YAWFStreamError.insecureHTTPRequiresOptIn {
            return .httpsRequired
        } catch {
            return .invalid
        }
    }
}

@MainActor
enum YAWFServerWebsiteQR {
    private static let fallbackContext = CIContext()

    static func code(for address: YAWFServerWebsiteAddress) -> CGImage? {
        guard let shareText = address.shareText else { return nil }
        let bytes = Data(shareText.utf8)
        guard bytes.count <= 320 else { return nil }
        let generator = CIFilter.qrCodeGenerator()
        generator.message = bytes
        generator.correctionLevel = "M"
        guard let output = generator.outputImage,
              let code = output.cgImage ?? fallbackContext.createCGImage(output, from: output.extent) else { return nil }

        // The generator supplies a backed bitmap. Compose the four-module
        // quiet zone and integral scale in Core Graphics, without a CI render.
        let scale = 8, inset = 4 * scale
        let width = code.width * scale + 2 * inset
        let height = code.height * scale + 2 * inset
        guard let bitmap = CGContext(data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        bitmap.setFillColor(gray: 1, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: width, height: height))
        bitmap.interpolationQuality = .none
        bitmap.draw(code, in: CGRect(x: inset, y: inset, width: width - 2 * inset, height: height - 2 * inset))
        return bitmap.makeImage()
    }
}

@Observable @MainActor
final class YAWFServerWebsiteModel {
    private(set) var state: YAWFServerWebsiteState = .loading
    private(set) var qrCode: CGImage?
    private(set) var notice: String?
    private(set) var isCheckingOpen = false
    private var generation = UUID()

    func invalidate() {
        generation = UUID()
        state = .loading
        qrCode = nil
        notice = nil
        isCheckingOpen = false
    }

    func load(readAddress: () async throws -> String?) async {
        invalidate()
        let request = generation
        let next = await readState(readAddress)
        guard !Task.isCancelled, generation == request else { return }
        publish(next)
    }

    func checkedURL(expected: YAWFServerWebsiteAddress, readAddress: () async throws -> String?) async -> URL? {
        guard state == .ready(expected), !isCheckingOpen else { return nil }
        let request = generation
        isCheckingOpen = true
        notice = nil
        defer { if generation == request { isCheckingOpen = false } }
        let next = await readState(readAddress)
        guard !Task.isCancelled, generation == request, state == .ready(expected) else { return nil }
        guard next == .ready(expected) else {
            invalidate()
            publish(next)
            if case .ready = next { notice = "The saved address changed. Review it before opening." }
            return nil
        }
        return expected.url
    }

    func reportRejectedOpen(_ url: URL) {
        guard case .ready(let address) = state, address.url == url else { return }
        notice = "The system couldn’t open this address. Try again or enter it in your browser."
    }

    private func readState(_ readAddress: () async throws -> String?) async -> YAWFServerWebsiteState {
        do { return try await .savedAddress(readAddress()) }
        catch { return .readFailed }
    }

    private func publish(_ next: YAWFServerWebsiteState) {
        qrCode = nil
        if case .ready(let address) = next { qrCode = YAWFServerWebsiteQR.code(for: address) }
        state = next
    }
}
