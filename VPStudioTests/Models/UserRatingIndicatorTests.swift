import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Personal poster ratings", .serialized)
struct UserRatingIndicatorTests {
    struct Example: Sendable {
        let scale: FeedbackScaleMode?
        let value: Double
        let normalized: Double
        let label: String

        init(_ scale: FeedbackScaleMode?, _ value: Double, _ normalized: Double, _ label: String) {
            self.scale = scale
            self.value = value
            self.normalized = normalized
            self.label = label
        }

        var event: TasteEvent {
            TasteEvent(eventType: .rated, feedbackScale: scale, feedbackValue: value)
        }
    }

    static let examples: [Example] = [
        .init(.oneToTen, 1, 0, "1/10"),
        .init(.oneToTen, 3, 2.0 / 9, "3/10"),
        .init(.oneToTen, 5, 4.0 / 9, "5/10"),
        .init(.oneToTen, 6, 5.0 / 9, "6/10"),
        .init(.oneToTen, 8, 7.0 / 9, "8/10"),
        .init(.oneToTen, 10, 1, "10/10"),
        .init(.oneToHundred, 1, 0, "1/100"),
        .init(.oneToHundred, 55, 54.0 / 99, "55/100"),
        .init(.oneToHundred, 56, 55.0 / 99, "56/100"),
        .init(.oneToHundred, 100, 1, "100/100"),
        .init(.zeroToHundred, 0, 0, "0/100"),
        .init(.likeDislike, 1, 1, "Liked"),
        .init(.likeDislike, 0, 0, "Disliked"),
        .init(.fiveStar, 4, 3.0 / 9, "4/10"),
        .init(.fiveStar, 8, 7.0 / 9, "8/10"),
        .init(.tenPoint, 9, 8.0 / 9, "9/10"),
        .init(nil, 5, 4.0 / 9, "5/10"),
        .init(nil, 6, 5.0 / 9, "6/10")
    ]

    @Test(arguments: examples)
    func storedRatingsNormalizeOnTheirOriginalScale(_ example: Example) throws {
        let event = example.event
        let value = try #require(event.feedbackValue)
        let scale = (event.feedbackScale ?? .oneToTen).canonicalMode
        if example.scale == nil || example.scale == .fiveStar || example.scale == .tenPoint {
            #expect(scale == .oneToTen)
        }
        #expect(scale.normalizedValue(value) == example.normalized)
    }

    #if os(visionOS)
    @MainActor
    private func posterText(_ event: TasteEvent?, expecting score: String? = nil) async throws -> [String] {
        let domain = "poster-rating-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let item = MediaPreview(id: "night", type: .series, title: "Midnight Station", year: 2026)
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            MediaCardView(item: item, userRating: event, posterWidth: 240,
                          appearance: VPAppearanceStore(defaults: defaults))
                .environment(\.artworkDemandSuspended, true),
            width: 320, height: 640)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            let labels = host.accessibleText()
            guard labels.contains(item.title) else { return false }
            guard let score else { return true }
            return labels.contains { $0 == score || $0.hasSuffix(" " + score) }
        }, "\(host.accessibleText())")
        return host.accessibleText()
    }

    @MainActor @Test(arguments: examples)
    func posterReadsThePersonalRating(_ example: Example) async throws {
        let labels = try await posterText(example.event, expecting: example.label)
        let ratings = labels.filter { $0 == example.label || $0.hasSuffix(" " + example.label) }
        #expect(ratings.count == 1, "\(labels)")
    }

    @MainActor @Test
    func missingFeedbackDoesNotShowAPersonalScore() async throws {
        let event = TasteEvent(eventType: .rated, feedbackScale: .oneToTen, feedbackValue: nil)
        #expect(event.feedbackValue == nil)
        let plain = try await posterText(nil)
        let missing = try await posterText(event)
        #expect(missing == plain)
        #expect(!missing.contains { $0.contains("/10") || $0.contains("Liked") || $0.contains("Disliked") })
    }
    #endif
}
