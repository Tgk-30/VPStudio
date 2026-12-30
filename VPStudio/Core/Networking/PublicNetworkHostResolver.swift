import Foundation

enum PublicNetworkHostResolver {
    typealias NumericAddressLookup = @Sendable (String) -> [String]?

    static func resolvesToPrivateOrReservedAddress(host rawHost: String) -> Bool {
        // Treat resolution failure as unsafe for untrusted network destinations.
        // A public-looking hostname that cannot be resolved at policy time cannot
        // be distinguished from a rebinding/proxy setup that will later point the
        // actual fetch at loopback, LAN, link-local, or metadata services.
        return !allAddressesArePublic(host: rawHost, lookup: systemNumericAddresses)
    }

    /// Screens a direct (non-debrid) stream/download destination.
    /// This is intentionally fail-closed: an unresolvable host is not a public
    /// resolved destination and must not be handed to playback/download code as
    /// a best-effort public URL.
    static func allowsResolvedDestination(for url: URL, lookup: NumericAddressLookup = systemNumericAddresses) -> Bool {
        guard let host = url.host else {
            return false
        }
        return allAddressesArePublic(host: host, lookup: lookup)
    }

    private static func allAddressesArePublic(host rawHost: String, lookup: NumericAddressLookup) -> Bool {
        let host = rawHost
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !host.isEmpty, let addresses = lookup(host), !addresses.isEmpty else { return false }
        return addresses.allSatisfy(PrivateNetworkHostPolicy.isPublicIPLiteral)
    }

    static func systemNumericAddresses(for host: String) -> [String]? {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM

        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let result else {
            return nil
        }
        defer { freeaddrinfo(result) }

        var addresses: [String] = []
        var current: UnsafeMutablePointer<addrinfo>? = result
        while let info = current {
            guard let address = numericHostString(from: info.pointee) else { return nil }
            addresses.append(address)
            current = info.pointee.ai_next
        }
        return addresses
    }

    private static func numericHostString(from info: addrinfo) -> String? {
        guard let address = info.ai_addr else { return nil }
        var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let result = getnameinfo(
            address,
            info.ai_addrlen,
            &hostBuffer,
            socklen_t(hostBuffer.count),
            nil,
            0,
            NI_NUMERICHOST
        )
        guard result == 0 else { return nil }
        let endIndex = hostBuffer.firstIndex(of: 0) ?? hostBuffer.endIndex
        let bytes = hostBuffer[..<endIndex].map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }
}
