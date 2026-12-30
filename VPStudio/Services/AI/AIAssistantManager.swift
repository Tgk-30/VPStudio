import Foundation
import OSLog
import Network

enum AIResponseBoundPolicy {
    static let maximumRecommendations = 24
    static let maximumReasons = 8
    static let maximumReasonCharacters = 600
    static let maximumTitleCharacters = 240
    static let maximumDescriptionCharacters = 4_000
    static let maximumTraversalNodes = 512
    static let maximumTraversalDepth = 12
    static let maximumJSONCandidates = 3
    static let maximumRecordedTokens = 10_000_000
    static let maximumUserPromptBytes = 256 * 1_024
    static let maximumContextItems = 60
    static let maximumContextItemCharacters = 240
    static let maximumContextNoteCharacters = 2_000
    // Structured recommendation/analysis payloads are intentionally much
    // smaller than the general chat transport budget. This bounds the object
    // graph JSONSerialization can materialize before traversal limits apply.
    static let maximumStructuredResponseBytes = 512 * 1_024

    static func exactInteger(from value: Double) -> Int? {
        guard value.isFinite,
              value.rounded(.towardZero) == value else {
            return nil
        }
        return Int(exactly: value)
    }

    static func bounded(_ value: String, characters: Int) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(max(0, characters)))
    }

    static func sanitizedTokenCount(_ value: Int) -> Int {
        min(max(value, 0), maximumRecordedTokens)
    }
}

