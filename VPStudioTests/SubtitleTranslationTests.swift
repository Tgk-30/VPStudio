import Foundation
import Testing
#if os(visionOS)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

private typealias TranslationCue = SubtitleParser.SubtitleCue
private func translationCue(_ text: String = "Hello", id: Int = 7, start: Double = 1.25, end: Double = 5.75) -> TranslationCue {
    .init(id: id, startTime: start, endTime: end, text: text)
}
private func translationReply(_ lines: [SubtitleTranslationPolicy.Line]) throws -> String {
    struct Reply: Encodable { let lines: [SubtitleTranslationPolicy.Line] }
    return String(decoding: try JSONEncoder().encode(Reply(lines: lines)), as: UTF8.self)
}

@Suite struct SubtitleTranslationTests {
    @Test func ordinalIDsPreserveDuplicateAuthoredCueIDsAndWhitespace() async throws {
        let source = [translationCue("One", id: 9), translationCue(" \n", id: 9), translationCue("Two", id: 9, start: 2, end: 7)]
        let result = try await SubtitleTranslationService.translate(source, language: .french) { batch, _ in
            #expect(batch.lines.map(\.id) == [0, 2])
            return try translationReply(batch.lines.reversed().map { .init(id: $0.id, text: "French \($0.text)") })
        }
        #expect(result.map(\.text) == ["French One", " \n", "French Two"])
        #expect(result.map(\.id) == [9, 9, 9])
        #expect(result.map(\.startTime) == source.map(\.startTime))
        #expect(result.map(\.endTime) == source.map(\.endTime))
    }

