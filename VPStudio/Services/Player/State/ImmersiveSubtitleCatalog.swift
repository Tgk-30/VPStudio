#if os(visionOS)
import Foundation
import Observation

/// A room menu projects the existing subtitle catalog. It neither resolves
/// providers nor stores downloads itself.
struct ImmersiveSubtitleCatalog {
    struct Result: Identifiable {
        let id: String
        let name: String
        let detail: String
        let role: PlayerTitlePreferences.Track.Role
    }

    struct SearchTitle: Equatable {
        let original: String
        let current: String
    }

    struct Snapshot {
        let scope: String?
        let unavailableMessage: String
        let provider: SubtitleCatalogProvider
        let language: SubtitleCatalogLanguage
        let pendingSearch: UUID?
        let pendingDownload: UUID?
        let resultID: UUID?
        let results: [Result]
        let didSearch: Bool
        let message: String?
        var searchTitle: SearchTitle? = nil
        var automaticNotice: String? = nil
    }

    enum Action {
        case chooseLanguage(SubtitleCatalogLanguage)
        case search
        case searchTitle(String)
        case download(resultID: UUID, rowID: String)
        case cancelSearch(UUID)
        case cancelDownload(UUID)
    }

    struct Access {
        let id: UUID
        let read: @MainActor () -> Snapshot?
        let submit: @MainActor (Action) -> Bool
        let dismiss: @MainActor () -> Void
    }

    /// Retiring a room attachment must not cancel newer window requests.
    /// These IDs are only assigned by actions from this one attachment.
    @MainActor @Observable
    final class Requests {
        private let originalTitle: String?
        private var editedTitle: String?
        var search: UUID?
        var download: UUID?

        init(titleSeed: String? = nil) {
            originalTitle = titleSeed
        }

        var searchTitle: SearchTitle? {
            originalTitle.map { SearchTitle(original: $0, current: editedTitle ?? $0) }
        }

        /// A correction changes only the search in this room menu. Don't
        /// publish a new title or retire the old result until Search starts.
        func beginSearch(edited draft: String? = nil, start: (String?) -> UUID?) -> Bool {
            let manualTitle: String?
            if let draft {
                guard originalTitle != nil, let normalized = SubtitleCatalogLookup.normalizedManualTitle(draft) else { return false }
                manualTitle = normalized
            } else {
                manualTitle = editedTitle
            }
            guard let request = start(manualTitle) else { return false }
            editedTitle = manualTitle
            search = request
            return true
        }

        func ownsSearch(_ request: UUID?, active: UUID?) -> Bool {
            request != nil && search == request && active == request
        }

        func ownsDownload(_ request: UUID?, active: UUID?) -> Bool {
            request != nil && download == request && active == request
        }
    }
}
#endif
