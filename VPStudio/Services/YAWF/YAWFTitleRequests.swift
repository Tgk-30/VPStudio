import Foundation

/// YAWF Stream's household title requests: any profile can ask for a title,
/// owners and admins approve or deny it, and approved titles appear in every
/// household member's Library as "Requested by your household".
struct YAWFTitleRequest: Decodable, Equatable, Identifiable, Sendable {
    enum Status: String, Decodable, CaseIterable, Identifiable, Sendable {
        case pending, approved, denied
        var id: Self { self }
        var label: String {
            switch self {
            case .pending: "Waiting"
            case .approved: "Approved"
            case .denied: "Declined"
            }
        }
    }

    let id: String
    let mediaId: String
    let status: Status
    let decisionReason: String?
    let requestedAt: String
    let decidedAt: String?
    let requestedByDisplayName: String?
    let decidedByDisplayName: String?
    /// Only a preview naming the same catalog ID is trusted for artwork and navigation.
    let media: MediaPreview?

    private enum CodingKeys: String, CodingKey {
        case id, mediaId, preview, status, decisionReason, requestedAt, decidedAt, requestedByDisplayName, decidedByDisplayName
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        mediaId = try c.decode(String.self, forKey: .mediaId)
        status = try c.decode(Status.self, forKey: .status)
        decisionReason = try c.decodeIfPresent(String.self, forKey: .decisionReason)
        requestedAt = try c.decode(String.self, forKey: .requestedAt)
        decidedAt = try c.decodeIfPresent(String.self, forKey: .decidedAt)
        requestedByDisplayName = try c.decodeIfPresent(String.self, forKey: .requestedByDisplayName)
        decidedByDisplayName = try c.decodeIfPresent(String.self, forKey: .decidedByDisplayName)
        let preview = try? c.decodeIfPresent(YAWFWatchlist.Preview.self, forKey: .preview)
        media = preview?.id == mediaId ? preview?.media : nil
    }

    init(id: String, mediaId: String, status: Status, media: MediaPreview?, requestedAt: String,
         requestedBy: String? = nil, decidedAt: String? = nil, decidedBy: String? = nil, reason: String? = nil) {
        self.id = id
        self.mediaId = mediaId
        self.status = status
        self.media = media
        self.requestedAt = requestedAt
        self.requestedByDisplayName = requestedBy
        self.decidedAt = decidedAt
        self.decidedByDisplayName = decidedBy
        self.decisionReason = reason
    }

    var title: String { media?.title ?? "Title details unavailable" }

    func validate() throws {
        guard YAWFTitleRequest.isRouteID(id), YAWFWatchlist.isRouteID(mediaId) else { throw YAWFStreamError.invalidResponse }
        try YAWFServerReportPolicy.timestamp(requestedAt)
        try YAWFServerReportPolicy.timestamp(decidedAt, required: false)
        try YAWFServerReportPolicy.text(requestedByDisplayName, maximum: 256, required: false)
        try YAWFServerReportPolicy.text(decidedByDisplayName, maximum: 256, required: false)
        try YAWFServerReportPolicy.text(decisionReason, maximum: 500, required: false)
    }

    static func isRouteID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 128 && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    static func validated(_ rows: [YAWFTitleRequest], maximum: Int) throws -> [YAWFTitleRequest] {
        try YAWFServerReportPolicy.unique(rows.map(\.id), maximum: maximum)
        for row in rows { try row.validate() }
        return rows
    }

    /// The decoded server lists use these envelope keys.
    struct Created: Decodable { let request: YAWFTitleRequest }
    struct Household: Decodable { let items: [YAWFTitleRequest] }
    struct Queue: Decodable { let requests: [YAWFTitleRequest] }
}

enum YAWFTitleRequestOutcome: Equatable, Sendable {
    case sent(YAWFTitleRequest)
    case alreadyRequested
}

enum YAWFTitleRequestError: LocalizedError, Equatable {
    case unsupportedTitle, administratorRequired, alreadyDecided, unavailable, unconfirmed

    var errorDescription: String? {
        switch self {
        case .unsupportedTitle: "Couldn’t match this title on your YAWF server, so no request was sent."
        case .administratorRequired: "Only owners and admins can review household requests."
        case .alreadyDecided: "Someone already approved or declined this request. The list has been refreshed."
        case .unavailable: "Couldn’t read household requests from your YAWF server. Check the connection and try again."
        case .unconfirmed: "Couldn’t confirm the server change. Reload before trying again."
        }
    }
}

enum YAWFStreamRevocationError: LocalizedError, Equatable {
    case administratorRequired, alreadyEnded, unconfirmed

    var errorDescription: String? {
        switch self {
        case .administratorRequired: "Only owners and admins can stop stream access."
        case .alreadyEnded: "This stream link had already ended or expired."
        case .unconfirmed: "Couldn’t confirm that stream access was stopped. Refresh before trying again."
        }
    }
}
