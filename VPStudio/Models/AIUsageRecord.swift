import Foundation
import GRDB

// MARK: - Request Type

enum AIRequestType: String, Codable, Sendable, CaseIterable {
    case recommendation
    case ask
    case compare
    case subtitleTranslation
}

// MARK: - Usage Record

struct AIUsageRecord: Codable, Sendable, Identifiable, Equatable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "ai_usage_log"

    var id: String
    var provider: String
    var model: String
    var inputTokens: Int
    var outputTokens: Int
    var estimatedCostUSD: Double
    var requestType: String
    var createdAt: Date

    enum Columns: String, ColumnExpression {
        case id, provider, model, inputTokens, outputTokens
        case estimatedCostUSD, requestType, createdAt
    }

    init(
        id: String = UUID().uuidString,
        provider: AIProviderKind,
        model: String,
        inputTokens: Int,
        outputTokens: Int,
        estimatedCostUSD: Double,
        requestType: AIRequestType,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.provider = provider.rawValue
        self.model = AIResponseBoundPolicy.bounded(
            model,
            characters: AIModelFetcher.maximumModelTextCharacters
        )
        self.inputTokens = AIResponseBoundPolicy.sanitizedTokenCount(inputTokens)
        self.outputTokens = AIResponseBoundPolicy.sanitizedTokenCount(outputTokens)
        self.estimatedCostUSD = estimatedCostUSD.isFinite ? max(0, estimatedCostUSD) : 0
        self.requestType = requestType.rawValue
        self.createdAt = createdAt
    }

    var providerKind: AIProviderKind? {
        AIProviderKind(rawValue: provider)
    }

    var requestTypeKind: AIRequestType? {
        AIRequestType(rawValue: requestType)
    }
}

// MARK: - Provider Usage

struct ProviderUsage: Sendable, Equatable {
    var inputTokens: Int
    var outputTokens: Int
    var costUSD: Double
    var requestCount: Int

    init(inputTokens: Int, outputTokens: Int, costUSD: Double, requestCount: Int) {
        self.inputTokens = AIResponseBoundPolicy.sanitizedTokenCount(inputTokens)
        self.outputTokens = AIResponseBoundPolicy.sanitizedTokenCount(outputTokens)
        self.costUSD = costUSD.isFinite ? max(0, costUSD) : 0
        self.requestCount = max(0, requestCount)
    }

    var totalTokens: Int { inputTokens + outputTokens }
}

// MARK: - Usage Summary

struct AIUsageSummary: Sendable, Equatable {
    let totalInputTokens: Int
    let totalOutputTokens: Int
    let totalCostUSD: Double
    let byProvider: [AIProviderKind: ProviderUsage]
    let requestCount: Int

    init(
        totalInputTokens: Int,
        totalOutputTokens: Int,
        totalCostUSD: Double,
        byProvider: [AIProviderKind: ProviderUsage],
        requestCount: Int
    ) {
        self.totalInputTokens = AIResponseBoundPolicy.sanitizedTokenCount(totalInputTokens)
        self.totalOutputTokens = AIResponseBoundPolicy.sanitizedTokenCount(totalOutputTokens)
        self.totalCostUSD = totalCostUSD.isFinite ? max(0, totalCostUSD) : 0
        self.byProvider = byProvider
        self.requestCount = max(0, requestCount)
    }

    var totalTokens: Int { totalInputTokens + totalOutputTokens }

    static let empty = AIUsageSummary(
        totalInputTokens: 0,
        totalOutputTokens: 0,
        totalCostUSD: 0,
        byProvider: [:],
        requestCount: 0
    )
}
