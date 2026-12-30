import Foundation

struct DetailRatingDraft: Equatable, Sendable {
    struct Target: Equatable, Sendable {
        let mediaID: String
        let title: String
        let detailRevision: UInt64
        let dataRevision: UInt64
    }

    enum Change: Equatable, Sendable { case set(Double), remove }

    let target: Target
    let scale: FeedbackScaleMode
    let savedEventID: String?
    let savedValue: Double?
    private(set) var value: Double?
    private var requestedRemoval = false

    init(target: Target, scale: FeedbackScaleMode, savedEvent: TasteEvent?) {
        self.target = target
        self.scale = scale.editorMode
        savedEventID = savedEvent?.id
        let result = savedEvent?.feedbackValue.flatMap {
            scale.editorMode.projectedValue($0, from: savedEvent?.feedbackScale ?? scale)
        }
        self.savedValue = result
        value = result
    }

    var change: Change? {
        if let value { return value != savedValue ? .set(value) : nil }
        return requestedRemoval && savedEventID != nil ? .remove : nil
    }

    var sliderValue: Double { value ?? 50 }

    mutating func choose(_ proposed: Double) {
        guard proposed.isFinite else { return }
        requestedRemoval = false
        value = scale.clamp(proposed.rounded())
    }

    mutating func remove() { requestedRemoval = true; value = nil }

    mutating func restoreSavedValue() {
        requestedRemoval = false
        value = savedValue
    }

    func event(for score: Double) -> TasteEvent {
        TasteEvent(userId: "default", mediaId: target.mediaID, episodeId: nil, eventType: .rated,
            signalStrength: scale.normalizedValue(score), watchedState: nil, feedbackScale: scale,
            feedbackValue: score, source: .manual, metadata: ["title": target.title])
    }
}

enum DetailRatingEditError: LocalizedError {
    case unavailableTitle
    case expiredEditor

    var errorDescription: String? {
        switch self {
        case .unavailableTitle: "Open a title before rating it."
        case .expiredEditor: "The title changed. Close this sheet and reopen Rate."
        }
    }
}
