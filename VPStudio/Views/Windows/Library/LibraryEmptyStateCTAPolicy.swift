import Foundation

enum LibraryEmptyStateCTAPolicy {
    enum ListType: Equatable, Sendable {
        case favorites
        case watchlist
        case history
        case folder
        case downloads
    }

    enum CTAAction: Equatable, Sendable {
        case switchToDiscover
        case showAllTitles
        case openSettings
        case none
    }

    static func title(for type: ListType) -> String {
        switch type {
        case .favorites:
            return "No Favorites Yet"
        case .watchlist:
            return "Your Watchlist Is Empty"
        case .history:
            return "No Watch History"
        case .folder:
            return "This Folder Is Empty"
        case .downloads:
            return "No Downloads"
        }
    }

    static func description(for type: ListType) -> String {
        switch type {
        case .favorites:
            return "Choose Add to Favorites on a movie or show to keep it here."
        case .watchlist:
            return "Choose Add to Watchlist on a movie or show to save it for later."
        case .history:
            return "Movies and episodes you’ve watched appear here."
        case .folder:
            return "Move a saved title here from All Titles."
        case .downloads:
            return "Downloaded content for offline viewing will appear here."
        }
    }

    static func ctaLabel(for type: ListType) -> String {
        switch type {
        case .favorites, .watchlist, .history:
            return "Browse Titles"
        case .folder:
            return "Show All Titles"
        case .downloads:
            return "Go to Settings"
        }
    }

    static func icon(for type: ListType) -> String {
        switch type {
        case .favorites:
            return "heart"
        case .watchlist:
            return "bookmark"
        case .history:
            return "clock"
        case .folder:
            return "folder"
        case .downloads:
            return "arrow.down.circle"
        }
    }

    static func ctaAction(for type: ListType) -> CTAAction {
        switch type {
        case .favorites, .watchlist, .history:
            return .switchToDiscover
        case .folder:
            return .showAllTitles
        case .downloads:
            return .openSettings
        }
    }
}
