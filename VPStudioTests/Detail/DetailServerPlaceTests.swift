import SwiftUI
import Testing
@testable import VPStudio

/// U63 step 2: the place the server holds, as words on the title page's YAWF Stream button.
@MainActor
@Suite("Server place on the title page", .serialized, .timeLimit(.minutes(2)))
struct DetailServerPlaceTests {
    private actor Gate {
        private var held: CheckedContinuation<Void, Never>?
        private(set) var isHeld = false
        private var open = false
        func hold() async {
            isHeld = true
            if !open { await withCheckedContinuation { held = $0 } }
        }
        func release() { open = true; held?.resume(); held = nil }
    }

    /// A server that does not answer, and notes that its request was stopped.
    private actor SilentServer {
        private(set) var isAsked = false
        private(set) var isStopped = false
        func read() async throws -> YAWFDetailResumeRead? {
            isAsked = true
            do { try await Task.sleep(for: .seconds(30)) } catch {
                isStopped = true
                throw error
            }
            return nil
        }
    }

    private typealias Question = DetailServerPlace.Question

    private func makeQuestion(title: String = WatchlistFixture.resumeSeries.id, settings: UUID = UUID(), visit: UUID = UUID()) -> Question {
        .init(titleID: title, settingsID: settings, visit: visit)
    }

    /// A server that holds S4:E7, and a client. `signedIn`: something else on the page has already used the session.
    private func server(signedIn: Bool = true, database: DatabaseManager? = nil) async throws -> (WatchlistFixture, YAWFStreamClient) {
        let fixture = WatchlistFixture()
        fixture.setHistory([WatchlistFixture.checkpoint("tt8088888", episode: "88-s4e7", seconds: 216, minute: 22)])
        let client = try await fixture.client(using: database)
        if signedIn { _ = try await client.serverTitleResume(WatchlistFixture.resumeSeries) }
        return (fixture, client)
    }

    private func saved() async throws -> YAWFDetailResumeRead {
        let (_, client) = try await server(signedIn: false)
        return try await client.serverTitleResume(WatchlistFixture.resumeSeries)
    }