    @Test(arguments: [0, 1, 24, 25, 49, 5_000])
    func cueCountAndBatchBoundaries(_ count: Int) throws {
        let cues = (0..<count).map { translationCue("Line \($0)", id: $0) }
        if count == 0 { #expect(throws: SubtitleTranslationError.noText) { try SubtitleTranslationPolicy.batches(for: cues, language: .french) }; return }
        let batches = try SubtitleTranslationPolicy.batches(for: cues, language: .french)
        #expect(batches.flatMap(\.lines).map(\.id) == Array(0..<count))
        #expect(batches.allSatisfy { $0.lines.count <= 24 })
        for batch in batches { #expect(try SubtitleTranslationPolicy.payload(batch, language: .french).utf8.count <= 12 * 1_024) }
    }

    @Test func escapedUnicodeBatchBudgetIsEncodedNotCharacterCount() throws {
        let source = (0..<8).map { translationCue(String(repeating: "\n\"😀", count: 400), id: $0) }
        let batches = try SubtitleTranslationPolicy.batches(for: source, language: .japanese)
        #expect(batches.count > 1)
        #expect(batches.flatMap(\.lines).count == source.count)
        for batch in batches { #expect(try SubtitleTranslationPolicy.payload(batch, language: .japanese).utf8.count <= 12 * 1_024) }
    }

    @Test(arguments: [Double.nan, .infinity, -.infinity, -1])
    func invalidTimingIsRejected(_ time: Double) {
        #expect(throws: SubtitleTranslationError.invalidSource) { try SubtitleTranslationPolicy.validateSource([translationCue(start: time)]) }
        #expect(throws: SubtitleTranslationError.invalidSource) { try SubtitleTranslationPolicy.validateSource([translationCue(end: time)]) }
    }

    @Test func sourceLimitsNeverTruncate() {
        #expect(throws: SubtitleTranslationError.tooLarge) { try SubtitleTranslationPolicy.validateSource(Array(repeating: translationCue(), count: 5_001)) }
        #expect(throws: SubtitleTranslationError.tooLarge) { try SubtitleTranslationPolicy.validateSource([translationCue(String(repeating: "😀", count: 1_001))]) }
        #expect(throws: SubtitleTranslationError.tooLarge) { try SubtitleTranslationPolicy.validateSource(Array(repeating: translationCue(String(repeating: "x", count: 2_000)), count: 263)) }
        #expect(throws: SubtitleTranslationError.invalidSource) { try SubtitleTranslationPolicy.validateSource([translationCue("a\0b")]) }
        #expect(throws: SubtitleTranslationError.noText) { try SubtitleTranslationPolicy.validateSource([translationCue(" \n")]) }
        #expect(throws: SubtitleTranslationError.invalidSource) { try SubtitleTranslationPolicy.validateSource([translationCue(start: 2, end: 1)]) }
    }

    @Test(arguments: [#"{}"#, #"{"lines":[]}"#, #"{"lines":[{"id":1,"text":"French"}]}"#,
        #"{"lines":[{"id":0,"text":""}]}"#, #"{"lines":[{"id":0,"text":"  "}]}"#,
        #"{"lines":[{"id":0,"text":"A"},{"id":0,"text":"B"}]}"#, #"{"lines":[{"id":0.5,"text":"A"}]}"#,
        #"{"lines":[{"id":0,"text":"A\u0000B"}]}"#, "Not JSON", "Commentary\n{\"lines\":[{\"id\":0,\"text\":\"Oui\"}]}"])
    func invalidRepliesFailWholeBatch(_ reply: String) {
        #expect(throws: SubtitleTranslationError.invalidReply) {
            try SubtitleTranslationPolicy.translatedLines(from: reply, for: .init(lines: [.init(id: 0, text: "Hello")]))
        }
    }

    @Test func acceptsSingleJSONFenceButRejectsExcessiveOutput() throws {
        let batch = SubtitleTranslationPolicy.Batch(lines: [.init(id: 0, text: "Hello")])
        #expect(try SubtitleTranslationPolicy.translatedLines(from: "```json\n{\"lines\":[{\"id\":0,\"text\":\"Bonjour\"}]}\n```", for: batch)[0] == "Bonjour")
        #expect(throws: SubtitleTranslationError.invalidReply) { try SubtitleTranslationPolicy.translatedLines(from: String(repeating: "x", count: 2 * 1_024 * 1_024 + 1), for: batch) }
        #expect(throws: SubtitleTranslationError.invalidReply) { try SubtitleTranslationPolicy.translatedLines(from: translationReply([.init(id: 0, text: String(repeating: "x", count: 4_001))]), for: batch) }
    }

    @Test func laterFailureDoesNotReturnPartlyTranslatedTrack() async {
        let source = (0..<25).map { translationCue(id: $0) }
        await #expect(throws: SubtitleTranslationError.invalidReply) {
            try await SubtitleTranslationService.translate(source, language: .french) { batch, _ in
                if batch.lines.first?.id == 24 { return "invalid" }
                return try translationReply(batch.lines.map { .init(id: $0.id, text: "Bonjour") })
            }
        }
        #expect(source.allSatisfy { $0.text == "Hello" })
    }

    @Test func serverWireContractPreservesTimingAndRejectsRetiming() throws {
        let source = [translationCue()]
        let body = try JSONSerialization.jsonObject(with: SubtitleTranslationPolicy.serverBody(source, language: .french)) as! [String: Any]
        #expect(body["targetLanguage"] as? String == "fr")
        let original = try #require((body["cues"] as? [[String: Any]])?.first)
        #expect(original["start"] as? Double == 1.25)
        let good = Data(#"{"cues":[{"start":1.25,"end":5.75,"text":"Bonjour"}],"providerKind":"ollama"}"#.utf8)
        let translated = try SubtitleTranslationPolicy.serverResult(good, source: source)
        #expect(translated.first?.id == 7)
        #expect(translated.first?.text == "Bonjour")
        let bad = Data(#"{"cues":[{"start":1.26,"end":5.75,"text":"Bonjour"}],"providerKind":"ollama"}"#.utf8)
        #expect(throws: SubtitleTranslationError.invalidReply) { try SubtitleTranslationPolicy.serverResult(bad, source: source) }
    }
}

private actor TranslationTestProvider: AIProvider {
    nonisolated let providerKind = AIProviderKind.openAI
    let waits: Bool
    let invalid: Bool
    var requests: [(String, String)] = []
    var continuation: CheckedContinuation<Void, Never>?
    init(waits: Bool = false, invalid: Bool = false) { self.waits = waits; self.invalid = invalid }
    func release() { continuation?.resume(); continuation = nil }
    func complete(system: String, userMessage: String) async throws -> AIProviderResponse {
        requests.append((system, userMessage))
        if waits { await withCheckedContinuation { continuation = $0 } }
        struct Input: Decodable { let lines: [SubtitleTranslationPolicy.Line] }
        let input = try JSONDecoder().decode(Input.self, from: Data(userMessage.utf8))
        return .init(provider: .openAI, content: invalid ? "bad" : try translationReply(input.lines.map { .init(id: $0.id, text: "Bonjour") }),
            model: "fixture-only", inputTokens: 10, outputTokens: 8)
    }
}

private func translationDatabase() async throws -> DatabaseManager {
    let db = try DatabaseManager(inMemoryNamed: "subtitle-translation-\(UUID().uuidString)")
    try await db.migrate()
    return db
}

@Suite struct SubtitleTranslationAITests {
    @Test func dedicatedRequestSendsOnlyNeutralPromptAndTextAndRecordsType() async throws {
        let db = try await translationDatabase()
        try await db.setSetting(key: SettingsKeys.recentSearches, value: "[\"PRIVATE_CONTEXT_SENTINEL\"]")
        let manager = AIAssistantManager(database: db)
        let provider = TranslationTestProvider()
        #expect(await manager.registerProvider(kind: .openAI, provider: provider))
        let choice = try #require(try await manager.subtitleTranslationChoices().first)
        let batch = SubtitleTranslationPolicy.Batch(lines: [.init(id: 0, text: "Hello")])
        _ = try await manager.translateSubtitleBatch(batch, language: .french, using: choice)
        let request = try #require(await provider.requests.first)
        #expect(request.0 == SubtitleTranslationPolicy.systemPrompt)
        let actualJSON = try JSONSerialization.jsonObject(with: Data(request.1.utf8)) as! NSDictionary
        let expectedJSON = try JSONSerialization.jsonObject(with: Data(SubtitleTranslationPolicy.payload(batch, language: .french).utf8)) as! NSDictionary
        #expect(actualJSON == expectedJSON)
        #expect(!request.0.contains("PRIVATE_CONTEXT_SENTINEL") && !request.1.contains("PRIVATE_CONTEXT_SENTINEL"))
        let usage = try await db.fetchAIUsageRecords()
        #expect(usage.count == 1)
        #expect(usage.first?.requestTypeKind == .subtitleTranslation)
    }

    @Test func staleExplicitDestinationNeverFallsBack() async throws {
        let manager = AIAssistantManager(database: try await translationDatabase())
        let provider = TranslationTestProvider()
        #expect(await manager.registerProvider(kind: .openAI, provider: provider))
        let choice = try #require(try await manager.subtitleTranslationChoices().first)
        await manager.clearProviders()
        await #expect(throws: SubtitleTranslationError.destinationChanged) {
            try await manager.translateSubtitleBatch(.init(lines: [.init(id: 0, text: "Hi")]), language: .french, using: choice)
        }
        #expect(await provider.requests.isEmpty)
    }

    @Test func changedConfigurationDiscardsInflightReplyAndUsage() async throws {
        let db = try await translationDatabase()
        let manager = AIAssistantManager(database: db)
        let provider = TranslationTestProvider(waits: true)
        #expect(await manager.registerProvider(kind: .openAI, provider: provider))
        let choice = try #require(try await manager.subtitleTranslationChoices().first)
        let task = Task { try await manager.translateSubtitleBatch(.init(lines: [.init(id: 0, text: "Hi")]), language: .french, using: choice) }
        for _ in 0..<100 { if await !provider.requests.isEmpty { break }; try await Task.sleep(for: .milliseconds(10)) }
        #expect(await provider.requests.count == 1)
        await manager.clearProviders()
        await provider.release()
        await #expect(throws: SubtitleTranslationError.destinationChanged) { try await task.value }
        #expect(try await db.fetchAIUsageRecords().isEmpty)
    }
}

@MainActor @Observable private final class TranslationPage {
    var isShown = true
    @ObservationIgnored var phases: [PlayerSubtitleTranslationModel.Phase] = []
}

private struct TranslationPageHost: View {
    let page: TranslationPage
    let translation: PlayerSubtitleTranslationView
    var body: some View { if page.isShown { NavigationStack { translation } } else { Text("Left") } }
}

@Suite @MainActor struct SubtitleTranslationLifecycleTests {
    private func fixture() throws -> (VPPlayerEngine, URL) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("translation-\(UUID().uuidString).srt")
        try "1\n00:00:00,000 --> 00:02:00,000\nHello\n".write(to: url, atomically: true, encoding: .utf8)
        let engine = VPPlayerEngine()
        engine.loadExternalSubtitles([Subtitle(id: "1", language: "en", fileName: "Original.srt", url: url.absoluteString, format: .srt)])
        engine.selectSubtitleTrack(0)
        engine.currentTime = 42.5
        engine.isPlaying = false
        engine.playbackRate = 1.5
        return (engine, url)
    }

    @Test func loadedCaptionSelectionsRetainSessionTracksUntilCleanup() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        for name in ["selectAVSubtitle", "selectKSSubtitle", "selectSubtitlesOff"] {
            let start = try #require(source.range(of: "    private func \(name)("))
            let tail = source[start.upperBound...]
            let end = try #require(tail.range(of: "\n    private func "))
            let body = String(tail[..<end.lowerBound])
            #expect(!body.contains("engine.loadExternalSubtitles([])"))
            #expect(!body.contains("clearTransientSubtitleState("))
        }
        #expect(source.contains("private func clearTransientSubtitleState("))
        #expect(source.contains("engine.loadExternalSubtitles([])"))
        let paddingStart = try #require(source.range(of: "    private var subtitleBottomPadding: CGFloat {"))
        let paddingTail = source[paddingStart.upperBound...]
        let paddingEnd = try #require(paddingTail.range(of: "    private var autoPlayNextBottomPadding:"))
        let padding = String(paddingTail[..<paddingEnd.lowerBound])
        #expect(padding.contains("isShowingControls: false"))
        #expect(padding.contains("showsTransportDock: false"))
        #expect(padding.contains("max(pictureInset, sharedCaptionBottomInset)"))
    }

    @Test func translatedTrackIsRealTextAndOriginalAndTransportArePreserved() throws {
        let (engine, url) = try fixture(); defer { try? FileManager.default.removeItem(at: url) }
        let source = try #require(engine.subtitleTranslationSource)
        let translated = source.cues.map { TranslationCue(id: $0.id, startTime: $0.startTime, endTime: $0.endTime, text: "Bonjour") }
        let id = try engine.installSubtitleTranslation(translated, from: source, language: .french)
        engine.selectSubtitleTrack(id)
        #expect(engine.currentSubtitleText == "Bonjour")
        #expect(engine.isTranslatedSubtitleTrack(id))
        #expect(engine.subtitleTranslationSource == nil)
        engine.selectSubtitleTrack(0)
        #expect(engine.currentSubtitleText == "Hello")
        #expect(engine.currentTime == 42.5 && !engine.isPlaying && engine.playbackRate == 1.5)
        engine.selectSubtitleTrack(-1)
        #expect(engine.currentSubtitleText == nil)
    }

    @Test(arguments: ["offBack", "reload", "reset", "clear", "retime"])
    func staleOrRetimedTranslationCannotInstall(_ action: String) throws {
        let (engine, url) = try fixture(); defer { try? FileManager.default.removeItem(at: url) }
        let source = try #require(engine.subtitleTranslationSource)
        switch action {
        case "offBack": engine.selectSubtitleTrack(-1); engine.selectSubtitleTrack(0)
        case "reload": engine.loadExternalSubtitles([Subtitle(id: "2", language: "en", fileName: "Other.srt", url: url.absoluteString, format: .srt)])
        case "reset": engine.resetSessionState()
        case "clear": engine.clearSubtitleSelection()
        default: break
        }
        let cues = action == "retime" ? [translationCue("Bonjour")] : source.cues
        #expect(throws: action == "retime" ? SubtitleTranslationError.invalidReply : .sourceChanged) {
            try engine.installSubtitleTranslation(cues, from: source, language: .french)
        }
        #expect(!engine.subtitleTracks.contains { engine.isTranslatedSubtitleTrack($0.id) })
    }

    @Test func tracksBoundedAndResetRemovesSessionTranslations() throws {
        let (engine, url) = try fixture(); defer { try? FileManager.default.removeItem(at: url) }
        for language in SubtitleTranslationLanguage.allCases.prefix(4) {
            let source = try #require(engine.subtitleTranslationSource)
            _ = try engine.installSubtitleTranslation(source.cues, from: source, language: language)
        }
        let source = try #require(engine.subtitleTranslationSource)
        #expect(throws: SubtitleTranslationError.trackLimit) { try engine.validateTranslationSource(source) }
        engine.resetSessionState()
        #expect(engine.subtitleTracks.isEmpty && engine.subtitleTranslationSource == nil)
    }

    @Test(arguments: [false, true])
    func modelSuccessOrFailurePreservesTransportAndSupportsRetry(_ fails: Bool) async throws {
        let (engine, url) = try fixture(); defer { try? FileManager.default.removeItem(at: url) }
        let db = try await translationDatabase()
        let ai = AIAssistantManager(database: db)
        #expect(await ai.registerProvider(kind: .openAI, provider: TranslationTestProvider(invalid: fails)))
        let server = YAWFStreamClient(settingsManager: SettingsManager(database: db, secretStore: TestSecretStore()))
        let model = PlayerSubtitleTranslationModel()
        let source = try #require(engine.subtitleTranslationSource)
        let choice = try #require(try await ai.subtitleTranslationChoices().first)
        model.start(source: source, language: .french, destination: .ai(choice), engine: engine, ai: ai, server: server) { engine.selectSubtitleTrack($0) }
        for _ in 0..<100 { if !model.isTranslating { break }; try await Task.sleep(for: .milliseconds(10)) }
        if fails {
            #expect(model.phase == .failed(SubtitleTranslationError.invalidReply.localizedDescription))
            #expect(engine.subtitleTracks.count == 1 && engine.selectedSubtitleTrack == 0)
            #expect(await ai.registerProvider(kind: .openAI, provider: TranslationTestProvider()))
            let fresh = try #require(try await ai.subtitleTranslationChoices().first)
            model.start(source: source, language: .french, destination: .ai(fresh), engine: engine, ai: ai, server: server) { engine.selectSubtitleTrack($0) }
            for _ in 0..<100 { if !model.isTranslating { break }; try await Task.sleep(for: .milliseconds(10)) }
        }
        #expect(model.phase == .finished && engine.currentSubtitleText == "Bonjour")
        #expect(engine.currentTime == 42.5 && !engine.isPlaying && engine.playbackRate == 1.5)
        engine.selectSubtitleTrack(0)
        let original = try #require(engine.subtitleTranslationSource)
        #expect(engine.existingSubtitleTranslation(from: original, language: .french) == 1)
        await ai.clearProviders()
        model.start(source: original, language: .french, destination: .ai(choice), engine: engine, ai: ai, server: server) { engine.selectSubtitleTrack($0) }
        #expect(model.phase == .finished && engine.selectedSubtitleTrack == 1 && engine.subtitleTracks.count == 2)
    }

    @Test(arguments: [false, true])
    func modelCancellationOrSourceChangeRejectsLateReply(_ changeSource: Bool) async throws {
        let (engine, url) = try fixture(); defer { try? FileManager.default.removeItem(at: url) }
        let db = try await translationDatabase()
        let ai = AIAssistantManager(database: db)
        let provider = TranslationTestProvider(waits: true)
        #expect(await ai.registerProvider(kind: .openAI, provider: provider))
        let choice = try #require(try await ai.subtitleTranslationChoices().first)
        let server = YAWFStreamClient(settingsManager: SettingsManager(database: db, secretStore: TestSecretStore()))
        let model = PlayerSubtitleTranslationModel()
        var selections = 0
        model.start(source: try #require(engine.subtitleTranslationSource), language: .french, destination: .ai(choice), engine: engine, ai: ai, server: server) { _ in selections += 1 }
        for _ in 0..<100 { if await !provider.requests.isEmpty { break }; try await Task.sleep(for: .milliseconds(10)) }
        #expect(await provider.requests.count == 1)
        if changeSource { engine.selectSubtitleTrack(-1) } else { model.cancel() }
        await provider.release()
        for _ in 0..<100 { if !model.isTranslating { break }; try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(30))
        #expect(selections == 0 && engine.subtitleTracks.count == 1)
        #expect(changeSource ? model.phase == .failed(SubtitleTranslationError.sourceChanged.localizedDescription) : model.phase == .cancelled)
    }

    /// The page tells its owner where the translation stands: the player keeps the subtitle list open over a
    /// running translation when a room comes. A page that was left has nothing running and nothing to tell.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func thePageTellsItsOwnerWhileATranslationRuns(leftEarly: Bool) async throws {
        let (engine, url) = try fixture(); defer { try? FileManager.default.removeItem(at: url) }
        let db = try await translationDatabase()
        let ai = AIAssistantManager(database: db)
        let provider = TranslationTestProvider(waits: true)
        #expect(await ai.registerProvider(kind: .openAI, provider: provider))
        let choice = try #require(try await ai.subtitleTranslationChoices().first)
        let server = YAWFStreamClient(settingsManager: SettingsManager(database: db, secretStore: TestSecretStore()))
        let model = PlayerSubtitleTranslationModel(), page = TranslationPage()
        let host = SwiftUIViewDiagnosticHost.LiveHost(TranslationPageHost(page: page, translation: PlayerSubtitleTranslationView(engine: engine, ai: ai,
            server: server, select: { engine.selectSubtitleTrack($0) }, onPhase: { page.phases.append($0) }, model: model)), width: 720, height: 620)
        defer { host.close() }
        func reports(_ isWanted: (PlayerSubtitleTranslationModel.Phase) -> Bool) async -> Bool {
            await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { page.phases.last.map(isWanted) == true }
        }
        #expect(await reports { $0 == .idle }, "\(page.phases)")
        model.start(source: try #require(engine.subtitleTranslationSource), language: .french, destination: .ai(choice),
                    engine: engine, ai: ai, server: server) { engine.selectSubtitleTrack($0) }
        #expect(await reports { if case .translating = $0 { true } else { false } }, "\(page.phases)")
        for _ in 0..<100 { if await !provider.requests.isEmpty { break }; try await Task.sleep(for: .milliseconds(10)) }
        if leftEarly { page.isShown = false } else { await provider.release() }
        #expect(await reports { $0 == (leftEarly ? .idle : .finished) }, "\(page.phases)")
        if !leftEarly {
            page.isShown = false
            #expect(await reports { $0 == .idle }, "\(page.phases)")
        }
        await provider.release()
    }

    @Test func installedTranslationIsNotSelectedUntilThePlayerAcceptsIt() async throws {
        let (engine, url) = try fixture()
        defer { try? FileManager.default.removeItem(at: url) }
        let db = try await translationDatabase()
        let ai = AIAssistantManager(database: db)
        let provider = TranslationTestProvider()
        #expect(await ai.registerProvider(kind: .openAI, provider: provider))
        let server = YAWFStreamClient(settingsManager: SettingsManager(database: db, secretStore: TestSecretStore()))
        let choice = try #require(try await ai.subtitleTranslationChoices().first)
        let source = try #require(engine.subtitleTranslationSource)
        let model = PlayerSubtitleTranslationModel()
        var attempted: Int?
        model.start(source: source, language: .french, destination: .ai(choice), engine: engine, ai: ai, server: server) {
            // A lost playback-owner guard can refuse this command.
            attempted = $0
        }
        for _ in 0..<100 where model.isTranslating { try await Task.sleep(for: .milliseconds(10)) }
        let translation = try #require(attempted)
        let incorrectlyClaimsSelected = model.phase == .finished
        #expect(!incorrectlyClaimsSelected)
        #expect(engine.currentSubtitleText == "Hello" && engine.selectedSubtitleTrack == 0)
        #expect(engine.isTranslatedSubtitleTrack(translation) && engine.subtitleTracks.count == 2)
        await ai.clearProviders()
        let current = try #require(engine.subtitleTranslationSource)
        model.start(source: current, language: .french, destination: .ai(choice), engine: engine, ai: ai, server: server) {
            engine.selectSubtitleTrack($0)
        }
        #expect(model.phase == .finished && engine.selectedSubtitleTrack == translation && engine.currentSubtitleText == "Bonjour")
        #expect(engine.subtitleTracks.count == 2)
        #expect(engine.currentTime == 42.5 && !engine.isPlaying && engine.playbackRate == 1.5)
        let requests = await provider.requests
        #expect(requests.count == 1)
    }

    @Test(arguments: [false, true])
    func completedTranslationCanBeUsedWithCaptionsOffOrAnotherTranslationSelected(useOther: Bool) throws {
        let (engine, url) = try fixture()
        defer { try? FileManager.default.removeItem(at: url) }
        let source = try #require(engine.subtitleTranslationSource)
        let frenchCues = source.cues.map { TranslationCue(id: $0.id, startTime: $0.startTime, endTime: $0.endTime, text: "Bonjour") }
        let frenchID = try engine.installSubtitleTranslation(frenchCues, from: source, language: .french)
        let sameOriginal = try #require(engine.subtitleTranslationSource)
        let germanCues = sameOriginal.cues.map { TranslationCue(id: $0.id, startTime: $0.startTime, endTime: $0.endTime, text: "Guten Tag") }
        let germanID = try engine.installSubtitleTranslation(germanCues, from: sameOriginal, language: .german)
        let latest = try #require(engine.subtitleTranslationSource)
        let model = PlayerSubtitleTranslationModel()
        model.useExisting(from: latest, language: .french, engine: engine) { _ in }
        engine.selectSubtitleTrack(useOther ? germanID : -1)
        #expect(engine.subtitleTranslationSource == nil)
        #expect(model.presentationPhase(for: engine) == .readyToUse)
        let target = try #require(model.deliveredTrack(for: engine))
        #expect(target.trackID == frenchID && target.language == .french)
        #expect(engine.installedSubtitleTranslations.map(\.trackID) == [frenchID, germanID])

        let ignored = model.useInstalled(target, engine: engine, canPublish: { false }) { _ in
            Issue.record("A retired Translate page must not select anything.")
        }
        #expect(!ignored && engine.selectedSubtitleTrack == (useOther ? germanID : -1))
        #expect(engine.currentSubtitleText == (useOther ? "Guten Tag" : nil))

        let used = model.useInstalled(target, engine: engine) { engine.selectSubtitleTrack($0) }
        #expect(used && model.presentationPhase(for: engine) == .finished)
        #expect(engine.currentSubtitleText == "Bonjour" && engine.selectedSubtitleTrack == frenchID)

        // Reopening Translate has no former delivery or configured provider.
        let reopened = PlayerSubtitleTranslationModel()
        let other = try #require(engine.installedSubtitleTranslations.first { $0.trackID == germanID })
        let reopenedUsed = reopened.useInstalled(other, engine: engine) { engine.selectSubtitleTrack($0) }
        #expect(reopenedUsed && engine.currentSubtitleText == "Guten Tag")
        #expect(engine.currentTime == 42.5 && !engine.isPlaying && engine.playbackRate == 1.5)
        engine.selectSubtitleTrack(0)
        #expect(engine.currentSubtitleText == "Hello")
    }

    #if os(visionOS)
    @Test func translationLibraryRendersExactReadyAndOtherTrackActionsAtBothTextSizes() throws {
        let (engine, url) = try fixture()
        defer { try? FileManager.default.removeItem(at: url) }
        let source = try #require(engine.subtitleTranslationSource)
        let french = try engine.installSubtitleTranslation(source.cues, from: source, language: .french)
        let current = try #require(engine.subtitleTranslationSource)
        _ = try engine.installSubtitleTranslation(current.cues, from: current, language: .german)
        let model = PlayerSubtitleTranslationModel()
        model.useExisting(from: try #require(engine.subtitleTranslationSource), language: .french, engine: engine) { _ in }
        engine.selectSubtitleTrack(-1)
        let ready = try #require(model.deliveredTrack(for: engine))
        #expect(ready.trackID == french)
        let alternatives = engine.installedSubtitleTranslations.filter { $0.id != ready.id }
        #expect(alternatives.map(\.language) == [.german])
        for (name, size, width) in [("standard", DynamicTypeSize.large, 520), ("largest", .accessibility5, 420)] {
            let view = VStack(alignment: .leading, spacing: 14) {
                SubtitleTranslationUseStatus(languageName: ready.language.name, isSelected: false, hasUseAction: true)
                SubtitleTranslationUseButton { Issue.record("Rendering cannot select a subtitle.") }
                Text("Session Translations").font(.headline)
                SubtitleTranslationLibraryRows(choices: alternatives, selectedTrackID: nil) { _ in
                    Issue.record("Rendering cannot select a different subtitle.")
                }
            }
            .padding(24)
            .frame(width: CGFloat(width), alignment: .leading)
            .background(VPColor.abyss)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, size)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            #expect(image.cgImage?.width == width * 2)
            #expect(image.size.height <= 570)
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_TRANSLATION_LIBRARY_RENDER"] {
                try #require(image.pngData()).write(to: URL(fileURLWithPath: output).appending(path: name + ".png"))
            }
        }
        #expect(engine.currentSubtitleText == nil && engine.selectedSubtitleTrack == -1)
    }
    #endif

