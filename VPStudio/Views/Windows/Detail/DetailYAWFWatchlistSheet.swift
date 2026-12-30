import SwiftUI

@MainActor
@Observable
final class DetailYAWFWatchlistEditor {
    enum Phase: Equatable {
        case loading, ready(YAWFWatchlistTitle), saving(YAWFWatchlistTitle), failed(String)
    }

    private(set) var phase: Phase = .loading
    @ObservationIgnored private var operation = UUID()

    func load(read: () async throws -> YAWFWatchlistTitle) async {
        guard !Task.isCancelled else { return }
        if case .saving = phase { return }
        let id = UUID()
        operation = id
        phase = .loading
        do {
            let target = try await read()
            guard operation == id, !Task.isCancelled else { return }
            phase = .ready(target)
        } catch {
            guard operation == id, !Task.isCancelled else { return }
            phase = .failed((error as? YAWFWatchlistError)?.localizedDescription
                ?? YAWFWatchlistError.unavailable.localizedDescription)
        }
    }

    func commit(_ target: YAWFWatchlistTitle, write: () async throws -> YAWFWatchlistTitle) async {
        guard !Task.isCancelled, phase == .ready(target), target.edit != nil else { return }
        let id = UUID()
        operation = id
        phase = .saving(target)
        do {
            let updated = try await write()
            guard operation == id, !Task.isCancelled else { return }
            phase = .ready(updated)
        } catch {
            guard operation == id, !Task.isCancelled else { return }
            // Even an uncertain result needs a fresh read, not a replay.
            phase = .failed((error as? YAWFWatchlistError)?.localizedDescription
                ?? YAWFWatchlistError.unconfirmed.localizedDescription)
        }
    }

    func retire() {
        operation = UUID()
        phase = .loading
    }
}

struct DetailYAWFWatchlistSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let selected: MediaPreview
    @State private var editor = DetailYAWFWatchlistEditor()
    @State private var readID = UUID()
    @State private var write: Task<Void, Never>?
    @VPConfirmation private var removal: YAWFWatchlistTitle?

    var body: some View {
        NavigationStack {
            ScrollView {
                DetailYAWFWatchlistPanel(selection: selected, phase: editor.phase, retry: {
                    readID = UUID()
                }, edit: { target in
                    if case .saved = target.membership { removal = target }
                    else { commit(target) }
                })
                .frame(maxWidth: 540)
                .padding(VPSpace.roomy)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("YAWF Watchlist")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done", action: close).buttonStyle(VPBarButtonStyle(isText: true)) }
            }
            .task(id: readID) {
                guard !appState.isResettingAllData, !appState.isSwitchingYAWFViewingProfile else { return }
                await editor.load { try await appState.yawfStreamClient.serverWatchlistTitle(selected) }
            }
            .vpConfirmationReplay($removal)
            .alert("Remove from YAWF Watchlist?", isPresented: $removal.presentation, presenting: removal) { target in
                Button("Remove", role: .destructive) { commit(target) }
                Button("Cancel", role: .cancel) {}
            } message: { target in
                Text("“\(target.title.title)” will be removed from \(target.list.identity.displayName)’s server Watchlist. Your on-device list won’t change.")
            }
        }
        .onDisappear { retire() }
    }

    private func commit(_ target: YAWFWatchlistTitle) {
        guard write == nil, !appState.isResettingAllData, !appState.isSwitchingYAWFViewingProfile,
              editor.phase == .ready(target), target.edit != nil else { return }
        removal = nil
        write = Task { @MainActor in
            await editor.commit(target) {
                try await appState.yawfStreamClient.editServerWatchlistTitle(target)
            }
            if !Task.isCancelled { write = nil }
        }
    }

    private func retire() {
        removal = nil
        editor.retire()
        write?.cancel()
        write = nil
    }

    private func close() {
        retire()
        dismiss()
    }
}

struct DetailYAWFWatchlistPanel: View {
    let selection: MediaPreview
    let phase: DetailYAWFWatchlistEditor.Phase
    let retry: () -> Void
    let edit: (YAWFWatchlistTitle) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            switch phase {
            case .loading:
                heading(selection.title)
                ProgressView("Checking this title’s server Watchlist…")
            case .failed(let message):
                heading(selection.title)
                Label(message, systemImage: "exclamationmark.circle")
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Reload Watchlist", systemImage: "arrow.clockwise", action: retry)
                    .buttonStyle(VPButtonStyle(kind: .primary))
            case .ready(let target), .saving(let target):
                heading(target.title.title)
                Label("\(target.list.identity.displayName) · \(target.list.serverName)", systemImage: "person.crop.circle")
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                switch target.membership {
                case .notSaved: Text("Not saved on this profile.")
                case .saved: Text("Saved to this profile’s Watchlist.")
                case .unverified: Text("A saved entry couldn’t be matched to this title. Review it in Library → YAWF Watchlist.")
                }
                if case .saving = phase {
                    ProgressView("Confirming the server change…")
                } else if !target.list.canEdit {
                    Text("This profile can view the Watchlist but can’t change it here.")
                } else if target.edit != nil {
                    editButton(target)
                }
            }
            Text("Changes here do not affect the Watchlist on this device.")
                .font(VPFont.caption)
                .foregroundStyle(VPColor.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func heading(_ title: String) -> some View {
        Text(title)
            .font(.title2.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func editButton(_ target: YAWFWatchlistTitle) -> some View {
        let isSaved = if case .saved = target.membership { true } else { false }
        return Button { edit(target) } label: {
            Label(isSaved ? "Remove…" : "Save to YAWF", systemImage: isSaved ? "bookmark.slash" : "bookmark.badge.plus")
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(VPButtonStyle(kind: isSaved ? .secondary : .primary))
        .accessibilityLabel(isSaved ? "Remove from YAWF Watchlist" : "Save to YAWF Watchlist")
        .accessibilityIdentifier("detail.yawfWatchlist.edit")
    }
}
