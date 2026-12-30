import Foundation

enum DebridCloudTransferRefinement {
    enum Filter: String, CaseIterable, Identifiable {
        case all, ready, duplicates

        var id: Self { self }

        var label: String {
            switch self {
            case .all: "All"
            case .ready: "Ready"
            case .duplicates: "Possible Duplicates"
            }
        }
    }

    private enum Group: Hashable {
        case hash(String)
        case similarName(String, sizeMiB: Int64)
    }

    static let maximumQueryLength = 160

    static func boundedQuery(_ query: String) -> String {
        String(String.UnicodeScalarView(query.unicodeScalars.prefix(maximumQueryLength)))
    }

    static func searchTerm(_ query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func possibleDuplicateIDs(_ rows: [DebridCloudTransfer]) -> Set<String> {
        var seen: [Group: String] = [:]
        var duplicateIDs: Set<String> = []
        for row in rows {
            guard let group = group(for: row) else { continue }
            if let first = seen[group], first != row.id {
                duplicateIDs.insert(first)
                duplicateIDs.insert(row.id)
            } else {
                seen[group] = row.id
            }
        }
        return duplicateIDs
    }

    static func visibleRows(_ rows: [DebridCloudTransfer], filter: Filter, query: String,
                            possibleDuplicates: Set<String>) -> [DebridCloudTransfer] {
        let term = searchTerm(query)
        if filter == .all && term.isEmpty { return rows }
        return rows.filter { row in
            switch filter {
            case .all: break
            case .ready: guard row.canBrowseVideoFiles else { return false }
            case .duplicates: guard possibleDuplicates.contains(row.id) else { return false }
            }
            return term.isEmpty || row.title.range(of: term,
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current) != nil
        }
    }

    private static func group(for row: DebridCloudTransfer) -> Group? {
        if let hash = row.hash { return .hash(hash) }
        guard let size = row.sizeBytes, row.title != "Untitled transfer" else { return nil }
        // The Mac's name-and-rounded-size fallback is only a suggestion;
        // absent names or sizes must not collapse unrelated transfers.
        let title = row.title.lowercased()
        let suffix = (title as NSString).pathExtension
        let isFileSuffix = (2...4).contains(suffix.utf8.count) && suffix.utf8.allSatisfy {
            (48...57).contains($0) || (97...122).contains($0)
        }
        let base = isFileSuffix ? (title as NSString).deletingPathExtension : title
        let name = base.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !name.isEmpty else { return nil }
        let miB: Int64 = 1_048_576
        return .similarName(name, sizeMiB: size / miB + (size % miB >= miB / 2 ? 1 : 0))
    }
}

enum DebridCloudPolicy {
    struct AccountRow: Identifiable, Equatable {
        let id: String
        let serviceName: String
        let username: String
        let email: String?
        let premiumSummary: String
        let isPremium: Bool?
        let needsAttention: Bool
    }

    private enum PremiumStatus: Equatable {
        case active
        case expiringToday
        case expiringTomorrow
        case expiringInDays(Int)
        case free
        case expired
        case unknown

        var summary: String {
            switch self {
            case .active:
                return "Premium active"
            case .expiringToday:
                return "Premium expires today"
            case .expiringTomorrow:
                return "Premium expires tomorrow"
            case .expiringInDays(let days):
                return "Premium expires in \(days) days"
            case .free:
                return "Free account"
            case .expired:
                return "Expired"
            case .unknown:
                return "Status unknown"
            }
        }

        var needsAttention: Bool {
            switch self {
            case .active, .expiringTomorrow, .expiringInDays(_):
                return false
            case .expiringToday, .free, .expired, .unknown:
                return true
            }
        }
    }

    static func premiumSummary(
        isPremium: Bool?,
        expiry: Date?,
        now: Date = Date()
    ) -> String {
        premiumStatus(isPremium: isPremium, expiry: expiry, now: now).summary
    }

    private static func premiumStatus(
        isPremium: Bool?,
        expiry: Date?,
        now: Date = Date()
    ) -> PremiumStatus {
        if isPremium == false {
            return .free
        }

        guard let expiry else {
            return isPremium == true ? .active : .unknown
        }

        if expiry <= now {
            return .expired
        }

        let calendar = Calendar.current
        if calendar.isDate(expiry, inSameDayAs: now) {
            return .expiringToday
        }

        let days = calendar.dateComponents([.day], from: now, to: expiry).day!
        if days <= 1 {
            return .expiringTomorrow
        }
        return .expiringInDays(days)
    }

    static func accountRow(
        config: DebridConfig,
        account: DebridAccountInfo,
        now: Date = Date()
    ) -> AccountRow {
        let status = premiumStatus(
            isPremium: account.isPremium,
            expiry: account.premiumExpiry,
            now: now
        )

        return AccountRow(
            id: config.id,
            serviceName: config.serviceType.displayName,
            username: account.username,
            email: account.email,
            premiumSummary: status.summary,
            isPremium: account.isPremium,
            needsAttention: status.needsAttention
        )
    }
}
