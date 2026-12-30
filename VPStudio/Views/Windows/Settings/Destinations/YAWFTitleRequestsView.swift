import SwiftUI

@MainActor
@Observable
final class YAWFTitleRequestsModel {
    enum Load: Equatable {
        case loading, loaded([YAWFTitleRequest]), failed(String)
    }

    struct Decision: Identifiable, Equatable {
        let id = UUID()
        let request: YAWFTitleRequest
        let approve: Bool
    }

    private(set) var canReview = false
    private(set) var household: Load = .loading
    private(set) var queue: Load = .loading
    private(set) var decision: Decision?
    private(set) var notice: SettingsInlineNotice?
    @ObservationIgnored private var generation = UUID()

    struct Client {
        let household: @Sendable () async throws -> [YAWFTitleRequest]
        let canReview: @Sendable () async throws -> Bool
        let queue: @Sendable (YAWFTitleRequest.Status) async throws -> [YAWFTitleRequest]
        let decide: @Sendable (YAWFTitleRequest, Bool, String?) async throws -> Void
    }

    func load(status: YAWFTitleRequest.Status, client: Client) async {
        let id = UUID()
        generation = id
        household = .loading
        queue = .loading
        let review = (try? await client.canReview()) ?? false
        guard generation == id, !Task.isCancelled else { return }
        canReview = review
        do {
            let rows = try await client.household()
            guard generation == id, !Task.isCancelled else { return }
            household = .loaded(rows)
        } catch {
            guard generation == id, !Task.isCancelled else { return }
            household = .failed(Self.message(error))
        }
        guard review else { return }
        await reloadQueue(status: status, client: client, generation: id)
    }

    func reloadQueue(status: YAWFTitleRequest.Status, client: Client) async {
        let id = UUID()
        generation = id
        queue = .loading
        await reloadQueue(status: status, client: client, generation: id)
    }

    private func reloadQueue(status: YAWFTitleRequest.Status, client: Client, generation id: UUID) async {
        do {
            let rows = try await client.queue(status)
            guard generation == id, !Task.isCancelled else { return }
            queue = .loaded(rows)
        } catch {
            guard generation == id, !Task.isCancelled else { return }
            queue = .failed(Self.message(error))
        }
    }

    /// Runs one decision at a time, then reloads both lists from the server.
    func decide(_ request: YAWFTitleRequest, approve: Bool, reason: String?, status: YAWFTitleRequest.Status,
                client: Client) async {
        guard decision == nil, canReview, request.status == .pending,
              case .loaded(let rows) = queue, rows.contains(request) else { return }
        let current = Decision(request: request, approve: approve)
        decision = current
        notice = nil
        defer { if decision == current { decision = nil } }
        do {
            try await client.decide(request, approve, reason)
            guard !Task.isCancelled else { return }
            notice = .success(approve ? "Approved “\(request.title)”." : "Declined “\(request.title)”.")
        } catch {
            guard !Task.isCancelled else { return }
            notice = .warning(Self.message(error))
        }
        await load(status: status, client: client)
    }

    func invalidate() {
        generation = UUID()
        household = .loading
        queue = .loading
        decision = nil
        notice = nil
        canReview = false
    }

    static func message(_ error: any Error) -> String {
        if let error = error as? YAWFTitleRequestError { return error.localizedDescription }
        switch error {
        case YAWFCatalogError.sessionExpired: return "Your YAWF sign-in expired. Sign in again in YAWF Stream settings."
        case YAWFCatalogError.connectionChanged: return "The YAWF connection changed. Refresh to load this server’s requests."
        case YAWFCatalogError.accessDenied: return "This profile can’t read household requests."
        default: return YAWFTitleRequestError.unavailable.localizedDescription
        }
    }
}

struct YAWFRequestStatusFilter: View {
    @Binding var status: YAWFTitleRequest.Status

    var body: some View {
        GlassPillPicker(options: YAWFTitleRequest.Status.allCases, selection: $status, label: { $0.label })
            // The label names the group. Without a group it took the place of each button's own name.
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Request status")
    }
}

/// Settings → YAWF Stream → Household Requests.
struct YAWFTitleRequestsView: View {
    @Environment(AppState.self) private var appState
    @State private var model = YAWFTitleRequestsModel()
    @State private var status: YAWFTitleRequest.Status = .pending
    @State private var revision = 0
    @VPConfirmation private var declining: YAWFTitleRequest?
    @State private var declineReason = ""
    @State private var openedTitle: MediaPreview?

    private var client: YAWFTitleRequestsModel.Client {
        let server = appState.yawfStreamClient
        return .init(household: { try await server.householdRequestedTitles() },
                     canReview: { try await server.titleRequestReviewAvailable() },
                     queue: { try await server.reviewTitleRequests($0) },
                     decide: { try await server.decideTitleRequest($0, approve: $1, reason: $2) })
    }

