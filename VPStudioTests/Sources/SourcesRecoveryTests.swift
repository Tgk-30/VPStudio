#if os(visionOS)
import Foundation
import Network
import SwiftUI
import Synchronization
import Testing
@testable import VPStudio

/// Sources on a slow or failing server, through the page itself and a real connection within this Mac.
@Suite("Sources after a cancel or a failure", .serialized)
@MainActor
struct SourcesRecoveryTests {
    /// A WebDAV folder with one film. It answers when told to, and counts what it was asked for.
    private final class Folder: Sendable {
        struct State {
            var isSlow = false
            var listings = 0
            var films = 0
        }
        let state: Mutex<State>
        let port: UInt16
        private let listener: NWListener

        init() async throws {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            listener = try NWListener(using: parameters)
            let (ports, ready) = AsyncStream<UInt16>.makeStream()
            listener.stateUpdateHandler = { [weak listener] state in
                switch state {
                case .ready: ready.yield(listener?.port?.rawValue ?? 0)
                case .failed, .cancelled: ready.finish()
                default: break
                }
            }
            let (connections, accept) = AsyncStream<NWConnection>.makeStream()
            listener.newConnectionHandler = { accept.yield($0) }
            listener.start(queue: .global())
            var iterator = ports.makeAsyncIterator()
            port = try #require(await iterator.next())
            state = Mutex(State())
            Task.detached { [weak self] in
                for await connection in connections {
                    guard let self else { return connection.cancel() }
                    connection.start(queue: .global())
                    Task { await self.answer(connection) }
                }
            }
        }

        func close() { listener.cancel() }

        private func answer(_ connection: NWConnection) async {
            var request = Data()
            while request.range(of: Data("\r\n\r\n".utf8)) == nil {
                let part: Data? = await withCheckedContinuation { done in
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in done.resume(returning: data) }
                }
                guard let part, !part.isEmpty else { return connection.cancel() }
                request.append(part)
            }
            let head = String(decoding: request, as: UTF8.self)
            let reply: String
            if head.hasPrefix("PROPFIND") {
                state.withLock { $0.listings += 1 }
                while state.withLock({ $0.isSlow }) { try? await Task.sleep(for: .milliseconds(20)) }
                let rows = [("/", "<d:collection/>"), ("/Harbor.mp4", "")].map { path, type in
                    "<d:response><d:href>\(path)</d:href><d:propstat><d:prop><d:resourcetype>\(type)</d:resourcetype>"
                        + "<d:getcontentlength>64</d:getcontentlength></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>"
                }.joined()
                let body = "<d:multistatus xmlns:d=\"DAV:\">\(rows)</d:multistatus>"
                reply = "HTTP/1.1 207 Multi-Status\r\nContent-Type: application/xml\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            } else if head.contains("/Harbor.mp4 ") {
                state.withLock { $0.films += 1 }
                // No ETag: the app rightly refuses such a film, as it can't tell whether it changes while playing.
                reply = "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 0-0/64\r\nContent-Length: 1\r\nConnection: close\r\n\r\nx"
            } else {
                reply = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            }
            await withCheckedContinuation { done in
                connection.send(content: Data(reply.utf8), contentContext: .finalMessage, isComplete: true,
                                completion: .contentProcessed { _ in done.resume() })
            }
            connection.cancel()
        }
    }

    @MainActor private final class Page {
        let folder: Folder
        let app: AppState
        let live: SwiftUIViewDiagnosticHost.LiveHost

        init() async throws {
            folder = try await Folder()
            app = IsolatedAppState.make()
            let store = MediaSourceStore(database: app.database, secrets: app.secretStore,
                                         gate: app.dataMutationGate, generation: app.dataMutationGeneration)
            try await store.add(MediaSource(id: UUID().uuidString, kind: .webDAV, name: "Shelf",
                address: "http://127.0.0.1:\(folder.port)/", bookmark: nil, requiresAccount: false))
            live = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { MediaSourcesView() }.environment(app),
                                                      width: 1_100, height: 1_000)
        }
        func close() { live.close(); folder.close() }
        func says(_ words: String) -> Bool { live.accessibleText().contains { $0.contains(words) } }
        func waits(for words: String, _ location: SourceLocation = #_sourceLocation) async throws {
            try #require(await SwiftUIViewDiagnosticHost.waitUntil { self.says(words) }, "\(live.accessibleText())", sourceLocation: location)
        }
        func press(_ label: String, _ location: SourceLocation = #_sourceLocation) throws {
            try #require(live.activate(label), "\(label): \(live.accessibleText())", sourceLocation: location)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingARefreshKeepsTheFolder() async throws {
        let page = try await Page()
        defer { page.close() }
        try await page.waits(for: "Shelf")
        try page.press("Shelf")
        try await page.waits(for: "Harbor.mp4")
        page.folder.state.withLock { $0.isSlow = true }
        try page.press("Refresh")
        try await page.waits(for: "Cancel")
        #expect(page.says("Harbor.mp4"), "the rows went away for a refresh")
        try page.press("Cancel")
        _ = await SwiftUIViewDiagnosticHost.waitUntil { !page.says("Cancel") }
        #expect(page.says("Harbor.mp4") && !page.says("cancelled"), "\(page.live.accessibleText())")
        page.folder.state.withLock { $0.isSlow = false }
        try await Task.sleep(for: .milliseconds(300))
        #expect(page.says("Harbor.mp4"), "the late reply took the rows away")
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingTheFirstLoadSaysSoAndCanBeRetried() async throws {
        let page = try await Page()
        defer { page.close() }
        try await page.waits(for: "Shelf")
        page.folder.state.withLock { $0.isSlow = true }
        try page.press("Shelf")
        try await page.waits(for: "Cancel")
        try page.press("Cancel")
        try await page.waits(for: "Loading was cancelled.")
        page.folder.state.withLock { $0.isSlow = false }
        try page.press("Retry")
        try await page.waits(for: "Harbor.mp4")
        #expect(!page.says("cancelled"))
    }

    @Test(.timeLimit(.minutes(1)))
    func retryOpensTheFilmAgainAndNotOnlyItsFolder() async throws {
        let page = try await Page()
        defer { page.close() }
        try await page.waits(for: "Shelf")
        try page.press("Shelf")
        try await page.waits(for: "Harbor.mp4")
        try page.press("Harbor.mp4")
        try await page.waits(for: "Retry")
        let before = page.folder.state.withLock { $0.films }
        #expect(before > 0 && page.app.activePlayerSession == nil)
        try page.press("Retry")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { page.folder.state.withLock { $0.films } > before && page.says("Retry") },
                "Retry did not ask for the film: \(page.live.accessibleText())")
        #expect(page.says("Harbor.mp4") && page.app.activePlayerSession == nil)
        // Any other step takes the film out of Retry's hands.
        let films = page.folder.state.withLock { $0.films }
        try page.press("Refresh")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { !page.says("Retry") && !page.says("Cancel") })
        #expect(page.folder.state.withLock { $0.films } == films)
    }
}
#endif
