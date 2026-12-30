import Foundation
import Testing
@testable import VPStudio

/// The download path must honour the same "user-configured server" exemption playback does.
///
/// Before this, `DownloadRedirectPolicy` applied only the public-internet rules, which reject
/// private and reserved hosts. A self-hosted YAWF Stream server on a LAN address played fine
/// but could never be downloaded from — the exact deployment the settings screen recommends.
/// These tests pin both halves: the exemption works, and it does not widen an inch further
/// than the single origin the user configured.
@Suite("Download Redirect Trusted Origin")
struct DownloadRedirectTrustedOriginTests {
    private static let lanOrigin = URL(string: "http://192.168.1.50:7777")!

    @Test
    func privateHostIsRejectedWithoutATrustedOrigin() {
        let lanURL = URL(string: "http://192.168.1.50:7777/api/external-stream/abc/token")!
        #expect(DownloadRedirectPolicy.allowsDownloadURL(lanURL) == false)
    }

    @Test
    func privateHostIsAllowedWhenItIsTheConfiguredServerOrigin() {
        let lanURL = URL(string: "http://192.168.1.50:7777/api/external-stream/abc/token")!
        #expect(
            DownloadRedirectPolicy.allowsDownloadURL(lanURL, trustedServerOrigin: Self.lanOrigin)
        )
        #expect(
            DownloadRedirectPolicy.allowsRedirect(
                to: URLRequest(url: lanURL),
                trustedServerOrigin: Self.lanOrigin
            )
        )
    }

    /// The exemption is same-origin, not "private hosts are fine now". A compromised or
    /// malicious server must not be able to redirect the download somewhere else.
    @Test
    func trustedOriginDoesNotWidenBeyondThatExactOrigin() {
        let cases: [String] = [
            "http://192.168.1.51:7777/api/external-stream/abc/token", // different host
            "http://192.168.1.50:8888/api/external-stream/abc/token", // different port
            "https://192.168.1.50:7777/api/external-stream/abc/token", // different scheme
            "http://169.254.169.254/latest/meta-data",                 // cloud metadata
            "http://evil.example.com/payload",                         // unrelated public host
        ]
        for raw in cases {
            let url = URL(string: raw)!
            #expect(
                DownloadRedirectPolicy.allowsDownloadURL(
                    url,
                    trustedServerOrigin: Self.lanOrigin
                ) == false,
                "\(raw) must not inherit the configured server's exemption"
            )
        }
    }

    /// Credentials or a query/fragment in the destination are refused even on the trusted
    /// origin, matching the playback rule this shares an implementation with.
    @Test
    func trustedOriginStillRefusesCredentialBearingOrDecoratedURLs() {
        let cases: [String] = [
            "http://user:pass@192.168.1.50:7777/api/external-stream/abc/token",
            "http://192.168.1.50:7777/api/external-stream/abc/token?redirect=1",
            "http://192.168.1.50:7777/api/external-stream/abc/token#frag",
        ]
        for raw in cases {
            guard let url = URL(string: raw) else { continue }
            #expect(
                DownloadRedirectPolicy.allowsDownloadURL(
                    url,
                    trustedServerOrigin: Self.lanOrigin
                ) == false,
                "\(raw) must be refused even on the configured origin"
            )
        }
    }

    /// Passing no trusted origin must behave exactly as the policy did before the parameter
    /// existed, for every shape of URL.
    ///
    /// Asserted as an equivalence rather than against a known-good public host on purpose:
    /// `PublicNetworkHostResolver` performs real DNS resolution, so any literal hostname makes
    /// the test depend on the sandbox's network rather than on the policy.
    @Test
    func omittingTheTrustedOriginLeavesThePolicyUnchanged() {
        let cases: [String] = [
            "https://cdn.example.com/movie.mkv",
            "http://192.168.1.50:7777/api/external-stream/abc/token",
            "http://169.254.169.254/latest/meta-data",
            "https://8.8.8.8/movie.mkv",
            "ftp://cdn.example.com/movie.mkv",
        ]
        for raw in cases {
            guard let url = URL(string: raw) else { continue }
            let explicitNil = DownloadRedirectPolicy.allowsDownloadURL(url, trustedServerOrigin: nil)
            let defaulted = DownloadRedirectPolicy.allowsDownloadURL(url)
            #expect(explicitNil == defaulted, "\(raw) changed meaning when the parameter defaulted")
            #expect(
                DownloadRedirectPolicy.allowsRedirect(to: URLRequest(url: url)) == defaulted,
                "\(raw) redirect check diverged from the destination check"
            )
        }

        // A nil URL is still refused outright.
        #expect(DownloadRedirectPolicy.allowsDownloadURL(nil) == false)
        #expect(DownloadRedirectPolicy.allowsDownloadURL(nil, trustedServerOrigin: Self.lanOrigin) == false)
    }

    /// The origin rides on the transfer request, so a resumed in-process transfer keeps it.
    @Test
    func transferRequestCarriesTheTrustedOrigin() {
        let request = DownloadManager.TransferRequest(
            url: URL(string: "http://192.168.1.50:7777/api/external-stream/abc/token"),
            resumeData: nil,
            requestHeaders: nil,
            maximumBytes: nil,
            trustedServerOrigin: Self.lanOrigin
        )
        #expect(request.trustedServerOrigin == Self.lanOrigin)

        let ordinary = DownloadManager.TransferRequest(url: nil, resumeData: nil)
        #expect(ordinary.trustedServerOrigin == nil)
    }
}
