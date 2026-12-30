import Foundation
import Synchronization
import Testing
@testable import VPStudio

@Suite("Opt-in Bonjour source suggestions")
struct SourceBonjourTests {
    @Test func onlyTheFourDeclaredTypesAndOnlyTheSelectedServiceResolves() async throws {
        let requested = Mutex([String]())
        let resolved = Mutex([SourceBonjour.Announcement]())
        let selected = SourceBonjour.Announcement(name: "Desk", service: .secureWebDAV, interface: 7)
        let finder = SourceBonjour { services in
            requested.withLock { $0 = services.map(\.rawValue) }
            return [selected, selected, .init(name: "Archive", service: .nfs, interface: 1),
                    .init(name: "Invalid\nName", service: .ftp, interface: 1)]
        } resolve: { entry in
            resolved.withLock { $0.append(entry) }
            return .init(host: "Media.Local.", port: 8043)
        }
        #expect(requested.withLock { $0.isEmpty })
        let suggestions = try await finder.suggestions()
        #expect(requested.withLock { $0 } == ["_webdav._tcp", "_webdavs._tcp", "_ftp._tcp", "_nfs._tcp"])
        #expect(suggestions.map(\.name) == ["Archive", "Desk"])
        #expect(resolved.withLock { $0.isEmpty })
        let choice = try await finder.choose(selected)
        #expect(choice.kind == .webDAV && choice.address == "https://media.local:8043/")
        #expect(resolved.withLock { $0 } == [selected])
    }

    @Test func prefillPreservesServicePortExceptForNFSMountService() async throws {
        let fixtures: [(SourceBonjour.Service, UInt16, MediaSource.Kind, String)] = [
            (.webDAV, 8080, .webDAV, "http://media.local:8080/"),
            (.secureWebDAV, 443, .webDAV, "https://media.local:443/"),
            (.ftp, 2100, .ftp, "ftp://media.local:2100/"),
            (.nfs, 2049, .nfs, "nfs://media.local/")
        ]
        for (service, port, kind, address) in fixtures {
            let finder = SourceBonjour(browse: { _ in [] }, resolve: { _ in .init(host: "media.local", port: port) })
            let choice = try await finder.choose(.init(name: "A display name", service: service, interface: 0))
            #expect(choice.kind == kind && choice.address == address)
        }
    }

    @Test func twoServersOfOneNameStayApartByInterface() async throws {
        let wifi = SourceBonjour.Announcement(name: "Shelf", service: .ftp, interface: 4)
        let wired = SourceBonjour.Announcement(name: "Shelf", service: .ftp, interface: 7)
        let resolved = Mutex([SourceBonjour.Announcement]())
        let finder = SourceBonjour { _ in [wired, wifi, wifi] } resolve: { entry in
            resolved.withLock { $0.append(entry) }
            return .init(host: "shelf.local.", port: entry == wired ? 2101 : 2102)
        }
        #expect(try await finder.suggestions() == [wifi, wired])
        #expect(try await finder.choose(wired).address == "ftp://shelf.local:2101/")
        #expect(resolved.withLock { $0 } == [wired])
    }

    @Test func rejectsOffLANAndMalformedTargets() async throws {
        let entry = SourceBonjour.Announcement(name: "Video", service: .ftp, interface: 2)
        for host in ["example.invalid.", "other.local/path", "a..local", " .local", "bad:2100.local"] {
            let finder = SourceBonjour(browse: { _ in [] }, resolve: { _ in .init(host: host, port: 2100) })
            await #expect(throws: SourceIssue.address) { try await finder.choose(entry) }
        }
        let invalid = SourceBonjour(browse: { _ in [] }, resolve: { _ in .init(host: "media.local", port: 0) })
        await #expect(throws: SourceIssue.address) { try await invalid.choose(entry) }
    }

    @Test func capsAnnouncementsAndPropagatesCancellation() async throws {
        let finder = SourceBonjour { _ in
            (1...130).map { .init(name: "Shelf \($0)", service: .ftp, interface: 0) }
        } resolve: { _ in throw CancellationError() }
        let entries = try await finder.suggestions()
        #expect(entries.count == 64)
        let entry = try #require(entries.first)
        await #expect(throws: CancellationError.self) { try await finder.choose(entry) }
    }
}
