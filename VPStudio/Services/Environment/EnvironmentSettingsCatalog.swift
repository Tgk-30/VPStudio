import Foundation
import Observation

@MainActor @Observable
final class EnvironmentSettingsCatalog {
    enum Status: Equatable {
        case checking, confirmed, unavailable
    }

    private(set) var assets: [EnvironmentAsset]
    private(set) var status: Status
    private(set) var isRefreshing = false
    @ObservationIgnored private var revision: UInt64 = 0

    init(confirmedAssets: [EnvironmentAsset]? = nil) {
        assets = confirmedAssets ?? []
        status = confirmedAssets == nil ? .checking : .confirmed
    }

    var acceptsSelectionAndDeletion: Bool { status == .confirmed }
    var hasConfirmedNoImports: Bool {
        status == .confirmed && !assets.contains { $0.sourceType == .imported }
    }

    func recordCommittedImport(_ asset: EnvironmentAsset) {
        // A successful write can be shown even if the subsequent list read
        // fails. It doesn't confirm that the rest of the library is current.
        if let index = assets.firstIndex(where: { $0.id == asset.id }) {
            assets[index] = asset
        } else {
            assets.append(asset)
        }
    }

    func refresh(read: () async throws -> [EnvironmentAsset], ownsLoad: () -> Bool,
                 reconcile: ([EnvironmentAsset]) -> Void) async {
        guard !Task.isCancelled, ownsLoad() else { return }
        revision &+= 1
        let request = revision
        isRefreshing = true
        defer { if revision == request { isRefreshing = false } }

        do {
            let latest = try await read()
            guard !Task.isCancelled, revision == request, ownsLoad() else { return }
            assets = latest
            status = .confirmed
            reconcile(latest)
        } catch is CancellationError {
            // Cancellation cannot make a saved room disappear.
        } catch {
            guard !Task.isCancelled, revision == request, ownsLoad() else { return }
            status = .unavailable
        }
    }

    func cancelRefresh() {
        revision &+= 1
        isRefreshing = false
    }

    func reset() {
        cancelRefresh()
        assets = []
        status = .checking
    }
}