    @Test(arguments: [false, true])
    func presentationTracksActualSelectionInsteadOfAStaleSuccess(largeText: Bool) throws {
        let (engine, url) = try fixture()
        defer { try? FileManager.default.removeItem(at: url) }
        let model = PlayerSubtitleTranslationModel()
        let original = try #require(engine.subtitleTranslationSource)
        let cues = original.cues.map { TranslationCue(id: $0.id, startTime: $0.startTime, endTime: $0.endTime, text: "Bonjour") }
        let translated = try engine.installSubtitleTranslation(cues, from: original, language: .french)
        let identity = try #require(engine.subtitleTranslationIdentity(for: translated))
        func capture(_ label: String) throws {
            #if os(visionOS)
            guard let root = ProcessInfo.processInfo.environment["VPSTUDIO_TRANSLATION_SELECTION_RENDER"] else { return }
            let display = model.presentationPhase(for: engine)
            let cue = try #require(engine.currentSubtitleText)
            let language = try #require(model.deliveredLanguage)
            let view = VStack(alignment: .leading, spacing: 22) {
                SubtitleTranslationUseStatus(languageName: language.name, isSelected: display == .finished)
                NativeWindowCaptionLayer.dialogueText(cue, formatting: engine.currentSubtitleFormatting, fontSize: 26)
                    .foregroundStyle(.white)
                    .padding(12)
                    .background(.black, in: RoundedRectangle(cornerRadius: 10))
            }
            .padding(20)
            .frame(width: 440, alignment: .leading)
            .background(VPColor.abyss)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, largeText ? .accessibility5 : .large)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let png = try #require(renderer.uiImage?.pngData())
            let suffix = largeText ? "-largest.png" : "-standard.png"
            try png.write(to: URL(fileURLWithPath: root).appending(path: "renders/" + label + suffix))
            #endif
        }
        var callbacks = 0
        model.useExisting(from: original, language: .french, engine: engine) { _ in callbacks += 1 }
        #expect(callbacks == 0 && model.phase == .failed(SubtitleTranslationError.sourceChanged.localizedDescription))
        let current = try #require(engine.subtitleTranslationSource)
        model.useExisting(from: current, language: .french, engine: engine) { _ in callbacks += 1 }
        #expect(callbacks == 1 && model.presentationPhase(for: engine) == .readyToUse)
        #expect(model.deliveredLanguage == .french && engine.currentSubtitleText == "Hello")
        let oldLibraryRow = try #require(model.deliveredTrack(for: engine))
        try capture("not-selected")
        model.useExisting(from: current, language: .french, engine: engine) { engine.selectSubtitleTrack($0) }
        #expect(model.presentationPhase(for: engine) == .finished && engine.currentSubtitleText == "Bonjour")
        try capture("selected")