/// Multi-provider AI assistant for recommendations and conversation
actor AIAssistantManager {
    private static let logger = Logger(subsystem: "VPStudio", category: "AI")
    private let database: DatabaseManager
    private var providers: [AIProviderKind: any AIProvider] = [:]
    private var configuredModels: [AIProviderKind: String] = [:]
    /// Providers whose saved key could not be read. They keep their place in the default order.
    private var unreadProviders: Set<AIProviderKind> = []
    private var readKeysAgain: (@MainActor @Sendable () async -> Void)?
    private let contextAssembler = AssistantContextAssembler()
    static let usagePersistenceDidChange = Notification.Name("aiUsagePersistenceDidChange")
    private(set) var lastUsagePersistenceErrorMessage: String? {
        didSet {
            if (oldValue == nil) != (lastUsagePersistenceErrorMessage == nil) {
                NotificationCenter.default.post(name: Self.usagePersistenceDidChange, object: self)
            }
        }
    }
    private var acceptsRequests = true
    private var lifecycleGeneration: UInt64 = 0
    private var activeUsageWriteCount = 0
    private var usageDrainWaiters: [CheckedContinuation<Void, Never>] = []

    nonisolated static let defaultProviderResolutionOrder: [AIProviderKind] = [
        .anthropic,
        .openAI,
        .gemini,
        .openRouter,
        .mistral,
        .minimax,
        .ollama,
        .local,
    ]

    init(database: DatabaseManager) {
        self.database = database
    }

    var hasConfiguredProvider: Bool {
        !usableProviders().isEmpty || !unreadProviders.isEmpty
    }

    /// Nobody can say which provider comes first while the key of the one that might is unread.
    var defaultProviderIsUnread: Bool {
        Self.resolvedDefaultProvider(preferredProvider: nil, availableProviders: Array(usableProviders().keys) + unreadProviders)
            .map { unreadProviders.contains($0) } ?? false
    }

    @discardableResult
    func registerProvider(kind: AIProviderKind, provider: any AIProvider) -> Bool {
        guard acceptsRequests else { return false }
        guard kind != .local || LocalCoreMLReleasePolicy.isAvailable else {
            Self.logger.notice("Rejected an on-device AI provider while the Core ML release surface is unavailable.")
            return false
        }
        guard provider.providerKind == kind else {
            Self.logger.error("Rejected an AI provider registered under a mismatched provider kind.")
            return false
        }
        lifecycleGeneration &+= 1
        providers[kind] = provider
        configuredModels[kind] = Self.inferredModelID(from: provider) ?? AIModelCatalog.defaultModel(for: kind)?.id
        return true
    }

    func clearProviders(unread: Set<AIProviderKind> = [], readKeysAgain: (@MainActor @Sendable () async -> Void)? = nil) {
        guard acceptsRequests else { return }
        lifecycleGeneration &+= 1
        providers.removeAll()
        configuredModels.removeAll()
        unreadProviders = unread
        self.readKeysAgain = readKeysAgain
    }

    nonisolated static func resolvedDefaultProvider(
        preferredProvider: AIProviderKind?,
        availableProviders: [AIProviderKind]
    ) -> AIProviderKind? {
        let availableSet = Set(availableProviders)
        guard !availableSet.isEmpty else { return nil }

        if let preferredProvider, availableSet.contains(preferredProvider) {
            return preferredProvider
        }

        for candidate in defaultProviderResolutionOrder where availableSet.contains(candidate) {
            return candidate
        }

        return availableProviders.sorted { $0.rawValue < $1.rawValue }.first
    }

    func configure(provider: AIProviderKind, apiKey: String, baseURL: String? = nil, model: String? = nil) {
        guard acceptsRequests else { return }
        // Changing an endpoint/provider is a private-context consent boundary.
        // Any request that captured the previous provider generation must fail
        // its next lifecycle check rather than sending or persisting under stale
        // configuration.
        lifecycleGeneration &+= 1
        let trimmedAPIKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let configuredModel = model?.trimmingCharacters(in: .whitespacesAndNewlines)

        if provider != .ollama && trimmedAPIKey.isEmpty {
            providers.removeValue(forKey: provider)
            configuredModels.removeValue(forKey: provider)
            Self.logger.info("Skipped \(provider.rawValue) configuration because the API key was empty.")
            return
        }

        let catalogDefaultModelID = AIModelCatalog.defaultModel(for: provider)?.id
        let resolvedModel = Self.resolvedModelID(
            provider: provider,
            catalogDefault: catalogDefaultModelID,
            configuredModel: configuredModel
        )

        switch provider {
        case .anthropic:
            providers[.anthropic] = AnthropicProvider(apiKey: trimmedAPIKey, model: resolvedModel)
        case .openAI:
            providers[.openAI] = OpenAIProvider(apiKey: trimmedAPIKey, model: resolvedModel)
        case .ollama:
            let resolvedBaseURL = (baseURL ?? "http://localhost:11434")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !resolvedBaseURL.isEmpty else {
                providers.removeValue(forKey: .ollama)
                configuredModels.removeValue(forKey: .ollama)
                Self.logger.info("Skipped Ollama configuration because the endpoint was empty.")
                return
            }

            if let warning = AIOllamaEndpointPolicy.warningMessage(for: resolvedBaseURL) {
                providers.removeValue(forKey: .ollama)
                configuredModels.removeValue(forKey: .ollama)
                if warning.contains("Plain HTTP is only allowed") {
                    Self.logger.error("Rejected insecure Ollama endpoint.")
                } else {
                    Self.logger.info(
                        "Skipped Ollama configuration because the endpoint was invalid."
                    )
                }
                return
            }

            providers[.ollama] = OllamaProvider(
                baseURL: resolvedBaseURL,
                model: resolvedModel
            )
        case .gemini:
            providers[.gemini] = GeminiProvider(apiKey: trimmedAPIKey, model: resolvedModel)
        case .openRouter:
            providers[.openRouter] = OpenRouterProvider(
                apiKey: trimmedAPIKey,
                model: resolvedModel
            )
        case .mistral:
            providers[.mistral] = MistralProvider(apiKey: trimmedAPIKey, model: resolvedModel)
        case .minimax:
            providers[.minimax] = MiniMaxProvider(apiKey: trimmedAPIKey, model: resolvedModel)
        case .local:
            break // Local provider is registered directly via registerProvider in AppState
        }

        configuredModels[provider] = resolvedModel
    }

    func subtitleTranslationChoices() throws -> [SubtitleTranslationAIChoice] {
        guard acceptsRequests else { throw CancellationError() }
        return usableProviders().keys.sorted { $0.rawValue < $1.rawValue }.map {
            SubtitleTranslationAIChoice(kind: $0, generation: lifecycleGeneration,
                model: configuredModels[$0] ?? "Configured model")
        }
    }

    struct ListAssistant: Identifiable, Hashable, Sendable {
        let kind: AIProviderKind
        let model: String
        let generation: UInt64
        var id: AIProviderKind { kind }
    }

    func listAssistants() -> [ListAssistant] {
        guard acceptsRequests else { return [] }
        return usableProviders().keys.sorted { $0.rawValue < $1.rawValue }.map {
            ListAssistant(kind: $0, model: configuredModels[$0] ?? "Configured model", generation: lifecycleGeneration)
        }
    }

    /// A list can leave the app. Do not personalize it with viewing history,
    /// context notes, or anything from the account that opened the sheet.
    func recommendForList(_ prompt: String, count: Int, using choice: ListAssistant) async throws -> [AIMovieRecommendation] {
        try Task.checkCancellation()
        guard (1...20).contains(count), !prompt.isEmpty, prompt.utf8.count <= 2048,
              isCurrentLifecycle(choice.generation), let provider = usableProviders()[choice.kind] else {
            throw AIError.noProviderConfigured
        }
        let instruction = """
        Suggest \(count) films or series matching the request. Return only a JSON array.
        Each item has title, year, type (movie or series) and reason. Do not include links or identifiers.
        """
        let response = try await complete(provider, kind: choice.kind, system: instruction, userMessage: prompt,
                                          requestType: .ask, generation: choice.generation)
        try Task.checkCancellation()
        guard isCurrentLifecycle(choice.generation), response.provider == choice.kind else { throw AIError.invalidResponse }
        await logUsage(response: response, requestType: .ask, generation: choice.generation)
        try Task.checkCancellation()
        guard isCurrentLifecycle(choice.generation) else { throw AIError.invalidResponse }
        return Array(try parseRecommendations(from: response.content).prefix(count))
    }

    /// Translation deliberately excludes the assistant's history, taste and context notes.
    func translateSubtitleBatch(_ batch: SubtitleTranslationPolicy.Batch,
                                language: SubtitleTranslationLanguage,
                                using choice: SubtitleTranslationAIChoice) async throws -> String {
        try Task.checkCancellation()
        guard isCurrentLifecycle(choice.generation), let provider = usableProviders()[choice.kind] else {
            throw SubtitleTranslationError.destinationChanged
        }
        let payload = try SubtitleTranslationPolicy.payload(batch, language: language)
        guard batch.lines.count <= SubtitleTranslationPolicy.maximumBatchCues,
              payload.utf8.count <= SubtitleTranslationPolicy.maximumBatchBytes else {
            throw SubtitleTranslationError.tooLarge
        }
        let response = try await complete(provider, kind: choice.kind, system: SubtitleTranslationPolicy.systemPrompt,
                                          userMessage: payload, requestType: .subtitleTranslation, generation: choice.generation)
        try Task.checkCancellation()
        guard isCurrentLifecycle(choice.generation) else { throw SubtitleTranslationError.destinationChanged }
        guard response.provider == choice.kind else { throw AIError.invalidResponse }
        await logUsage(response: response, requestType: .subtitleTranslation, generation: choice.generation)
        try Task.checkCancellation()
        guard isCurrentLifecycle(choice.generation) else { throw SubtitleTranslationError.destinationChanged }
        return response.content
    }

    /// Ask the AI a question with optional context
    func ask(prompt: String, provider: AIProviderKind? = nil, context: AssistantContext? = nil) async throws -> AIProviderResponse {
        guard acceptsRequests else { throw CancellationError() }
        guard prompt.utf8.count <= AIResponseBoundPolicy.maximumUserPromptBytes else {
            throw AIError.invalidResponse
        }
        var generation = lifecycleGeneration

        let selectedProvider: AIProviderKind?
        do {
            selectedProvider = try await resolvedProvider(for: provider)
        } catch AIError.providerChoiceUnreadable where !unreadProviders.isEmpty {
            // The keychain may answer by now.
            await readKeysAgain?()
            generation = lifecycleGeneration
            selectedProvider = try await resolvedProvider(for: provider)
        }
        guard isCurrentLifecycle(generation) else { throw CancellationError() }
        guard let kind = selectedProvider, let aiProvider = providers[kind] else {
            throw AIError.noProviderConfigured
        }

        let assembledNotes = await assembledContextNotes()
        guard isCurrentLifecycle(generation) else { throw CancellationError() }
        let resolvedContext = await contextualizedContext(from: context)
        guard isCurrentLifecycle(generation) else { throw CancellationError() }
        let systemPrompt = buildSystemPrompt(
            context: resolvedContext,
            assembledNotes: assembledNotes,
            budgetTokens: promptBudgetTokens(for: kind)
        )
        let response = try await complete(aiProvider, kind: kind, system: systemPrompt, userMessage: prompt,
                                          requestType: .ask, generation: generation)
        guard isCurrentLifecycle(generation) else { throw CancellationError() }
        guard response.provider == kind else { throw AIError.invalidResponse }
        await logUsage(response: response, requestType: .ask, generation: generation)
        guard isCurrentLifecycle(generation) else { throw CancellationError() }
        return response
    }

    private func resolvedProvider(for requestedProvider: AIProviderKind?) async throws -> AIProviderKind? {
        let availableProviders = usableProviders()
        guard hasConfiguredProvider else { return nil }

        if let requestedProvider {
            // An explicit provider is a confidentiality boundary, not a hint.
            if unreadProviders.contains(requestedProvider) { throw AIError.providerChoiceUnreadable }
            return availableProviders[requestedProvider] == nil ? nil : requestedProvider
        }

        let stored: String?
        do {
            stored = try await database.getSetting(key: SettingsKeys.defaultAIProvider)
        } catch {
            try Task.checkCancellation()
            // The choice may be a provider on this device. Ask, rather than pick another one.
            throw AIError.providerChoiceUnreadable
        }
        if let storedPreference = stored,
           !storedPreference.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // Fail closed when the selected provider is unavailable. A request
            // must never silently move local/history context to another cloud.
            guard let preferredProvider = AIProviderKind(rawValue: storedPreference) else {
                return nil
            }
            if unreadProviders.contains(preferredProvider) { throw AIError.providerChoiceUnreadable }
            return availableProviders[preferredProvider] == nil ? nil : preferredProvider
        }

        if defaultProviderIsUnread { throw AIError.providerChoiceUnreadable }
        return Self.resolvedDefaultProvider(
            preferredProvider: nil,
            availableProviders: Array(availableProviders.keys)
        )
    }

    /// Get movie/show recommendations based on user taste
    func getRecommendations(
        context: AssistantContext,
        provider: AIProviderKind? = nil,
        excludingTitles: [String] = []
    ) async throws -> [AIMovieRecommendation] {
        var promptParts = [
            "Based on my viewing history and preferences, recommend 10 movies or TV shows I'd enjoy.",
            "Focus on titles I haven't seen yet.",
            "For each, provide: title, year, type (movie/series), and a brief reason why I'd like it.",
            "Format as JSON array with keys: title, year, type, reason, imdbId.",
            "Include imdbId when you are highly confident it is correct; otherwise use null.",
        ]
        if let mood = context.currentMood {
            let boundedMood = AIResponseBoundPolicy.bounded(
                mood,
                characters: AIResponseBoundPolicy.maximumContextItemCharacters
            )
            if !boundedMood.isEmpty {
                promptParts.insert("I'm currently in the mood for: \(boundedMood).", at: 1)
            }
        }
        if !excludingTitles.isEmpty {
            let exclusions = Self.joinedContextValues(excludingTitles, limit: 12)
            if !exclusions.isEmpty {
                promptParts.append("Do not recommend any of these titles again: \(exclusions).")
                promptParts.append("Return a meaningfully different list from those excluded titles.")
            }
        }
        let prompt = promptParts.joined(separator: " ")

        let response = try await ask(prompt: prompt, provider: provider, context: context)

        return try parseRecommendations(from: response.content)
    }

    /// Get recommendations for a free-form natural-language query (first-class
    /// NL search). The user prompt is built by `NaturalLanguageSearchPolicy` so
    /// the literal phrase is embedded verbatim, then flows through the existing
    /// `ask(...)` pipeline — so the user's DB taste profile and Trakt-synced
    /// watch history still inject via `contextualizedContext`, and the JSON
    /// response is parsed by the shared `parseRecommendations`.
    func getRecommendations(
        forNaturalLanguageQuery query: String,
        provider: AIProviderKind? = nil,
        excludingTitles: [String] = []
    ) async throws -> [AIMovieRecommendation] {
        let prompt = NaturalLanguageSearchPolicy.recommendationPrompt(
            from: query,
            excluding: excludingTitles
        )
        let response = try await ask(prompt: prompt, provider: provider, context: AssistantContext())
        return try parseRecommendations(from: response.content)
    }

    /// Get personalized "For You" recommendations that explicitly weight the
    /// user's recently-watched Trakt history. Reuses the shared context pipeline
    /// (`contextualizedContext` autoloads watch history, ratings, watchlist, …)
    /// and the JSON parser; the prompt just tells the model to lean on the most
    /// recent history when ranking.
    func getPersonalizedRecommendations(
        provider: AIProviderKind? = nil,
        excludingTitles: [String] = []
    ) async throws -> [AIMovieRecommendation] {
        var promptParts = [
            "Recommend 10 movies or TV shows tailored to me personally.",
            "Weight my most recently watched titles most heavily — lean into the patterns in my recent viewing history while still respecting my longer-term favorites and ratings.",
            "Focus on titles I haven't seen yet.",
            "For each, provide: title, year, type (movie/series), and a brief reason connecting it to what I've recently watched.",
            "Format as JSON array with keys: title, year, type, reason, imdbId.",
            "Include imdbId when you are highly confident it is correct; otherwise use null.",
        ]
        let exclusions = Self.joinedContextValues(excludingTitles, limit: 12)
        if !exclusions.isEmpty {
            promptParts.append("Do not recommend any of these titles again: \(exclusions).")
            promptParts.append("Return a meaningfully different list from those excluded titles.")
        }
        let prompt = promptParts.joined(separator: " ")

        let response = try await ask(prompt: prompt, provider: provider, context: AssistantContext())
        return try parseRecommendations(from: response.content)
    }

    /// Personalized analysis of a specific movie/show for the user
    func getPersonalizedAnalysis(
        title: String,
        year: Int?,
        type: MediaType,
        genres: [String],
        overview: String?
    ) async throws -> AIPersonalizedAnalysis {
        let yearStr = year.map { " (\($0))" } ?? ""
        let boundedTitle = AIResponseBoundPolicy.bounded(
            title,
            characters: AIResponseBoundPolicy.maximumTitleCharacters
        )
        let boundedGenres = Self.joinedContextValues(genres, limit: 12)
        let genreStr = boundedGenres.isEmpty ? "" : " Genres: \(boundedGenres)."
        let boundedOverview = overview.map {
            AIResponseBoundPolicy.bounded(
                $0,
                characters: AIResponseBoundPolicy.maximumDescriptionCharacters
            )
        }
        let overviewStr = boundedOverview.flatMap { $0.isEmpty ? nil : " Synopsis: \($0)" } ?? ""

        let prompt = """
        Analyze this \(type == .movie ? "movie" : "TV show") for me personally based on my taste profile:

        Title: \(boundedTitle)\(yearStr)
        Type: \(type == .movie ? "Movie" : "TV Series")\(genreStr)\(overviewStr)

        Respond with ONLY a JSON object (no markdown, no explanation) with these exact keys:
        - "personalizedDescription": A 2-3 sentence description tailored to what I'd specifically appreciate or dislike about it based on my preferences.
        - "predictedRating": A number 1-10 predicting how I'd rate it.
        - "verdict": One of "strong_yes", "yes", "maybe", "no", "strong_no".
        - "reasons": An array of 2-4 short bullet points explaining why.
        """

        let response = try await ask(prompt: prompt, context: AssistantContext())
        return try parsePersonalizedAnalysis(from: response.content)
    }

    nonisolated static func resolvedModelID(
        provider: AIProviderKind,
        catalogDefault: String?,
        configuredModel: String?
    ) -> String {
        let trimmedConfiguredModel = configuredModel?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmedConfiguredModel, !trimmedConfiguredModel.isEmpty {
            return normalizedModelID(provider: provider, modelID: trimmedConfiguredModel)
        }

        let trimmedCatalogDefault = catalogDefault?.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalizedModelID(
            provider: provider,
            modelID: trimmedCatalogDefault ?? fallbackModelID(for: provider)
        )
    }

    private nonisolated static func normalizedModelID(provider: AIProviderKind, modelID: String) -> String {
        guard provider == .openRouter else { return modelID }
        return AIModelCatalog.providerNativeOpenRouterModelID(modelID)
    }

    nonisolated static func fallbackModelID(for provider: AIProviderKind) -> String {
        if let catalogDefault = AIModelCatalog.defaultModel(for: provider)?.id {
            return catalogDefault
        }

        switch provider {
        case .anthropic:
            return AIModelCatalog.claudeSonnet4.id
        case .openAI:
            return AIModelCatalog.gpt54.id
        case .gemini:
            return AIModelCatalog.gemini25Flash.id
        case .ollama:
            return AIModelCatalog.llama31.id
        case .openRouter:
            return AIModelCatalog.openRouterGeminiFlashLite.id
        case .mistral:
            return AIModelCatalog.mistralSmallLatest.id
        case .minimax:
            return AIModelCatalog.minimaxM3.id
        case .local:
            return AIModelCatalog.localSmolLM2.id
        }
    }

    nonisolated static func availableDefaultProviders(
        configuredCloudProviders: [AIProviderKind],
        hasOllamaEndpoint: Bool,
        hasUsableLocalProvider: Bool
    ) -> [AIProviderKind] {
        var available = configuredCloudProviders
        if hasOllamaEndpoint {
            available.append(.ollama)
        }
        if LocalCoreMLReleasePolicy.permitsLocalProvider(hasUsableModel: hasUsableLocalProvider) {
            available.append(.local)
        }

        var seen = Set<AIProviderKind>()
        return defaultProviderResolutionOrder.filter { provider in
            guard available.contains(provider), !seen.contains(provider) else { return false }
            seen.insert(provider)
            return true
        }
    }

    private func parsePersonalizedAnalysis(from content: String) throws -> AIPersonalizedAnalysis {
        guard content.utf8.count <= AIResponseBoundPolicy.maximumStructuredResponseBytes else {
            throw AIError.invalidResponse
        }
        let candidates = Array(
            ([content] + fencedCodeBlockCandidates(from: content)
                + bracketedJSONArrayCandidates(from: content)
                + balancedJSONCandidates(from: content, opening: "{", closing: "}"))
                .prefix(AIResponseBoundPolicy.maximumJSONCandidates)
        )

        for candidate in candidates {
            guard let data = candidate.data(using: .utf8) else { continue }
            if let analysis = try? decodePersonalizedAnalysis(from: data) {
                return analysis
            }
            if let json = try? JSONSerialization.jsonObject(with: data),
               let analysis = parsePersonalizedContainer(from: json) {
                return analysis
            }
        }

        throw AIError.invalidResponse
    }

    private func parsePersonalizedContainer(from value: Any) -> AIPersonalizedAnalysis? {
        var pending: [(value: Any, depth: Int)] = [(value, 0)]
        var cursor = 0

        while cursor < pending.count,
              cursor < AIResponseBoundPolicy.maximumTraversalNodes {
            let node = pending[cursor]
            cursor += 1

            if let direct = decodePersonalizedAnalysis(from: node.value) {
                return direct
            }
            guard node.depth < AIResponseBoundPolicy.maximumTraversalDepth else { continue }

            if let array = node.value as? [Any] {
                let remaining = AIResponseBoundPolicy.maximumTraversalNodes - pending.count
                pending.append(contentsOf: array.prefix(max(0, remaining)).map { ($0, node.depth + 1) })
            } else if let object = node.value as? [String: Any] {
                let remaining = AIResponseBoundPolicy.maximumTraversalNodes - pending.count
                pending.append(contentsOf: object.values.prefix(max(0, remaining)).map { ($0, node.depth + 1) })
            }
        }
        return nil
    }

    private func decodePersonalizedAnalysis(from value: Any) -> AIPersonalizedAnalysis? {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value) else {
            return nil
        }

        do {
            return try decodePersonalizedAnalysis(from: data)
        } catch {
            return nil
        }
    }

    private func decodePersonalizedAnalysis(from data: Data) throws -> AIPersonalizedAnalysis? {
        struct RawAnalysis: Decodable {
            let personalizedDescription: String
            let predictedRating: Double
            let verdict: String
            let reasons: [String]

            private enum CodingKeys: String, CodingKey {
                case personalizedDescription
                case predictedRating
                case verdict
                case reasons
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                personalizedDescription = try container.decode(String.self, forKey: .personalizedDescription)

                if let ratingNumber = try? container.decode(Double.self, forKey: .predictedRating) {
                    predictedRating = ratingNumber
                } else if let ratingString = try? container.decode(String.self, forKey: .predictedRating) {
                    let trimmedRating = ratingString.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard let parsedRating = Double(trimmedRating) else {
                        throw DecodingError.dataCorruptedError(
                            forKey: .predictedRating,
                            in: container,
                            debugDescription: "Invalid predictedRating value"
                        )
                    }
                    predictedRating = parsedRating
                } else {
                    throw DecodingError.dataCorruptedError(
                        forKey: .predictedRating,
                        in: container,
                        debugDescription: "Missing or invalid predictedRating value"
                    )
                }

                verdict = try container.decode(String.self, forKey: .verdict)

                if let reasonsString = try? container.decode(String.self, forKey: .reasons) {
                    reasons = [AIResponseBoundPolicy.bounded(
                        reasonsString,
                        characters: AIResponseBoundPolicy.maximumReasonCharacters
                    )]
                } else if var reasonValues = try? container.nestedUnkeyedContainer(forKey: .reasons) {
                    var boundedReasons: [String] = []
                    var inspectedReasons = 0
                    boundedReasons.reserveCapacity(AIResponseBoundPolicy.maximumReasons)
                    while !reasonValues.isAtEnd,
                          inspectedReasons < AIResponseBoundPolicy.maximumReasons * 4,
                          boundedReasons.count < AIResponseBoundPolicy.maximumReasons {
                        inspectedReasons += 1
                        guard let value = try? reasonValues.decode(ReasonValue.self) else {
                            break
                        }
                        guard let string = value.stringValue else { continue }
                        let bounded = AIResponseBoundPolicy.bounded(
                            string,
                            characters: AIResponseBoundPolicy.maximumReasonCharacters
                        )
                        if !bounded.isEmpty { boundedReasons.append(bounded) }
                    }
                    reasons = boundedReasons
                } else {
                    reasons = []
                }
            }

            private enum ReasonValue: Decodable {
                case string(String)
                case integer(Int)
                case decimal(Double)
                case boolean(Bool)
                case none

                var stringValue: String? {
                    switch self {
                    case .string(let value):
                        return value
                    case .integer(let value):
                        return String(value)
                    case .decimal(let value):
                        return String(value)
                    case .boolean(let value):
                        return String(value)
                    case .none:
                        return nil
                    }
                }

                init(from decoder: Decoder) throws {
                    let container = try decoder.singleValueContainer()
                    if let string = try? container.decode(String.self) {
                        self = .string(string)
                    } else if let integer = try? container.decode(Int.self) {
                        self = .integer(integer)
                    } else if let decimal = try? container.decode(Double.self), decimal.isFinite {
                        if let integer = AIResponseBoundPolicy.exactInteger(from: decimal) {
                            self = .integer(integer)
                        } else {
                            self = .decimal(decimal)
                        }
                    } else if let bool = try? container.decode(Bool.self) {
                        self = .boolean(bool)
                    } else if container.decodeNil() {
                        self = .none
                    } else {
                        self = .none
                    }
                }
            }
        }

        guard let raw = try? JSONDecoder().decode(RawAnalysis.self, from: data),
              raw.predictedRating.isFinite,
              (0...10).contains(raw.predictedRating) else { return nil }
        let normalizedVerdict = raw.verdict
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .compactMap { char in
                if char == "-" || char == "_" || char.isWhitespace {
                    return "_"
                }
                if char.isLetter || char.isNumber {
                    return String(char)
                }
                return nil
            }
            .joined()
            .split(whereSeparator: { $0 == "_" })
            .joined(separator: "_")
        guard let verdict = AIPersonalizedAnalysis.Verdict(rawValue: normalizedVerdict) else {
            return nil
        }

        return AIPersonalizedAnalysis(
            personalizedDescription: AIResponseBoundPolicy.bounded(
                raw.personalizedDescription,
                characters: AIResponseBoundPolicy.maximumDescriptionCharacters
            ),
            predictedRating: raw.predictedRating,
            verdict: verdict,
            reasons: Array(raw.reasons.prefix(AIResponseBoundPolicy.maximumReasons))
        )
    }

    /// Compare recommendations across providers
    func compareProviders(prompt: String, context: AssistantContext?) async throws -> AICompareResult {
        guard acceptsRequests else { throw CancellationError() }
        guard prompt.utf8.count <= AIResponseBoundPolicy.maximumUserPromptBytes else {
            throw AIError.invalidResponse
        }
        let generation = lifecycleGeneration
        let providersCopy = usableProviders()
        var results: [AIProviderKind: AIProviderResponse] = [:]
        var errors: [AIProviderKind: String] = [:]

        let assembledNotes = await assembledContextNotes()
        guard isCurrentLifecycle(generation) else { throw CancellationError() }
        let resolvedContext = await contextualizedContext(from: context)
        guard isCurrentLifecycle(generation) else { throw CancellationError() }
        let systemPrompt = buildSystemPrompt(
            context: resolvedContext,
            assembledNotes: assembledNotes,
            budgetTokens: promptBudgetTokens(for: Array(providersCopy.keys))
        )

        await withTaskGroup(of: (AIProviderKind, Result<AIProviderResponse, Error>).self) { group in
            for (kind, provider) in providersCopy {
                group.addTask {
                    do {
                        let response = try await self.complete(provider, kind: kind, system: systemPrompt,
                            userMessage: prompt, requestType: .compare, generation: generation)
                        guard response.provider == kind else { throw AIError.invalidResponse }
                        return (kind, .success(response))
                    } catch {
                        return (kind, .failure(error))
                    }
                }
            }
            for await (kind, result) in group {
                switch result {
                case .success(let response):
                    results[kind] = response
                case .failure(let error):
                    errors[kind] = IndexerLogSanitizer.displayMessage(for: error)
                }
            }
        }

        guard isCurrentLifecycle(generation) else { throw CancellationError() }

        for (_, response) in results {
            await logUsage(response: response, requestType: .compare, generation: generation)
            guard isCurrentLifecycle(generation) else { throw CancellationError() }
        }

        return AICompareResult(prompt: prompt, responses: results, errors: errors)
    }

    /// Build contextual system prompt, merging assembled context notes with any ad-hoc context.
    private func buildSystemPrompt(
        context: AssistantContext?,
        assembledNotes: [String] = [],
        budgetTokens: Int
    ) -> String {
        var parts = [
            "You are VPStudio AI, a knowledgeable movie and TV show assistant.",
            "You help users discover content they'll love based on their preferences.",
            "Provide specific, actionable recommendations with reasoning.",
        ]

        // Overlay any ad-hoc context from the caller first so request-scoped data is
        // preserved when the prompt needs to be trimmed to a model-specific budget.
        if let ctx = context {
            if !ctx.recentlyWatched.isEmpty {
                parts.append("Recently watched: \(Self.joinedContextValues(ctx.recentlyWatched))")
            }
            if !ctx.historyTitles.isEmpty {
                parts.append("History titles: \(Self.joinedContextValues(ctx.historyTitles))")
            }
            if !ctx.favoriteGenres.isEmpty {
                parts.append("Favorite genres: \(Self.joinedContextValues(ctx.favoriteGenres))")
            }
            if !ctx.dislikedGenres.isEmpty {
                parts.append("Dislikes: \(Self.joinedContextValues(ctx.dislikedGenres))")
            }
            if !ctx.watchlistTitles.isEmpty {
                parts.append("Watchlist titles: \(Self.joinedContextValues(ctx.watchlistTitles))")
            }
            if !ctx.favoriteTitles.isEmpty {
                parts.append("Favorite titles: \(Self.joinedContextValues(ctx.favoriteTitles))")
            }
            if let feedbackScaleMode = ctx.feedbackScaleMode {
                parts.append("Rating scale preference: \(feedbackScaleMode.displayName)")
            }
            if !ctx.likedTitles.isEmpty {
                parts.append("Liked titles: \(Self.joinedContextValues(ctx.likedTitles))")
            }
            if !ctx.dislikedTitles.isEmpty {
                parts.append("Disliked titles: \(Self.joinedContextValues(ctx.dislikedTitles))")
            }
            if !ctx.ratedTitles.isEmpty {
                parts.append("Recent ratings: \(Self.joinedContextValues(ctx.ratedTitles))")
            }
            if let mood = ctx.currentMood {
                let boundedMood = AIResponseBoundPolicy.bounded(
                    mood,
                    characters: AIResponseBoundPolicy.maximumContextItemCharacters
                )
                if !boundedMood.isEmpty { parts.append("Current mood: \(boundedMood)") }
            }
        }

        // Inject assembled context notes (from periodic indexing) after caller-supplied data.
        for note in assembledNotes.prefix(AssistantContextAssembler.maxContextNotes) {
            let boundedNote = AIResponseBoundPolicy.bounded(
                note,
                characters: AIResponseBoundPolicy.maximumContextNoteCharacters
            )
            if !boundedNote.isEmpty { parts.append(boundedNote) }
        }

        return AssistantPromptBudgetPolicy.composePrompt(from: parts, budgetTokens: budgetTokens)
    }

    private func parseRecommendations(from content: String) throws -> [AIMovieRecommendation] {
        guard content.utf8.count <= AIResponseBoundPolicy.maximumStructuredResponseBytes else {
            throw AIError.invalidResponse
        }
        guard let data = recommendationData(from: content) else {
            throw AIError.invalidResponse
        }

        struct RawRec: Decodable {
            let title: String
            let year: Int?
            let type: String?
            let reason: String?
            let imdbId: String?
            let tmdbId: Int?

            private enum CodingKeys: String, CodingKey {
                case title
                case year
                case type
                case reason
                case imdbId
                case imdbID
                case imdbSnake = "imdb_id"
                case imdb
                case tmdbId
                case tmdbID
                case tmdbSnake = "tmdb_id"
                case tmdb
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)

                func firstString(for keys: [CodingKeys]) -> String? {
                    for key in keys {
                        if let value = try? container.decodeIfPresent(String.self, forKey: key) {
                            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty {
                                return trimmed
                            }
                        }
                    }
                    return nil
                }

                func integerValue(for key: CodingKeys) -> Int? {
                    if let intId = try? container.decodeIfPresent(Int.self, forKey: key) {
                        return intId
                    }
                    if let stringId = try? container.decodeIfPresent(String.self, forKey: key) {
                        let trimmedIdString = stringId.trimmingCharacters(in: .whitespacesAndNewlines)
                        if let parsedId = Int(trimmedIdString) {
                            return parsedId
                        }
                        if let parsedIdDouble = Double(trimmedIdString) {
                            return AIResponseBoundPolicy.exactInteger(from: parsedIdDouble)
                        }
                    }
                    if let doubleId = try? container.decodeIfPresent(Double.self, forKey: key) {
                        return AIResponseBoundPolicy.exactInteger(from: doubleId)
                    }
                    return nil
                }

                func firstInteger(for keys: [CodingKeys]) -> Int? {
                    for key in keys {
                        if let value = integerValue(for: key) {
                            return value
                        }
                    }
                    return nil
                }

                title = try container.decode(String.self, forKey: .title)
                if let yearNumber = try? container.decodeIfPresent(Int.self, forKey: .year) {
                    year = yearNumber
                } else if let yearString = try? container.decodeIfPresent(String.self, forKey: .year) {
                    let trimmedYearString = yearString.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let parsedYear = Int(trimmedYearString) {
                        year = parsedYear
                    } else if let parsedYearDouble = Double(trimmedYearString) {
                        year = AIResponseBoundPolicy.exactInteger(from: parsedYearDouble)
                    } else {
                        year = nil
                    }
                } else if let yearDouble = try? container.decodeIfPresent(Double.self, forKey: .year) {
                    year = AIResponseBoundPolicy.exactInteger(from: yearDouble)
                } else {
                    year = nil
                }
                type = try container.decodeIfPresent(String.self, forKey: .type)
                if let reasonString = try? container.decodeIfPresent(String.self, forKey: .reason) {
                    reason = AIResponseBoundPolicy.bounded(
                        reasonString,
                        characters: AIResponseBoundPolicy.maximumReasonCharacters
                    )
                } else if var reasonValues = try? container.nestedUnkeyedContainer(forKey: .reason) {
                    var pieces: [String] = []
                    var inspectedReasons = 0
                    pieces.reserveCapacity(AIResponseBoundPolicy.maximumReasons)
                    while !reasonValues.isAtEnd,
                          inspectedReasons < AIResponseBoundPolicy.maximumReasons * 4,
                          pieces.count < AIResponseBoundPolicy.maximumReasons {
                        inspectedReasons += 1
                        guard let value = try? reasonValues.decode(ReasonValue.self) else {
                            break
                        }
                        guard let string = value.stringValue else { continue }
                        let bounded = AIResponseBoundPolicy.bounded(
                            string,
                            characters: AIResponseBoundPolicy.maximumReasonCharacters
                        )
                        if !bounded.isEmpty { pieces.append(bounded) }
                    }
                    reason = AIResponseBoundPolicy.bounded(
                        pieces.joined(separator: "; "),
                        characters: AIResponseBoundPolicy.maximumReasonCharacters
                    )
                } else if let reasonInt = try? container.decodeIfPresent(Int.self, forKey: .reason) {
                    reason = String(reasonInt)
                } else if let reasonDouble = try? container.decodeIfPresent(Double.self, forKey: .reason),
                          reasonDouble.isFinite {
                    reason = String(reasonDouble)
                } else {
                    reason = nil
                }

                if let imdbString = firstString(for: [.imdbId, .imdbID, .imdbSnake, .imdb]) {
                    imdbId = IMDbIdentifierPolicy.appScopedID(in: imdbString)
                } else {
                    imdbId = nil
                }

                tmdbId = firstInteger(for: [.tmdbId, .tmdbID, .tmdbSnake, .tmdb]).flatMap { $0 > 0 ? $0 : nil }
            }

            private enum ReasonValue: Decodable {
                case string(String)
                case number(Int)
                case decimal(Double)
                case boolean(Bool)
                case none

                var stringValue: String? {
                    switch self {
                    case .string(let value):
                        return value
                    case .number(let value):
                        return String(value)
                    case .decimal(let value):
                        return String(value)
                    case .boolean(let value):
                        return String(value)
                    case .none:
                        return nil
                    }
                }

                init(from decoder: Decoder) throws {
                    let container = try decoder.singleValueContainer()
                    if let string = try? container.decode(String.self) {
                        self = .string(string)
                    } else if let decimal = try? container.decode(Double.self), decimal.isFinite {
                        if let integer = AIResponseBoundPolicy.exactInteger(from: decimal) {
                            self = .number(integer)
                        } else {
                            self = .decimal(decimal)
                        }
                    } else if let boolean = try? container.decode(Bool.self) {
                        self = .boolean(boolean)
                    } else if container.decodeNil() {
                        self = .none
                    } else {
                        throw DecodingError.dataCorruptedError(
                            in: container,
                            debugDescription: "Reason value is not supported"
                        )
                    }
                }
            }
        }

        struct FailableRawRec: Decodable {
            let value: RawRec?

            init(from decoder: Decoder) throws {
                let container = try decoder.singleValueContainer()
                value = try? container.decode(RawRec.self)
            }
        }

        struct BoundedRawRecArray: Decodable {
            let values: [FailableRawRec]

            init(from decoder: Decoder) throws {
                var container = try decoder.unkeyedContainer()
                var bounded: [FailableRawRec] = []
                bounded.reserveCapacity(AIResponseBoundPolicy.maximumRecommendations)
                while !container.isAtEnd,
                      bounded.count < AIResponseBoundPolicy.maximumRecommendations {
                    bounded.append(try container.decode(FailableRawRec.self))
                }
                values = bounded
            }
        }

        func mapRecommendations(_ raws: [RawRec]) -> [AIMovieRecommendation] {
            return raws.compactMap { raw in
                let normalizedTitle = AIResponseBoundPolicy.bounded(
                    raw.title,
                    characters: AIResponseBoundPolicy.maximumTitleCharacters
                )
                guard !normalizedTitle.isEmpty else { return nil }

                return AIMovieRecommendation(
                    title: normalizedTitle,
                    year: raw.year.flatMap { (1800...3000).contains($0) ? $0 : nil },
                    type: Self.recommendationMediaType(fromRawType: raw.type),
                    reason: raw.reason ?? "",
                    imdbId: raw.imdbId,
                    tmdbId: raw.imdbId == nil ? raw.tmdbId : nil
                )
            }
        }

        func deduplicatedRecommendations(_ recommendations: [AIMovieRecommendation]) -> [AIMovieRecommendation] {
            var indexesByKey: [String: Int] = [:]
            var deduplicated: [AIMovieRecommendation] = []
            for recommendation in recommendations {
                guard deduplicated.count < AIResponseBoundPolicy.maximumRecommendations else { break }
                let normalizedTitle = recommendation.title
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                let key = [
                    normalizedTitle,
                    "\(recommendation.year ?? 0)",
                    recommendation.type.rawValue
                ].joined(separator: "|")

                if let index = indexesByKey[key] {
                    let existing = deduplicated[index]
                    if existing.imdbId == nil, recommendation.imdbId != nil {
                        var merged = existing
                        merged.imdbId = recommendation.imdbId
                        merged.tmdbId = nil
                        if merged.reason.isEmpty {
                            merged.reason = recommendation.reason
                        }
                        if merged.score == nil {
                            merged.score = recommendation.score
                        }
                        deduplicated[index] = merged
                    }
                    continue
                }

                indexesByKey[key] = deduplicated.count
                deduplicated.append(recommendation)
            }

            return deduplicated
        }

        struct RecommendationContainer: Decodable {
            let recommendations: [FailableRawRec]?
            let data: [FailableRawRec]?
            let results: [FailableRawRec]?
            let recommendation: FailableRawRec?
            let result: FailableRawRec?
            let item: FailableRawRec?
            let items: [FailableRawRec]?

            private enum CodingKeys: String, CodingKey {
                case recommendations
                case data
                case results
                case recommendation
                case result
                case item
                case items
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                recommendations = (try? container.decode(BoundedRawRecArray.self, forKey: .recommendations))?.values
                data = (try? container.decode(BoundedRawRecArray.self, forKey: .data))?.values
                results = (try? container.decode(BoundedRawRecArray.self, forKey: .results))?.values
                recommendation = try? container.decodeIfPresent(FailableRawRec.self, forKey: .recommendation)
                result = try? container.decodeIfPresent(FailableRawRec.self, forKey: .result)
                item = try? container.decodeIfPresent(FailableRawRec.self, forKey: .item)
                items = (try? container.decode(BoundedRawRecArray.self, forKey: .items))?.values
            }
        }

        func mapValidatedRecommendations(_ raws: [FailableRawRec]) -> [AIMovieRecommendation]? {
            let mapped = mapRecommendations(raws.compactMap { $0.value })
            return mapped.isEmpty ? nil : mapped
        }

        func decodeRawRecommendation(_ value: Any) -> FailableRawRec? {
            guard JSONSerialization.isValidJSONObject(value),
                  let data = try? JSONSerialization.data(withJSONObject: value) else {
                return nil
            }

            guard let decoded = try? JSONDecoder().decode(FailableRawRec.self, from: data),
                  decoded.value != nil else {
                return nil
            }

            return decoded
        }

        func parseRecommendationContainer(from value: Any) -> [FailableRawRec] {
            var collected: [FailableRawRec] = []
            // Depth-first traversal preserves the provider's array ordering,
            // including a wrapped item between two direct items. A FIFO walk
            // reordered nested entries behind their later siblings.
            var pending: [(value: Any, depth: Int)] = [(value, 0)]
            var visited = 0

            func orderedChildren(of object: [String: Any]) -> [Any] {
                let wrapperKeys = [
                    "recommendations", "data", "results", "items",
                    "recommendation", "result", "item",
                ]
                var children: [Any] = []
                var consumed = Set<String>()
                for key in wrapperKeys {
                    if let child = object[key] {
                        children.append(child)
                        consumed.insert(key)
                    }
                }
                for key in object.keys.sorted() where !consumed.contains(key) {
                    if let child = object[key] { children.append(child) }
                }
                return children
            }

            while let node = pending.popLast(),
                  visited < AIResponseBoundPolicy.maximumTraversalNodes,
                  collected.count < AIResponseBoundPolicy.maximumRecommendations {
                visited += 1

                if let parsedObject = decodeRawRecommendation(node.value) {
                    collected.append(parsedObject)
                    continue
                }
                guard node.depth < AIResponseBoundPolicy.maximumTraversalDepth else { continue }

                let remaining = AIResponseBoundPolicy.maximumTraversalNodes - visited - pending.count
                guard remaining > 0 else { continue }
                if let array = node.value as? [Any] {
                    let children = array.prefix(remaining)
                    pending.append(contentsOf: children.reversed().map { ($0, node.depth + 1) })
                } else if let object = node.value as? [String: Any] {
                    let children = orderedChildren(of: object).prefix(remaining)
                    pending.append(contentsOf: children.reversed().map { ($0, node.depth + 1) })
                } else {
                    continue
                }
            }
            return collected
        }

        if let topLevel = try? JSONSerialization.jsonObject(with: data),
           let parsedNested = mapValidatedRecommendations(parseRecommendationContainer(from: topLevel)) {
            return Array(deduplicatedRecommendations(parsedNested).prefix(AIResponseBoundPolicy.maximumRecommendations))
        }

        let raws = try JSONDecoder().decode(BoundedRawRecArray.self, from: data).values.compactMap(\.value)

        guard !raws.isEmpty else {
            throw AIError.invalidResponse
        }

        return Array(deduplicatedRecommendations(mapRecommendations(raws)).prefix(AIResponseBoundPolicy.maximumRecommendations))
    }

    static func recommendationMediaType(fromRawType rawType: String?) -> MediaType {
        let normalizedType = (rawType ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !normalizedType.isEmpty else { return .movie }

        if normalizedType.contains("movie") || normalizedType.contains("film") {
            return .movie
        }

        let seriesMarkers = ["series", "show", "tv", "television", "kdrama", "k-drama", "anime"]
        if seriesMarkers.contains(where: normalizedType.contains) {
            return .series
        }

        return .movie
    }

    private func recommendationData(from content: String) -> Data? {
        let candidates = ([content] + fencedCodeBlockCandidates(from: content) + bracketedJSONArrayCandidates(from: content))
            .prefix(AIResponseBoundPolicy.maximumJSONCandidates)

        for candidate in candidates {
            guard let data = candidate.data(using: .utf8) else { continue }
            if (try? JSONSerialization.jsonObject(with: data)) != nil {
                return data
            }
        }

        return nil
    }

    private func fencedCodeBlockCandidates(from content: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: "```(?:json)?\\s*([\\s\\S]*?)```", options: [.caseInsensitive]) else {
            return []
        }
        let range = NSRange(content.startIndex..<content.endIndex, in: content)
        var candidates: [String] = []
        regex.enumerateMatches(in: content, options: [], range: range) { match, _, stop in
            guard candidates.count < AIResponseBoundPolicy.maximumJSONCandidates - 1 else {
                stop.pointee = true
                return
            }
            guard let match,
                  let blockRange = Range(match.range(at: 1), in: content) else {
                return
            }
            candidates.append(
                String(content[blockRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        return candidates
    }

    private func bracketedJSONArrayCandidates(from content: String) -> [String] {
        balancedJSONCandidates(from: content, opening: "[", closing: "]")
    }

    /// Extracts a small number of balanced JSON candidates in one pass. It
    /// tracks JSON string escapes so bracket characters inside text are ignored,
    /// avoiding the former overlapping-suffix O(n²) materialization.
    private func balancedJSONCandidates(
        from content: String,
        opening: Character,
        closing: Character
    ) -> [String] {
        var results: [String] = []
        var start: String.Index?
        var depth = 0
        var isInsideString = false
        var isEscaped = false
        var index = content.startIndex

        while index < content.endIndex,
              results.count < AIResponseBoundPolicy.maximumJSONCandidates - 1 {
            let character = content[index]
            if isInsideString {
                if isEscaped {
                    isEscaped = false
                } else if character == "\\" {
                    isEscaped = true
                } else if character == "\"" {
                    isInsideString = false
                }
            } else if character == "\"", depth > 0 {
                isInsideString = true
            } else if character == opening {
                if depth == 0 { start = index }
                depth += 1
                if depth > AIResponseBoundPolicy.maximumTraversalDepth * 4 {
                    start = nil
                    depth = 0
                }
            } else if character == closing, depth > 0 {
                depth -= 1
                if depth == 0, let candidateStart = start {
                    let slice = String(content[candidateStart...index])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !slice.isEmpty { results.append(slice) }
                    start = nil
                }
            }
            content.formIndex(after: &index)
        }
        return results
    }

    private func contextualizedContext(from context: AssistantContext?) async -> AssistantContext {
        var merged = context ?? AssistantContext()

        do {
            let watchlistEntries = Array(
                try await database.fetchLibraryEntries(listType: .watchlist)
                    .prefix(AIResponseBoundPolicy.maximumContextItems)
            )
            let favoriteEntries = Array(
                try await database.fetchLibraryEntries(listType: .favorites)
                    .prefix(AIResponseBoundPolicy.maximumContextItems)
            )
            let historyEntries = try await database.fetchWatchHistory(limit: 120)
            let ratingEvents = try await database.fetchTasteEvents(eventType: .rated, limit: 120)
            let feedbackScaleRaw = try await database.getSetting(key: SettingsKeys.feedbackScaleMode)
            let configuredFeedbackScale = FeedbackScaleMode.fromStoredValue(feedbackScaleRaw)
            let database = self.database

            let ratingMediaIDs = ratingEvents.compactMap(\.mediaId)
            let allMediaIDs = Set(watchlistEntries.map(\.mediaId) + favoriteEntries.map(\.mediaId) + ratingMediaIDs)
            var titleByMediaID: [String: String] = [:]
            await withTaskGroup(of: (String, String?).self) { group in
                for mediaID in allMediaIDs {
                    group.addTask {
                        let title = try? await database.fetchMediaItemResolvingAliases(id: mediaID)?.title
                        return (mediaID, title)
                    }
                }
                for await (mediaID, title) in group {
                    if let title, !title.isEmpty {
                        titleByMediaID[mediaID] = title
                    }
                }
            }

            let watchlistTitles = watchlistEntries.compactMap { titleByMediaID[$0.mediaId] }
            let favoriteTitles = favoriteEntries.compactMap { titleByMediaID[$0.mediaId] }
            let historyTitles = historyEntries.map(\.title)
            let feedbackSummary = summarizedFeedback(
                events: ratingEvents,
                titleByMediaID: titleByMediaID,
                defaultScale: configuredFeedbackScale
            )

            merged.watchlistTitles = mergeUnique(current: merged.watchlistTitles, incoming: watchlistTitles)
            merged.favoriteTitles = mergeUnique(current: merged.favoriteTitles, incoming: favoriteTitles)
            merged.historyTitles = mergeUnique(current: merged.historyTitles, incoming: historyTitles)
            merged.recentlyWatched = mergeUnique(current: merged.recentlyWatched, incoming: Array(historyTitles.prefix(20)))
            if merged.feedbackScaleMode == nil {
                merged.feedbackScaleMode = configuredFeedbackScale
            }
            merged.likedTitles = mergeUnique(current: merged.likedTitles, incoming: feedbackSummary.likedTitles)
            merged.dislikedTitles = mergeUnique(current: merged.dislikedTitles, incoming: feedbackSummary.dislikedTitles)
            merged.ratedTitles = mergeUnique(current: merged.ratedTitles, incoming: feedbackSummary.ratedTitles)
        } catch {
            return merged
        }

        return merged
    }

    private func mergeUnique(current: [String], incoming: [String]) -> [String] {
        var seen = Set<String>()
        var merged: [String] = []

        func append(_ values: [String]) {
            for title in values {
                guard merged.count < AIResponseBoundPolicy.maximumContextItems else { return }
                let normalized = AIResponseBoundPolicy.bounded(
                    title,
                    characters: AIResponseBoundPolicy.maximumContextItemCharacters
                )
                guard !normalized.isEmpty else { continue }
                if seen.insert(normalized.lowercased()).inserted {
                    merged.append(normalized)
                }
            }
        }
        append(current)
        append(incoming)

        return merged
    }

    private nonisolated static func joinedContextValues(
        _ values: [String],
        limit: Int = AIResponseBoundPolicy.maximumContextItems
    ) -> String {
        let boundedLimit = max(0, min(limit, AIResponseBoundPolicy.maximumContextItems))
        guard boundedLimit > 0 else { return "" }
        var bounded: [String] = []
        bounded.reserveCapacity(boundedLimit)
        // Inspect a bounded multiple so empty entries cannot force an unbounded scan.
        for value in values.prefix(boundedLimit * 4) {
            let item = AIResponseBoundPolicy.bounded(
                value,
                characters: AIResponseBoundPolicy.maximumContextItemCharacters
            )
            if !item.isEmpty { bounded.append(item) }
            if bounded.count == boundedLimit { break }
        }
        return bounded.joined(separator: ", ")
    }

    private func summarizedFeedback(
        events: [TasteEvent],
        titleByMediaID: [String: String],
        defaultScale: FeedbackScaleMode
    ) -> (likedTitles: [String], dislikedTitles: [String], ratedTitles: [String]) {
        var likedTitles: [String] = []
        var dislikedTitles: [String] = []
        var ratedTitles: [String] = []

        var likedSeen = Set<String>()
        var dislikedSeen = Set<String>()
        var ratedSeen = Set<String>()

        for event in events {
            guard let value = event.feedbackValue else { continue }
            let scale = (event.feedbackScale ?? defaultScale).canonicalMode
            let title = feedbackTitle(for: event, titleByMediaID: titleByMediaID)
            guard !title.isEmpty else { continue }

            switch scale.sentiment(for: value) {
            case .liked:
                let key = title.lowercased()
                if likedSeen.insert(key).inserted {
                    likedTitles.append(title)
                }
            case .disliked:
                let key = title.lowercased()
                if dislikedSeen.insert(key).inserted {
                    dislikedTitles.append(title)
                }
            case .neutral:
                break
            }

            let rating = "\(title) (\(scale.format(value)))"
            let ratingKey = rating.lowercased()
            if ratedTitles.count < 40, ratedSeen.insert(ratingKey).inserted {
                ratedTitles.append(rating)
            }
        }

        return (likedTitles, dislikedTitles, ratedTitles)
    }

    private func feedbackTitle(
        for event: TasteEvent,
        titleByMediaID: [String: String]
    ) -> String {
        let rawTitle: String
        if let metadataTitle = event.metadata["title"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !metadataTitle.isEmpty {
            rawTitle = metadataTitle
        } else if let mediaID = event.mediaId,
                  let mediaTitle = titleByMediaID[mediaID] {
            rawTitle = mediaTitle
        } else {
            rawTitle = event.mediaId ?? ""
        }
        return AIResponseBoundPolicy.bounded(
            rawTitle,
            characters: AIResponseBoundPolicy.maximumContextItemCharacters
        )
    }

    // MARK: - Context Assembly

    /// Fetches assembled context notes from the `AssistantContextAssembler`.
    /// Returns an empty array on failure to avoid blocking the request.
    private func assembledContextNotes() async -> [String] {
        do {
            // Private behavioral context is rebuilt at the send boundary. The
            // persisted snapshot remains useful for diagnostics/history, but a
            // 24-hour cache must not outlive a user deletion or provider change.
            let snapshot = try await contextAssembler.assembleContext(from: database)
            return snapshot.contextNotes
        } catch {
            return []
        }
    }

    private func usableProviders() -> [AIProviderKind: any AIProvider] {
        Dictionary(uniqueKeysWithValues: providers.filter { kind, provider in
            providerIsUsable(kind: kind, provider: provider)
        })
    }

    private func providerIsUsable(kind: AIProviderKind, provider: any AIProvider) -> Bool {
        guard kind == .local else { return true }
        guard LocalCoreMLReleasePolicy.isAvailable else { return false }

        guard let modelID = Self.inferredModelID(from: provider), !modelID.isEmpty else {
            return false
        }

        return Self.localModelArtifactsExist(modelID: modelID)
    }

    func promptBudgetTokens(for provider: AIProviderKind) -> Int {
        let configuredModelID = configuredModels[provider] ?? AIModelCatalog.defaultModel(for: provider)?.id
        let maxContextTokens = configuredModelID.flatMap { AIModelCatalog.model(byID: $0)?.maxContextTokens }
            ?? AIModelCatalog.defaultModel(for: provider)?.maxContextTokens
            ?? 4096

        return max(512, maxContextTokens / 2)
    }

    func promptBudgetTokens(for providers: [AIProviderKind]) -> Int {
        let budgets = providers.map { promptBudgetTokens(for: $0) }
        return budgets.min() ?? 4096
    }

    private nonisolated static func inferredModelID(from provider: any AIProvider) -> String? {
        let mirror = Mirror(reflecting: provider)
        for child in mirror.children {
            if child.label == "modelID", let modelID = child.value as? String, !modelID.isEmpty {
                return modelID
            }
        }
        return nil
    }

    private nonisolated static func localModelArtifactsExist(modelID: String) -> Bool {
        let fileManager = FileManager.default
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
        let sanitizedDirectoryName = modelID.replacingOccurrences(of: "/", with: "_")
        let sanitizedCacheName = modelID.replacingOccurrences(of: "/", with: "--")

        let candidateURLs = [
            appSupport?.appendingPathComponent("VPStudio/Models", isDirectory: true)
                .appendingPathComponent(sanitizedDirectoryName, isDirectory: true),
            caches?.appendingPathComponent("huggingface/hub", isDirectory: true)
                .appendingPathComponent("models--\(sanitizedCacheName)", isDirectory: true),
        ].compactMap { $0 }

        return candidateURLs.contains(where: { fileManager.fileExists(atPath: $0.path) })
    }

    /// Invalidates the assembler's cached snapshot, forcing a rebuild on the next request.
    func invalidateContextCache() async {
        await contextAssembler.invalidateCache()
    }

    /// Closes the manager at the reset boundary. Requests that finish later are
    /// prevented from writing usage or sending freshly assembled private context,
    /// while already-admitted persistence is drained before this returns.
    func shutdownAndAwaitPersistence() async {
        if acceptsRequests {
            acceptsRequests = false
            lifecycleGeneration &+= 1
        }
        providers.removeAll()
        configuredModels.removeAll()
        await contextAssembler.shutdownAndAwaitPersistence()

        guard activeUsageWriteCount > 0 else { return }
        await withCheckedContinuation { continuation in
            usageDrainWaiters.append(continuation)
        }
    }

    // MARK: - Usage Tracking

    private func complete(_ provider: any AIProvider, kind: AIProviderKind, system: String, userMessage: String,
                          requestType: AIRequestType, generation: UInt64) async throws -> AIProviderResponse {
        do {
            return try await provider.complete(system: system, userMessage: userMessage)
        } catch let failure as GeminiProvider.Unanswered {
            if failure.usage.provider == kind {
                await logUsage(response: failure.usage, requestType: requestType, generation: generation)
            }
            throw AIError.invalidResponse
        }
    }

    private func logUsage(
        response: AIProviderResponse,
        requestType: AIRequestType,
        generation: UInt64
    ) async {
        guard beginUsageWriteIfAllowed(generation: generation) else { return }
        defer { finishUsageWrite() }

        let cost = AIModelCatalog.estimateCost(
            modelID: response.model,
            inputTokens: response.inputTokens,
            outputTokens: response.outputTokens
        )
        let record = AIUsageRecord(
            provider: response.provider,
            model: response.model,
            inputTokens: response.inputTokens,
            outputTokens: response.outputTokens,
            estimatedCostUSD: cost,
            requestType: requestType
        )
        do {
            try await database.saveAIUsageRecord(record)
            guard isCurrentLifecycle(generation) else { return }
            lastUsagePersistenceErrorMessage = nil
        } catch {
            guard isCurrentLifecycle(generation) else { return }
            let reason = IndexerLogSanitizer.redactedErrorMessage(error)
            lastUsagePersistenceErrorMessage = reason
            Self.logger.error(
                "Failed to persist AI usage record: \(reason, privacy: .private)"
            )
        }
    }

    private func isCurrentLifecycle(_ generation: UInt64) -> Bool {
        acceptsRequests && lifecycleGeneration == generation
    }

    private func beginUsageWriteIfAllowed(generation: UInt64) -> Bool {
        guard isCurrentLifecycle(generation) else { return false }
        activeUsageWriteCount += 1
        return true
    }

    private func finishUsageWrite() {
        precondition(activeUsageWriteCount > 0, "Unbalanced AI usage persistence gate")
        activeUsageWriteCount -= 1
        guard activeUsageWriteCount == 0, !usageDrainWaiters.isEmpty else { return }
        let waiters = usageDrainWaiters
        usageDrainWaiters.removeAll(keepingCapacity: false)
        for waiter in waiters {
            waiter.resume()
        }
    }
}

typealias AIHTTPSleep = @Sendable (TimeInterval) async throws -> Void

enum AIHTTPTransport {
    static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        _ = configuration.gated(.ai)
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 120
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: configuration)
    }()

    static let defaultSleep: AIHTTPSleep = { delay in
        guard delay.isFinite else { return }
        let boundedDelay = min(max(delay, 0), 30)
        let nanoseconds = UInt64((boundedDelay * 1_000_000_000).rounded())
        try await Task.sleep(nanoseconds: nanoseconds)
    }

    static func perform(
        _ request: URLRequest,
        using session: URLSession,
        maxRateLimitRetries: Int = 1,
        sleep: AIHTTPSleep = defaultSleep
    ) async throws -> (Data, HTTPURLResponse) {
        var attempt = 0

        while true {
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await BoundedHTTPResponseLoader.data(
                    for: request,
                    session: session,
                    redirectPolicy: .sameOrigin,
                    isolatesSensitiveRequest: true,
                    maximumBytes: HTTPResponseBudget.aiProvider
                )
            } catch is BoundedHTTPResponseError {
                throw AIError.invalidResponse
            }
            guard let http = response as? HTTPURLResponse else {
                throw AIError.invalidResponse
            }

            guard http.statusCode == 429 else {
                return (data, http)
            }

            guard attempt < maxRateLimitRetries else {
                throw AIError.rateLimited
            }

            attempt += 1
            try await sleep(retryDelay(from: http, attempt: attempt))
        }
    }

    static func sanitizedHTTPErrorMessage(from data: Data) -> String {
        guard let message = String(data: data, encoding: .utf8) else {
            return ""
        }
        return IndexerLogSanitizer.displayText(message)
    }

    static func retryDelay(from response: HTTPURLResponse, attempt: Int) -> TimeInterval {
        if let retryAfter = retryAfterInterval(from: response.value(forHTTPHeaderField: "Retry-After")),
           retryAfter.isFinite {
            return min(max(retryAfter, 0), 30)
        }

        let backoff = pow(2.0, Double(min(max(attempt - 1, 0), 8)))
        return min(max(backoff, 0.25), 8)
    }

    static func retryAfterInterval(from headerValue: String?) -> TimeInterval? {
        guard let trimmedHeader = headerValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmedHeader.isEmpty else {
            return nil
        }

        if let seconds = Double(trimmedHeader), seconds.isFinite {
            return seconds
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss zzz"
        guard let retryDate = formatter.date(from: trimmedHeader) else {
            return nil
        }

        let interval = retryDate.timeIntervalSinceNow
        return interval.isFinite ? interval : nil
    }
}

enum AIOllamaEndpointPolicy {
    /// Whether a request may go to this address. An empty field has no
    /// warning to show in Settings, but it is still no address to ask.
    static func isAllowedBaseURL(_ baseURL: String) -> Bool {
        !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && warningMessage(for: baseURL) == nil
    }

    static func appendingPath(to baseURL: String, path: String) -> URL? {
        let trimmedBaseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmedBaseURL) else { return nil }

        let normalizedPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !normalizedPath.isEmpty else { return components.url }

        let basePath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let baseSegments = basePath.split(separator: "/").map(String.init)
        let appendedSegments = normalizedPath.split(separator: "/").map(String.init)
        let fullSegments: [String]

        if baseSegments.count > 0 && appendedSegments.starts(with: baseSegments) {
            fullSegments = baseSegments + appendedSegments.dropFirst(baseSegments.count)
        } else {
            fullSegments = baseSegments + appendedSegments
        }

        if fullSegments.isEmpty {
            return components.url
        }

        if basePath.isEmpty {
            components.path = "/\(normalizedPath)"
        } else {
            components.path = "/\(fullSegments.joined(separator: "/"))"
        }

        components.fragment = nil
        return components.url
    }

    static func warningMessage(for baseURL: String) -> String? {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let url = URL(string: trimmed),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = url.host?.lowercased(), !host.isEmpty else {
            return "Enter a valid Ollama server URL."
        }

        guard components.user?.isEmpty != false,
              components.password?.isEmpty != false,
              components.query == nil,
              components.fragment == nil else {
            return "Store proxy credentials separately; the Ollama server URL cannot contain credentials or tokens."
        }

        let scheme = url.scheme?.lowercased() ?? ""
        guard scheme == "http" || scheme == "https" else {
            return "Enter a valid Ollama server URL."
        }

        if scheme == "http" {
            return isLocalHost(host)
                ? nil
                : "Remote Ollama endpoints must use HTTPS. Plain HTTP is only allowed for localhost and loopback addresses."
        }

        return nil
    }

    private static func isLocalHost(_ host: String) -> Bool {
        if host == "localhost" {
            return true
        }

        if let ipv4 = IPv4Address(host), ipv4.rawValue[0] == 127 {
            return true
        }

        if let ipv6 = IPv6Address(host), ipv6.isLoopback {
            return true
        }

        return false
    }
}

// MARK: - AI Provider Protocol

protocol AIProvider: Sendable {
    var providerKind: AIProviderKind { get }
    func complete(system: String, userMessage: String) async throws -> AIProviderResponse
}

// MARK: - Context

struct AssistantContext: Sendable {
    var recentlyWatched: [String] = []
    var historyTitles: [String] = []
    var favoriteGenres: [String] = []
    var dislikedGenres: [String] = []
    var currentMood: String?
    var watchlistTitles: [String] = []
    var favoriteTitles: [String] = []
    var feedbackScaleMode: FeedbackScaleMode?
    var likedTitles: [String] = []
    var dislikedTitles: [String] = []
    var ratedTitles: [String] = []
}

// MARK: - Errors

enum AIError: LocalizedError {
    case noProviderConfigured
    case providerChoiceUnreadable
    case invalidResponse
    case httpError(Int, String)
    case rateLimited

    var errorDescription: String? {
        switch self {
        case .noProviderConfigured: return "No AI provider configured"
        case .providerChoiceUnreadable: return "VPStudio couldn’t read your saved AI provider, so nothing was sent. Try again, or choose one in Settings \u{2192} AI Assistant."
        case .invalidResponse: return "Invalid AI response"
        case .httpError(let code, let msg): return "AI API error HTTP \(code): \(msg)"
        case .rateLimited: return "AI rate limited, try again shortly"
        }
    }
}

/// Whether the viewer set up an Ollama server. The settings field shows a
/// localhost placeholder; until an endpoint is saved there is no provider.
enum AIAvailabilityPolicy {
    static func isViewerConfiguredOllamaEndpoint(_ saved: String?) -> Bool {
        guard let saved, !saved.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        // An endpoint the Ollama policy refuses registers no provider either.
        return AIOllamaEndpointPolicy.warningMessage(for: saved) == nil
    }
}