    private func waitUntilHeld(_ gate: Gate) async -> Bool {
        for _ in 0..<300 {
            if await gate.isHeld { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    /// Within a second.
    private func soon(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<100 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    @Test func thePlaceOnTheServerIsNamedAndAskedForOnce() async throws {
        let (fixture, client) = try await server()
        let place = DetailServerPlace(), question = makeQuestion()
        let before = fixture.readPaths.count
        await place.ask(question, settling: .zero) { try await DetailServerPlace.read(WatchlistFixture.resumeSeries, over: client.sessionInUse()) }
        #expect(place.place(for: question)?.words(.english) == "Resume on YAWF · S4:E7")
        let after = fixture.readPaths.count
        #expect(after > before)
        // The page is drawn again, or comes back from a page above it.
        await place.ask(question, settling: .zero) { try await DetailServerPlace.read(WatchlistFixture.resumeSeries, over: client.sessionInUse()) }
        #expect(fixture.readPaths.count == after, "asked twice in one visit")
        #expect(place.place(for: question) != nil)
        #expect(fixture.writes.isEmpty)
    }

    @Test func withoutASessionInUseNothingIsSent() async throws {
        let (fixture, client) = try await server(signedIn: false)
        let access = await client.sessionInUse()
        #expect(access == nil)
        let place = DetailServerPlace(), question = makeQuestion()
        await place.ask(question, settling: .zero) { try await DetailServerPlace.read(WatchlistFixture.resumeSeries, over: client.sessionInUse()) }
        #expect(place.place(for: question) == nil)
        #expect(fixture.readPaths.isEmpty && fixture.writes.isEmpty, "\(fixture.readPaths)")
    }

    /// Another connection is saved in Settings between the check and the read: the label must not open it.
    @Test func aConnectionSavedInBetweenIsNotSignedInTo() async throws {
        let database = try DatabaseManager(inMemoryNamed: "server-place-\(UUID().uuidString)")
        let (fixture, client) = try await server(database: database)
        let access = try #require(await client.sessionInUse())
        let before = fixture.readPaths.count
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        try await settings.setString(key: SettingsKeys.yawfStreamBaseURL, value: "https://watchlist.example.test/other")
        await #expect(throws: YAWFCatalogError.connectionChanged) {
            try await DetailServerPlace.read(WatchlistFixture.resumeSeries, over: access)
        }
        #expect(fixture.readPaths.count == before && fixture.writes.isEmpty, "\(fixture.readPaths.dropFirst(before))")
        let now = await client.sessionInUse()
        #expect(now == nil, "the new connection has no session yet")
    }

    /// A profile switch gives the page a new settings ID, Guest Mode and a film a new visit. The held answer is for the old one.
    @Test(arguments: ["profile", "guest", "title"])
    func anAnswerForTheViewerBeforeIsNotShown(change: String) async throws {
        let reply = try await saved()
        let settings = UUID(), visit = UUID(), gate = Gate()
        let old = makeQuestion(settings: settings, visit: visit)
        let current = switch change {
        case "profile": makeQuestion(visit: visit)
        case "guest": makeQuestion(settings: settings)
        default: makeQuestion(title: "series-tmdb-89", settings: settings, visit: visit)
        }
        let place = DetailServerPlace()
        // Not cancelled, as if the reply came in just before the page's own task ends.
        let asking = Task { await place.ask(old, settling: .zero) { await gate.hold(); return reply } }
        try #require(await waitUntilHeld(gate))
        #expect(place.place(for: current) == nil)
        await gate.release()
        await asking.value
        #expect(place.place(for: old) != nil, "the held reply was read, so the next line means something")
        #expect(place.place(for: current) == nil)
        #expect(place.place(for: nil) == nil, "a film is opening, or the page has no server actions")
    }

    @Test func aReplyPastTheLimitLeavesTheButtonPlain() async throws {
        let reply = try await saved()
        let place = DetailServerPlace(), question = makeQuestion(), gate = Gate()
        #expect(DetailServerPlace.limit == .seconds(8))
        // This read does not stop when it is cancelled: the worst case.
        let asking = Task { await place.ask(question, settling: .zero, limit: .milliseconds(200)) { await gate.hold(); return reply } }
        try #require(await waitUntilHeld(gate))
        try await Task.sleep(for: .milliseconds(400))
        #expect(place.place(for: question) == nil)
        await gate.release()
        await asking.value
        #expect(place.place(for: question) == nil)
        // The request itself is stopped as well.
        let server = SilentServer()
        let waiting = Task { await place.ask(makeQuestion(), settling: .zero, limit: .milliseconds(50)) { try await server.read() } }
        defer { waiting.cancel() }
        #expect(await soon { await server.isStopped }, "the request runs on past the limit")
    }

    @Test func leavingOrPlayCancelsTheQuestion() async throws {
        let reply = try await saved()
        let place = DetailServerPlace(), question = makeQuestion(), gate = Gate()
        let asking = Task { await place.ask(question, settling: .zero) { await gate.hold(); return reply } }
        try #require(await waitUntilHeld(gate))
        asking.cancel()
        await gate.release()
        await asking.value
        #expect(place.place(for: question) == nil)
        // The player was cancelled, or the viewer came back: the question was never answered.
        await place.ask(question, settling: .zero) { reply }
        #expect(place.place(for: question) != nil)
        // The request itself is stopped as well.
        let server = SilentServer()
        let waiting = Task { await place.ask(makeQuestion(), settling: .zero) { try await server.read() } }
        try #require(await soon { await server.isAsked })
        waiting.cancel()
        #expect(await soon { await server.isStopped }, "the request runs on beside the film")
        // A viewer who only passes through the title page asks nothing.
        let passedBy = SilentServer()
        let passing = Task { await place.ask(makeQuestion(), settling: .seconds(30)) { try await passedBy.read() } }
        try await Task.sleep(for: .milliseconds(100))
        passing.cancel()
        await passing.value
        let asked = await passedBy.isAsked
        #expect(!asked, "asked before the page had settled")
    }

    @Test func onlyAPlaceGivesWords() async throws {
        let replies: [YAWFDetailResumeRead?] = [YAWFDetailResumeRead.hidden, YAWFDetailResumeRead.restricted, YAWFDetailResumeRead.none,
                                                YAWFDetailResumeRead.watchedMovie, nil]
        for reply in replies {
            let place = DetailServerPlace(), question = makeQuestion()
            await place.ask(question, settling: .zero) { reply }
            #expect(place.place(for: question) == nil, "\(String(describing: reply))")
        }
        #expect(DetailServerPlace.Place.film.words(.english) == "Resume on YAWF")
        let episode = try #require(EpisodePlaybackCoordinate(season: 17, episode: 4))
        for language in [NavigationLanguage.portuguese, .french, .spanish, .german, .italian, .arabic] {
            let words = DetailServerPlace.Place.episode(episode).words(language)
            #expect(words.hasSuffix(" · S17:E4") && !words.hasPrefix("Resume"), "\(words)")
        }
    }

    /// With the words the button is still drawn 44 points high, as its neighbours are, and ends at the page's margin. The
    /// picture's own size does not say so: it is the target around the drawing, 60 points high for a taller face too.
    @Test func theWordsStandOnTheBarsOwnFace() throws {
        func face(_ view: some View) throws -> (size: CGSize, rows: ClosedRange<Int>, columns: ClosedRange<Int>) {
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            let image = try #require(renderer.cgImage), width = image.width, height = image.height
            let pixels = [UInt8](try TestBitmap.rgba(image))
            // The face is a tenth of white: 25 of 255. Half of that counts as drawn.
            let drawn = pixels.indices.filter { $0 % 4 == 3 && pixels[$0] > 12 }.map { $0 / 4 }
            let rows = drawn.map { $0 / width }, columns = drawn.map { $0 % width }
            let top = try #require(rows.min(), "nothing is drawn"), bottom = try #require(rows.max())
            let left = try #require(columns.min()), right = try #require(columns.max())
            return (CGSize(width: width, height: height), top...bottom, left...right)
        }
        let plain = try face(DetailPlainBarGlyph(systemImage: "person.crop.circle", corners: .standard, side: .trailing))
        let named = try face(DetailServerPlaceLabel(words: "Resume on YAWF · S17:E4", corners: .standard))
        print("U63_FACE plain=\(plain) named=\(named)")
        #expect(plain.rows.count == Int(VPBarButtonFace.drawn), "the plain face: \(plain)")
        #expect(named.rows == plain.rows, "the face with words is not as high as its neighbours: \(named), plain \(plain)")
        #expect(named.size.height == plain.size.height)
        #expect(named.columns.upperBound >= Int(named.size.width) - 2, "the face does not end at the margin: \(named)")
        #expect(named.size.width > plain.size.width * 2 && named.size.width < 340, "\(named)")
    }

    private actor Replies {
        private var left: [YAWFDetailResumeRead?]
        private(set) var asked = 0
        init(_ replies: [YAWFDetailResumeRead?]) { left = replies }
        func next() -> YAWFDetailResumeRead? { asked += 1; return left.isEmpty ? nil : left.removeFirst() }
    }

    private func page(_ read: (@Sendable (MediaPreview) async throws -> YAWFDetailResumeRead?)?) async throws
        -> (SwiftUIViewDiagnosticHost.LiveHost, AppState, DetailViewModel) {
        let database = try DatabaseManager(inMemoryNamed: "server-place-\(UUID().uuidString)")
        try await database.migrate()
        let state = IsolatedAppState.make(database: database)
        try await state.settingsManager.setString(key: SettingsKeys.omdbApiKey, value: "qa-fixture-not-a-key")
        try await state.settingsManager.setBool(key: SettingsKeys.yawfStreamEnabled, value: true)
        let metadata = StubMetadataProvider()
        await metadata.setDetailResult(MediaItem(id: "tt4512777", type: .movie, title: "Place Fixture", tmdbId: 4244))
        let viewModel = DetailViewModel(appState: state, metadataProviderFactory: { _ in metadata },
                                        indexerManager: StubIndexerManager(), debridManager: StubDebridManager(),
                                        downloadManager: StubDownloadManager())
        var detail = DetailView(preview: MediaPreview(id: "tt4512777", type: .movie, title: "Place Fixture", tmdbId: 4244),
                                initialAction: .none, initialViewModel: viewModel)
        detail.readServerPlace = read
        let mounted = detail
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { mounted }.environment(state), width: 1_200, height: 1_600)
        let shown = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) {
            host.accessibleText().contains { $0.hasPrefix("YAWF Stream") }
        }
        #expect(shown, "\(host.accessibleText())")
        return (host, state, viewModel)
    }

    private func names(_ host: SwiftUIViewDiagnosticHost.LiveHost) -> Bool {
        host.accessibleText().contains { $0.contains("YAWF Stream, Resume on YAWF · S4:E7") }
    }

    /// The page on its own client, which holds no session: the plain button.
    @Test func thePageKeepsItsPlainButtonWithoutASession() async throws {
        let (host, _, viewModel) = try await page(nil)
        defer { host.close(); viewModel.cancelInFlightWork() }
        try await Task.sleep(for: DetailServerPlace.settling + .milliseconds(500))
        #expect(!host.accessibleText().contains { $0.contains("Resume on YAWF") }, "\(host.accessibleText())")
    }

    /// The page asks once, names the place, and lets it go when Guest Mode comes on.
    @Test func thePageNamesThePlaceUntilGuestModeComesOn() async throws {
        let replies = Replies([try await saved(), .hidden]), gate = Gate()
        let (host, state, viewModel) = try await page { _ in
            await gate.hold()
            return await replies.next()
        }
        defer { host.close(); viewModel.cancelInFlightWork() }
        func share() -> CGRect? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first { $0.accessibilityLabel == "Share title" }?.accessibilityFrame
        }
        try #require(await waitUntilHeld(gate))
        try await Task.sleep(for: .milliseconds(500))
        let before = try #require(share(), "\(host.accessibleText())")
        #expect(!names(host))
        await gate.release()
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { names(host) }, "\(host.accessibleText())")
        #expect(await replies.asked == 1)
        // The button grows into the empty side of the bar; nothing moves under the viewer's gaze.
        try await Task.sleep(for: .milliseconds(500))
        let after = try #require(share())
        print("SERVER_PLACE_SHARE before=\(before) after=\(after)")
        #expect(abs(after.minX - before.minX) <= 1, "Share moved from \(before) to \(after)")
        try await state.settingsManager.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        let plain = await SwiftUIViewDiagnosticHost.waitUntil { !names(host) }
        #expect(plain, "\(host.accessibleText())")
        #expect(host.accessibleText().contains { $0.hasPrefix("YAWF Stream") })
        try await Task.sleep(for: DetailServerPlace.settling + .milliseconds(500))
        #expect(!names(host))
    }
}