        engine.selectSubtitleTrack(-1)
        #expect(model.presentationPhase(for: engine) == .readyToUse && engine.currentSubtitleText == nil)
        engine.selectSubtitleTrack(translated)
        #expect(model.presentationPhase(for: engine) == .finished)
        engine.loadExternalSubtitles([Subtitle(id: "another", language: "en", fileName: "Another.srt",
            url: url.absoluteString, format: .srt)])
        engine.selectSubtitleTrack(0)
        let replacement = try #require(engine.subtitleTranslationSource)
        let replacementID = try engine.installSubtitleTranslation(replacement.cues, from: replacement, language: .german)
        #expect(replacementID == translated && engine.subtitleTranslationIdentity(for: replacementID) != identity)
        engine.selectSubtitleTrack(replacementID)
        #expect(model.presentationPhase(for: engine) == .idle)
        let reusedOldRow = model.useInstalled(oldLibraryRow, engine: engine) { _ in callbacks += 1 }
        #expect(!reusedOldRow && callbacks == 1 && engine.selectedSubtitleTrack == replacementID)
    }

    #if os(visionOS)
    @Test(arguments: [false, true])
    func roomTranslationRejectsRetiredRepliesAndAppliesOnlyTheCurrentTrack(_ replaceMenu: Bool) async throws {
        let (engine, url) = try fixture(); defer { try? FileManager.default.removeItem(at: url) }
        let db = try await translationDatabase()
        let ai = AIAssistantManager(database: db)
        let provider = TranslationTestProvider(waits: true)
        defer { Task { await provider.release() } }
        #expect(await ai.registerProvider(kind: .openAI, provider: provider))
        let server = YAWFStreamClient(settingsManager: SettingsManager(database: db, secretStore: TestSecretStore()))
        let picker = engine.immersiveTrackPicker
        var available = true
        let access = ImmersiveTrackPicker.TranslationAccess(ai: ai, server: server, isAvailable: { available },
            select: { engine.selectSubtitleTrack($0) })
        func open() throws -> UUID {
            picker.showSubtitles(choices: [], ownsInventory: { true }, translation: access, onCaptionEdit: { _ in false })
            let parent = try #require(picker.presentation)
            try #require(picker.openSubtitleTranslation(from: parent.id))
            #expect(!picker.openSubtitleTranslation(from: parent.id))
            return try #require(picker.presentation?.id)
        }
        let first = try open()
        let source = try #require(engine.subtitleTranslationSource)
        let model = PlayerSubtitleTranslationModel()
        defer { model.cancel(); picker.dismiss() }
        await model.loadDestinations(ai: ai, server: server) { picker.subtitleTranslation(in: first) != nil }
        let destination = try #require(model.destinations.first)
        let select = try #require(picker.subtitleTranslation(in: first)).select
        var retiredChecks = 0
        model.start(source: source, language: .french, destination: destination, engine: engine, ai: ai, server: server,
            canPublish: {
                let owns = picker.subtitleTranslation(in: first) != nil
                if !owns { retiredChecks += 1 }
                return owns
            }, select: select)
        for _ in 0..<100 { if await !provider.requests.isEmpty { break }; try await Task.sleep(for: .milliseconds(10)) }
        try #require(await provider.requests.count == 1)
        let replacement: UUID?
        if replaceMenu { picker.dismiss(first); replacement = try open() } else { available = false; replacement = nil }
        #expect(picker.subtitleTranslation(in: first) == nil)
        await provider.release()
        for _ in 0..<100 { if retiredChecks >= 2 { break }; try await Task.sleep(for: .milliseconds(10)) }
        #expect(retiredChecks >= 2)
        #expect(engine.currentSubtitleText == "Hello" && engine.subtitleTracks.count == 1)
        available = true
        if !replaceMenu { picker.dismiss(first) }
        let current = try replacement ?? open()
        #expect(await ai.registerProvider(kind: .openAI, provider: TranslationTestProvider()))
        let next = PlayerSubtitleTranslationModel()
        let currentAccess = try #require(picker.subtitleTranslation(in: current))
        await next.loadDestinations(ai: ai, server: server) { picker.subtitleTranslation(in: current) != nil }
        let currentDestination = try #require(next.destinations.first)
        next.start(source: source, language: .french, destination: currentDestination, engine: engine, ai: ai, server: server,
            canPublish: { picker.subtitleTranslation(in: current) != nil }, select: currentAccess.select)
        for _ in 0..<100 { if !next.isTranslating { break }; try await Task.sleep(for: .milliseconds(10)) }
        #expect(next.phase == .finished && engine.currentSubtitleText == "Bonjour" && engine.subtitleTracks.count == 2)
        #expect(engine.currentTime == 42.5 && !engine.isPlaying && engine.playbackRate == 1.5)
        engine.selectSubtitleTrack(0)
        #expect(engine.currentSubtitleText == "Hello")
    }
    #endif
}
