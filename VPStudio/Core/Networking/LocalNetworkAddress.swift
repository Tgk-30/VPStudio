import Foundation

/// The one answer to "is this host on the viewer's own device or network?".
///
/// It judges the host as written and looks nothing up. Addresses are parsed as
/// addresses and names compared by whole labels, so `127.0.0.1.example.com`
/// and `nas.example.com` are public. A number in any other spelling than the
/// usual one (`010.0.0.1`, `134744072`, `0x7f.1`) is not local either: what it
/// connects to depends on who reads it.
///
/// Local is not enough for plain HTTP: see `Kind.allowsPlainHTTP`.
enum LocalNetworkAddress {
    enum Kind: Equatable, Sendable {
        /// 127.0.0.0/8, ::1, `localhost` and names under it.
        case thisDevice
        /// 10/8, 172.16/12, 192.168/16, 169.254/16, fe80::/10, fc00::/7.
        case privateAddress
        /// 100.64/10, used by Tailscale and by carrier networks.
        case sharedAddress
        /// Names ending in .local.
        case localName
        /// Names ending in .lan, .home.arpa or .internal.
        case privateName
        /// A name without a dot, such as `nas`.
        case shortName

        /// False for the kinds that are private but that the system refuses
        /// over plain HTTP (App Transport Security) unless `Info.plist` names
        /// them. Allowing one takes that entry and a change here.
        var allowsPlainHTTP: Bool {
            switch self {
            case .thisDevice, .privateAddress, .localName, .shortName: true
            case .sharedAddress, .privateName: false
            }
        }
    }

    /// Whether a password or a session may go to this host without encryption.
    static func allowsPlainHTTP(_ host: String?) -> Bool { kind(of: host)?.allowsPlainHTTP == true }

    /// Nil for every host that may be reached over the public internet.
    static func kind(of rawHost: String?) -> Kind? {
        guard var host = rawHost?.lowercased(), !host.isEmpty else { return nil }
        // `URL.host()` gives `müller.local` as m%C3%BCller.local. In an IPv6
        // address the sign starts the interface name instead.
        if host.contains("%"), !host.contains(":") {
            guard let decoded = host.removingPercentEncoding?.lowercased() else { return nil }
            host = decoded
        }
        if !host.utf8.allSatisfy({ $0 < 0x80 }) {
            // `müller.local` in the form a connection uses, xn--mller-kva.local.
            var components = URLComponents()
            components.host = host
            guard let encoded = components.encodedHost else { return nil }
            host = encoded
        }
        let isBracketed = host.hasPrefix("[") && host.hasSuffix("]")
        if isBracketed { host = String(host.dropFirst().dropLast()) }
        if isBracketed || host.contains(":") { return ipv6Kind(host) }

        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard let last = labels.last, labels.allSatisfy(isNameLabel) else { return nil }
        if last.hasPrefix("0x") || last.utf8.allSatisfy(isDigit) {
            let octets = labels.compactMap(octet)
            return labels.count == 4 && octets.count == 4 ? ipv4Kind(octets) : nil
        }
        if last == "localhost" { return .thisDevice }
        // `local` alone is the ending, not a device.
        guard labels.count > 1 else { return last == "local" ? nil : .shortName }
        if last == "local" { return .localName }
        if last == "lan" || last == "internal" { return .privateName }
        return labels.count > 2 && labels.suffix(2) == ["home", "arpa"] ? .privateName : nil
    }

    private static func isDigit(_ byte: UInt8) -> Bool { (48...57).contains(byte) }

    private static func isNameLabel(_ label: Substring) -> Bool {
        !label.isEmpty && label.utf8.allSatisfy { isDigit($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }
    }

    /// 0 to 255 in plain decimal, without a leading zero.
    private static func octet(_ label: Substring) -> UInt8? {
        label.utf8.allSatisfy(isDigit) && (label.count == 1 || label.first != "0") ? UInt8(label) : nil
    }

    private static func ipv4Kind(_ octets: [UInt8]) -> Kind? {
        switch (octets[0], octets[1]) {
        case (127, _): .thisDevice
        case (10, _), (172, 16...31), (192, 168), (169, 254): .privateAddress
        case (100, 64...127): .sharedAddress
        default: nil
        }
    }

    private static func ipv6Kind(_ host: String) -> Kind? {
        // A link-local address may name its interface: fe80::1%en0.
        let parts = host.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
        var address = in6_addr()
        guard inet_pton(AF_INET6, String(parts[0]), &address) == 1 else { return nil }
        let bytes = withUnsafeBytes(of: &address) { Array($0) }
        if parts.count > 1 { return isLinkLocal(bytes) && isNameLabel(parts[1]) ? .privateAddress : nil }
        return ipv6Kind(bytes)
    }

    private static func isLinkLocal(_ bytes: [UInt8]) -> Bool { bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80 }

    private static func ipv6Kind(_ bytes: [UInt8]) -> Kind? {
        if isLinkLocal(bytes) || bytes[0] & 0xfe == 0xfc { return .privateAddress }
        if bytes.dropLast().allSatisfy({ $0 == 0 }) { return bytes[15] == 1 ? .thisDevice : nil }
        // ::ffff:10.0.0.5 is the IPv4 address in it.
        let isMapped = bytes[..<10].allSatisfy { $0 == 0 } && bytes[10] == 0xff && bytes[11] == 0xff
        return isMapped ? ipv4Kind(Array(bytes[12...])) : nil
    }
}