    var body: some View {
        VPPageShell(title: "Household Requests",
                    subtitle: "Titles people in your household asked your YAWF server to add.",
                    suppressesBackgroundMaterial: true) {
            if let notice = model.notice { SettingsNoticeBanner(notice: notice) }
            if model.canReview { review }
            approved
        }
        .navigationTitle("")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh", systemImage: "arrow.clockwise") { revision &+= 1 }.buttonStyle(VPBarButtonStyle())
                    .disabled(model.decision != nil)
            }
        }
        .task(id: revision) {
            guard !appState.isResettingAllData else { model.invalidate(); return }
            await model.load(status: status, client: client)
        }
        .onChange(of: status) { _, value in
            Task { await model.reloadQueue(status: value, client: client) }
        }
        .vpConfirmationReplay($declining)
        .alert("Decline this request?", isPresented: $declining.presentation, presenting: declining) { request in
            TextField("Reason (optional)", text: $declineReason)
            Button("Decline", role: .destructive) { decide(request, approve: false) }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            Text("\(request.requestedByDisplayName ?? "The requester") will see that “\(request.title)” was declined.")
        }
        .sheet(item: $openedTitle) { title in
            NavigationStack {
                DetailView(preview: title, onBack: { openedTitle = nil })
            }
            .environment(appState)
        }
        .onReceive(NotificationCenter.default.publisher(for: .yawfCatalogConnectionDidChange)) { _ in
            model.invalidate()
            revision &+= 1
        }
        .onDisappear { model.invalidate() }
    }

    private var review: some View {
        VPSettingsSection(title: "Review", systemImage: "checklist",
                          footnote: "Owners and admins see up to 100 requests in each list. Approving adds the title to every household member’s Requested shelf; it doesn’t download or cache anything.") {
            YAWFRequestStatusFilter(status: $status)
            switch model.queue {
            case .loading: ProgressView("Loading requests…")
            case .failed(let message): Label(message, systemImage: "exclamationmark.circle").foregroundStyle(VPColor.textSecondary)
            case .loaded(let rows):
                if rows.isEmpty {
                    Text(status == .pending ? "Nothing is waiting for review." : "No \(status.label.lowercased()) requests.")
                        .foregroundStyle(VPColor.textSecondary)
                }
                LazyVStack(alignment: .leading, spacing: VPSpace.normal) {
                    ForEach(rows) { request in
                        requestRow(request)
                        Divider().overlay(VPColor.specularDim)
                    }
                }
            }
        }
    }

    private var approved: some View {
        VPSettingsSection(title: "Requested by Your Household", systemImage: "tray.full",
                          footnote: "Approved titles, newest first. Open one to choose a version and play it.") {
            switch model.household {
            case .loading: ProgressView("Loading approved titles…")
            case .failed(let message): Label(message, systemImage: "exclamationmark.circle").foregroundStyle(VPColor.textSecondary)
            case .loaded(let rows):
                if rows.isEmpty {
                    Text("No approved requests yet. Ask for a title from its page: YAWF Stream → Request This Title.")
                        .foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                LazyVStack(alignment: .leading, spacing: VPSpace.normal) {
                    ForEach(rows) { request in
                        requestRow(request)
                        Divider().overlay(VPColor.specularDim)
                    }
                }
            }
        }
    }

    private func requestRow(_ request: YAWFTitleRequest) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: VPSpace.micro) {
                    Text(request.media.map { $0.year.map { "\(request.title) (\(String($0)))" } ?? request.title } ?? request.title)
                        .font(VPFont.rowTitle).foregroundStyle(VPColor.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(Self.detail(request)).font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let reason = request.decisionReason, !reason.isEmpty {
                        Text("Reason: \(reason)").font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: VPSpace.normal)
                if let media = request.media {
                    Button("Open", systemImage: "chevron.forward") { openedTitle = media }
                        .labelStyle(.titleAndIcon)
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                        .frame(minHeight: VPSpace.minTapTarget)
                        .accessibilityLabel("Open \(request.title)")
                }
            }
            if model.canReview, request.status == .pending, case .loaded(let rows) = model.queue, rows.contains(request) {
                if model.decision?.request == request {
                    ProgressView(model.decision?.approve == true ? "Approving…" : "Declining…")
                } else {
                    HStack {
                        Button("Approve", systemImage: "checkmark") { decide(request, approve: true) }
                            .buttonStyle(VPButtonStyle(kind: .primary))
                            .accessibilityIdentifier("yawf.requests.approve")
                        Button("Decline…", systemImage: "xmark") { declineReason = ""; declining = request }
                            .buttonStyle(VPButtonStyle(kind: .secondary))
                            .accessibilityIdentifier("yawf.requests.decline")
                    }
                    .frame(minHeight: VPSpace.minTapTarget)
                    .disabled(model.decision != nil)
                }
            }
        }
    }

    private func decide(_ request: YAWFTitleRequest, approve: Bool) {
        let reason = approve ? nil : declineReason
        declining = nil
        Task { await model.decide(request, approve: approve, reason: reason, status: status, client: client) }
    }

    static func detail(_ request: YAWFTitleRequest) -> String {
        func date(_ value: String?) -> String? {
            YAWFServerReportPolicy.date(value)?.formatted(date: .abbreviated, time: .omitted)
        }
        var parts: [String] = []
        if let who = request.requestedByDisplayName { parts.append("Requested by \(who)") } else { parts.append("Requested") }
        if let when = date(request.requestedAt) { parts[parts.count - 1] += " on \(when)" }
        switch request.status {
        case .pending: break
        case .approved, .denied:
            var decided = request.status == .approved ? "Approved" : "Declined"
            if let who = request.decidedByDisplayName { decided += " by \(who)" }
            if let when = date(request.decidedAt) { decided += " on \(when)" }
            parts.append(decided)
        }
        return parts.joined(separator: " · ")
    }
}

extension YAWFTitleRequest.Status: CustomStringConvertible {
    var description: String { label }
}
