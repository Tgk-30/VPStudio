import Foundation
import Testing
@testable import VPStudio

@Suite("Local network address")
struct LocalNetworkAddressTests {
    @Test(arguments: [
        ("localhost", LocalNetworkAddress.Kind.thisDevice), ("media.localhost", .thisDevice), ("127.0.0.1", .thisDevice),
        ("127.255.0.9", .thisDevice), ("::1", .thisDevice), ("[::1]", .thisDevice), ("0:0:0:0:0:0:0:1", .thisDevice),
        ("::ffff:127.0.0.1", .thisDevice),
        ("10.0.0.5", .privateAddress), ("172.16.0.1", .privateAddress), ("172.31.9.9", .privateAddress),
        ("192.168.1.20", .privateAddress), ("169.254.3.4", .privateAddress), ("[fd12:3456::1]", .privateAddress),
        ("fc00::1", .privateAddress), ("fe80::1", .privateAddress), ("febf::1", .privateAddress),
        ("fe80::1%en0", .privateAddress), ("::ffff:10.0.0.5", .privateAddress),
        ("100.64.0.1", .sharedAddress), ("100.127.255.254", .sharedAddress),
        ("NAS.Local", .localName), ("müller.local", .localName), ("m%C3%BCller.local", .localName), ("nas。local", .localName),
        // Any name that ends in .local, however many parts it has.
        ("a.b.local", .localName),
        ("server.lan", .privateName), ("box.home.arpa", .privateName), ("api.internal", .privateName),
        ("nas", .shortName), ("My-NAS", .shortName),
    ])
    func hostsOnTheViewersOwnNetwork(host: String, kind: LocalNetworkAddress.Kind) {
        #expect(LocalNetworkAddress.kind(of: host) == kind)
    }

    @Test(arguments: [
        // Names that only look like a local address or name.
        "127.0.0.1.example.com", "127.0.0.1%2Eexample.com", "10.0.0.1.evil.test", "nas.example.com", "localhost.example.com", "local.example.com",
        "fd12.example.com", "notlocal.com", "evil.arpa", "müller.example.com", "evil。com", "home.arpa", "box.tail1234.ts.net",
        // Neighbours of the private ranges, and public or reserved addresses.
        "8.8.8.8", "203.0.113.9", "172.15.0.1", "172.32.0.1", "192.169.1.1", "100.63.0.1", "100.128.0.1", "0.0.0.0",
        "2001:db8::1", "fd::1", "fec0::1", "::", "::ffff:8.8.8.8", "fd12::1%en0",
        // Numbers in other spellings: 134744072 is 8.8.8.8.
        "134744072", "0x7f000001", "0x7f.0.0.1", "010.0.0.1", "10.0.1", "10.0.0.256",
        // Not a host.
        "", "local", ".local", "foo..local", "nas.", "10.0.0.1.", "[nas]", "nas/x.local", "na s", "ä b.local",
    ])
    func everythingElseIsPublic(host: String) {
        #expect(LocalNetworkAddress.kind(of: host) == nil)
    }

    @Test(arguments: ["localhost", "127.0.0.1", "::1", "10.0.0.5", "172.16.0.1", "192.168.1.20", "169.254.3.4",
                      "fd12:3456::1", "fe80::1", "nas.local", "a.b.local", "müller.local", "nas"])
    func plainHTTPIsAllowed(host: String) {
        #expect(LocalNetworkAddress.allowsPlainHTTP(host))
    }

    /// The first four are private, but the system refuses plain HTTP to them.
    @Test(arguments: ["100.64.0.1", "server.lan", "box.home.arpa", "api.internal",
                      "203.0.113.9", "nas.example.com", "127.0.0.1.example.com", "nas.local.", "", nil])
    func plainHTTPIsNotAllowed(host: String?) {
        #expect(!LocalNetworkAddress.allowsPlainHTTP(host))
    }
}
