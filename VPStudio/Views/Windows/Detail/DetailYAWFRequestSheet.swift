import SwiftUI

/// Title page → YAWF Stream → Request This Title. Sends one household request
/// to the server's owners and admins. Never resends after an unknown result.
struct DetailYAWFRequestSheet: View {
    enum Phase: Equatable {
        case ready, sending, sent, already, failed(String)
    }

    @Environment(AppState.self) private var appState
    let selected: MediaPreview
    @State private var phase: Phase = .ready
    @State private var work: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            ScrollView {
                DetailYAWFRequestPanel(title: selected.title, phase: phase, send: send)
                    .frame(maxWidth: 540)
                    .padding(VPSpace.roomy)
                    .frame(maxWidth: .infinity)
            }
            .navigationTitle("Request Title")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    VPDismissButton("Done") { dismiss in work?.cancel(); dismiss() }.buttonStyle(VPBarButtonStyle(isText: true))
                }
            }
        }
        .onDisappear { work?.cancel() }
    }

    private func send() {
        guard work == nil, phase == .ready || Self.canRetry(phase), !appState.isResettingAllData,
              !appState.isSwitchingYAWFViewingProfile else { return }
        phase = .sending
        work = Task { @MainActor in
            defer { work = nil }
            do {
                let outcome = try await appState.yawfStreamClient.requestServerTitle(selected)
                guard !Task.isCancelled else { return }
                switch outcome {
                case .sent: phase = .sent
                case .alreadyRequested: phase = .already
                }
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed(Self.message(error))
            }
        }
    }

    /// A refused or unmatched request can be tried again. An unconfirmed one
    /// may already exist on the server, so it isn't offered again here.
    static func canRetry(_ phase: Phase) -> Bool {
        guard case .failed(let message) = phase else { return false }
        return message != YAWFTitleRequestError.unconfirmed.localizedDescription
    }

    static func message(_ error: any Error) -> String {
        if let error = error as? YAWFTitleRequestError { return error.localizedDescription }
        switch error {
        case YAWFCatalogError.sessionExpired: return "Your YAWF sign-in expired. Sign in again in Settings."
        case YAWFCatalogError.connectionChanged: return "The YAWF connection changed. Close this sheet and try again."
        case YAWFCatalogError.accessDenied: return "This profile can’t send requests on your YAWF server."
        default: return "Couldn’t reach your YAWF server. Check the connection and try again."
        }
    }
}

struct DetailYAWFRequestPanel: View {
    let title: String
    let phase: DetailYAWFRequestSheet.Phase
    let send: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            Text(title)
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
            Text("Ask the owners and admins of your YAWF server to add this title. Once approved, it appears for everyone in your household under Library → Requested.")
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            switch phase {
            case .ready:
                button("Request This Title", icon: "tray.and.arrow.up")
            case .sending:
                ProgressView("Sending your request…")
            case .sent:
                Label("Request sent", systemImage: "checkmark.circle.fill")
                    .font(VPFont.rowTitle)
                    .accessibilityIdentifier("detail.yawfRequest.sent")
            case .already:
                Label("You’ve already requested this title.", systemImage: "checkmark.circle")
                    .font(VPFont.rowTitle)
                    .accessibilityIdentifier("detail.yawfRequest.already")
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.circle")
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("detail.yawfRequest.failed")
                if DetailYAWFRequestSheet.canRetry(phase) {
                    button("Try Again", icon: "arrow.clockwise")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func button(_ label: String, icon: String) -> some View {
        Button(action: send) {
            Label(label, systemImage: icon).fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(VPButtonStyle(kind: .primary))
        .accessibilityIdentifier("detail.yawfRequest.send")
    }
}
