import Foundation

enum RecentSearchHistoryAccess: Equatable, Sendable {
    case checking, available, guest, unavailable
}

enum RecentSearchHistorySnapshot: Equatable, Sendable {
    case available(json: String?, authority: String?)
    case guest
}
