import Foundation

struct TitleCastMember: Identifiable, Sendable, Hashable {
    let id: Int
    let name: String
    let character: String?
    let profilePath: String?

    var profileURL: URL? {
        MediaArtworkURLPolicy.url(for: profilePath, legacyTMDBSizePath: "w185")
    }
}

struct TMDBTitleCastResponse: Decodable, Sendable {
    private struct Credit: Decodable {
        let id: Int?
        let name: String?
        let character: String?
        let profilePath: String?
        let order: Int?
    }

    let cast: [TitleCastMember]

    private enum CodingKeys: String, CodingKey { case cast }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var rows = try container.nestedUnkeyedContainer(forKey: .cast)
        var credits: [Credit] = []
        // superDecoder consumes exactly one entry, even if that entry is malformed.
        while !rows.isAtEnd, rows.currentIndex < 160 {
            let row = try rows.superDecoder()
            if let credit = try? Credit(from: row) { credits.append(credit) }
        }
        var seen: Set<Int> = []
        cast = Array(credits.enumerated().sorted { lhs, rhs in
            let left = lhs.element.order ?? Int.max
            let right = rhs.element.order ?? Int.max
            return left == right ? lhs.offset < rhs.offset : left < right
        }.compactMap { entry -> TitleCastMember? in
            let row = entry.element
            guard let id = row.id, id > 0,
                  let name = Self.displayText(row.name),
                  seen.insert(id).inserted else { return nil }
            return TitleCastMember(id: id, name: name,
                                   character: Self.displayText(row.character), profilePath: row.profilePath)
        }.prefix(24))
    }

    private static func displayText(_ value: String?) -> String? {
        guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return String(text.prefix(250))
    }
}
