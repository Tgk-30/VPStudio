import SwiftUI

enum YAWFServerReportTab: String, CaseIterable, Identifiable {
    case overview = "Overview", usage = "Data Usage", streams = "Open Streams", sessions = "Sign-ins", audit = "Activity"
    var id: Self { self }
}

struct YAWFServerOverviewView: View {
    @Environment(AppState.self) private var appState
    @State private var model = YAWFServerOverviewModel()
    @State private var tab: YAWFServerReportTab = .overview
    @State private var days = 30
    @State private var revision = 0
    @State private var didRunQA = false
    @VPConfirmation private var signOutConfirmation: YAWFOtherSignIn?
    @VPConfirmation private var streamToStop: YAWFServerOpenStreams.Stream?
    @State private var stoppingStreamID: String?
    @State private var streamNotice: SettingsInlineNotice?

    private var loadIdentity: String { "\(days)-\(revision)" }

    var body: some View {
        ScrollViewReader { proxy in
            VPPageShell(title: "Server Activity",
                subtitle: "Reports and account sign-ins from your saved YAWF Stream connection.", suppressesBackgroundMaterial: true) {
                Color.clear.frame(height: 1).id("server-report-top")
                if let error = model.error {
                    SettingsNoticeBanner(notice: .warning(error))
                    Button("Try Again", systemImage: "arrow.clockwise", action: requestRefresh)
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                }
                if let snapshot = model.overview {
                    identity(snapshot)
                    if model.error != nil || snapshot.days != days {
                        Text("Showing the last successful \(snapshot.days)-day report. It is not a live status.")
                            .font(VPFont.captionEmph).foregroundStyle(.orange)
                    }
                    VPPicker("Report", selection: $tab) {
                        ForEach(YAWFServerReportTab.allCases) { value in Text(value.rawValue).tag(value) }
                    }
                    .pickerStyle(.menu)
                    .accessibilityHint("Choose overview, data usage, open streams, sign-ins, or activity.")
                    report(snapshot)
                } else if model.isLoading {
                    ProgressView("Loading server reports…")
                        .frame(maxWidth: .infinity, minHeight: 180)
                } else if model.error != nil {
                    Text("Enable and save a connection in YAWF Stream settings, then return here. Two-factor sign-in is available there.")
                        .font(VPFont.body).foregroundStyle(VPColor.textSecondary)
                }
                Color.clear.frame(height: 1).id("server-report-bottom")
            }
            .navigationTitle("")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button(action: requestRefresh) {
                        if model.isLoading { ProgressView().accessibilityLabel("Refreshing server reports") }
                        else { Label("Refresh", systemImage: "arrow.clockwise") }
                    }.buttonStyle(VPBarButtonStyle())
                    .accessibilityLabel(model.isLoading ? "Refreshing server reports" : "Refresh server reports")
                    .disabled(model.isLoading || model.signOutRequest != nil)
                }
            }
            .vpConfirmationReplay($signOutConfirmation)
            .alert("Sign out this device?", isPresented: $signOutConfirmation.presentation, presenting: signOutConfirmation) { target in
                Button("Sign Out Device", role: .destructive) { model.requestSignOut(target) }
                Button("Cancel", role: .cancel) {}
            } message: { target in
                Text("This will end the YAWF sign-in for \(target.session.deviceLabel), started \(date(target.session.createdAt)). This connection stays signed in.")
            }
            .vpConfirmationReplay($streamToStop)
            .alert("Stop this stream?", isPresented: $streamToStop.presentation, presenting: streamToStop) { stream in
                Button("Stop Access", role: .destructive) { stop(stream) }
                Button("Cancel", role: .cancel) {}
            } message: { stream in
                Text("\(stream.displayName) won’t be able to keep loading “\(stream.title ?? "this stream")” from this link. They can start it again from the title.")
            }
            .task(id: model.signOutRequest?.id) {
                guard !appState.isResettingAllData, let request = model.signOutRequest else { return }
                let client = appState.yawfStreamClient
                await model.performSignOut(request, days: days, signOut: { try await client.signOutOtherDevice($0) },
                    reload: { try await client.serverOverview(days: $0) })
            }
            .task(id: loadIdentity) {
                guard !appState.isResettingAllData else { model.invalidate(); return }
                #if DEBUG && targetEnvironment(simulator)
                if FunctionalSimulatorQA.isEnabled, ProcessInfo.processInfo.environment["VPSTUDIO_QA_SERVER_OVERVIEW"] == "1" {
                    guard await qaHasOwnedOrigin() else {
                        await model.refresh(days: days) { _ in throw YAWFStreamError.invalidServerURL }
                        return
                    }
                }
                #endif
                let client = appState.yawfStreamClient
                await model.refresh(days: days) { try await client.serverOverview(days: $0) }
            }
            .task { await runQAIfRequested(using: proxy) }
            .onReceive(NotificationCenter.default.publisher(for: .settingsDidChange)) { _ in
                signOutConfirmation = nil
                model.invalidate()
                revision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: .yawfCatalogConnectionDidChange)) { _ in
                signOutConfirmation = nil
                model.invalidate()
                if !appState.isSwitchingYAWFViewingProfile { revision &+= 1 }
            }
            .onReceive(NotificationCenter.default.publisher(for: .appWillResetAllData)) { _ in
                signOutConfirmation = nil
                model.invalidate()
                revision &+= 1
            }
            .onDisappear { model.invalidate() }
        }
    }

    private func requestRefresh() { revision &+= 1 }

    private func stop(_ stream: YAWFServerOpenStreams.Stream) {
        guard stoppingStreamID == nil, !appState.isResettingAllData else { return }
        streamToStop = nil
        streamNotice = nil
        stoppingStreamID = stream.id
        let client = appState.yawfStreamClient
        Task { @MainActor in
            defer { stoppingStreamID = nil }
            do {
                try await client.revokeServerStream(stream)
                streamNotice = .success("Stopped access to “\(stream.title ?? "this stream")”.")
            } catch {
                streamNotice = .warning((error as? YAWFStreamRevocationError ?? .unconfirmed).localizedDescription)
            }
            requestRefresh()
        }
    }

    private func identity(_ snapshot: YAWFServerOverview) -> some View {
        HStack(alignment: .top, spacing: VPSpace.normal) {
            Image(systemName: "person.crop.circle")
                .font(.title2).foregroundStyle(.indigo).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: VPSpace.micro) {
                Text("\(snapshot.identity.displayName) · \(snapshot.identity.role.label)")
                    .font(VPFont.rowTitle).foregroundStyle(VPColor.textPrimary)
                Text("\(snapshot.serverName) · \(snapshot.identity.username)")
                    .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                if let updatedAt = model.updatedAt {
                    Text("\(model.isLoading ? "Refreshing · previous update" : "Updated") \(updatedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func report(_ snapshot: YAWFServerOverview) -> some View {
        switch tab {
        case .overview: health(snapshot.health)
        case .usage: usage(snapshot.usage, days: snapshot.days, isAdmin: snapshot.identity.role.canAdminister)
        case .streams: streams(snapshot.openStreams, canStop: snapshot.identity.role.canAdminister)
        case .sessions: sessions(snapshot)
        case .audit: audit(snapshot.audit)
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Text(title).font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
            Text(value).font(VPFont.rowTitle).foregroundStyle(VPColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func unavailable(_ issue: YAWFServerReportIssue) -> some View {
        Label(issue.message, systemImage: issue == .administratorRequired ? "lock.shield" : "info.circle")
            .font(VPFont.body).foregroundStyle(VPColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .binary)
    }

    private func date(_ value: String?, missing: String = "Not reported") -> String {
        YAWFServerReportPolicy.date(value)?.formatted(date: .abbreviated, time: .shortened) ?? missing
    }

    @ViewBuilder private func health(_ panel: YAWFServerPanel<YAWFServerHealth>) -> some View {
        VPSettingsSection(title: "Server Overview", systemImage: "server.rack",
            footnote: "A configuration report, not a test of streaming providers or playback. Error counts cover stream sessions created in the last 24 hours.") {
            switch panel {
            case .unavailable(let issue): unavailable(issue)
            case .available(let value):
                Label(value.ok && !value.setupRequired ? "Server responded" : "Server needs attention",
                    systemImage: value.ok && !value.setupRequired ? "network" : "exclamationmark.triangle")
                    .font(VPFont.rowTitle)
                if value.setupRequired { Text("The server reports that owner setup is required.").foregroundStyle(.orange) }
                if !value.warnings.isEmpty {
                    Label("\(value.warnings.count) configuration warnings", systemImage: "exclamationmark.triangle")
                        .font(VPFont.captionEmph).foregroundStyle(.orange)
                }
                if let version = value.versionSummary {
                    row("Server version", version)
                }
                if let updater = value.updaterSummary {
                    row("Server updates", updater)
                }
                row("Accounts · profiles", "\(value.counts.users) · \(value.counts.profiles)")
                row("Active sign-ins · open stream sessions", "\(value.counts.activeSessions) · \(value.counts.activeStreamSessions)")
                row("Recent stream errors", value.counts.recentStreamErrors.formatted())
                if !value.warnings.isEmpty {
                    DisclosureGroup("Security & setup warnings") {
                        ForEach(Array(value.warnings.enumerated()), id: \.offset) { _, warning in
                            SettingsNoticeBanner(notice: .warning(warning))
                        }
                    }
                }
                DisclosureGroup("Configuration details") {
                    row("Secure cookies", value.config.cookieSecure ? "Enabled" : "Disabled")
                    row("Same-site cookie policy", value.config.cookieSameSite)
                    row("Trusted reverse proxy", value.config.trustProxy ? "Enabled" : "Disabled")
                    row("Cross-origin access configured", value.config.corsConfigured ? "Yes" : "No")
                    row("Raw stream URLs", value.config.rawStreamUrlsEnabled ? "Enabled" : "Disabled")
                    row("Hosted web app", value.config.webDistConfigured ? "Configured" : "API only")
                    row("Sign-in lifetime", "\(value.config.sessionTtlSeconds.formatted()) seconds")
                    row("Credentials · active invites", "\(value.counts.credentials) · \(value.counts.activeInvites)")
                    row("Audit entries (up to 10,000)", value.counts.auditEvents.formatted())
                    row("Server time", date(value.serverTime))
                }
            }
        }
    }

    @ViewBuilder private func usage(_ panel: YAWFServerPanel<YAWFServerUsage>, days reportedDays: Int, isAdmin: Bool) -> some View {
        VPSettingsSection(title: isAdmin ? "Household Data Usage" : "Profile Data Usage", systemImage: "chart.bar",
            footnote: "Counts data served by the server, including repeated range requests. Budgets always cover a rolling 30 days and are informational, not playback limits.") {
            VPPicker("Report period", selection: $days) {
                ForEach([7, 30, 90], id: \.self) { Text("\($0) days").tag($0) }
            }
            .pickerStyle(.menu)
            .disabled(model.signOutRequest != nil)
            switch panel {
            case .unavailable(let issue): unavailable(issue)
            case .available(let value):
                row("Data served · last \(reportedDays) days", bytes(value.totalBytes))
                row("Stream sessions", value.streamCount.formatted())
                row("Last transfer", date(value.lastAccessedAt))
                if let profiles = value.profiles {
                    if profiles.isEmpty { Text("No profile usage reported for this period.").font(VPFont.body) }
                    LazyVStack(alignment: .leading, spacing: VPSpace.normal) {
                        ForEach(profiles) { profile in
                            VStack(alignment: .leading, spacing: VPSpace.tight) {
                                row(profile.displayName, "\(bytes(profile.totalBytes)) · \(profile.streamCount.formatted()) stream sessions")
                                if YAWFServerReportPolicy.canCompareMonthlyBudget(reportDays: reportedDays, isHousehold: true) {
                                    budget(cap: profile.bandwidthCapBytes, used: profile.bandwidthUsageBytes, status: profile.bandwidthStatus)
                                }
                            }
                            Divider().overlay(VPColor.specularDim)
                        }
                    }
                    if !YAWFServerReportPolicy.canCompareMonthlyBudget(reportDays: reportedDays, isHousehold: true) {
                        Text("Choose the 30-day report to compare profile budgets.")
                            .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                    }
                } else {
                    budget(cap: value.bandwidthCapBytes, used: value.bandwidthUsageBytes, status: value.bandwidthStatus)
                    if let sessions = value.sessions {
                        if sessions.isEmpty { Text("No stream sessions reported for this period.").font(VPFont.body) }
                        LazyVStack(alignment: .leading, spacing: VPSpace.normal) {
                            ForEach(sessions) { session in
                                row(session.title ?? "Untitled stream", "\(bytes(session.bytesServed)) · \(date(session.createdAt))")
                            }
                        }
                        Text("Latest \(sessions.count) sessions, up to 50.").font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                    } else { Text("This server did not include a detailed usage breakdown.").font(VPFont.caption) }
                }
            }
        }
    }

    @ViewBuilder private func budget(cap: Int64?, used: Int64?, status: String?) -> some View {
        if let used {
            VStack(alignment: .leading, spacing: VPSpace.micro) {
                Text(cap.map { "30-day budget: \(bytes(used)) of \(bytes($0))" } ?? "30-day usage: \(bytes(used)) · no budget set")
                    .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                if let cap, cap > 0 {
                    ProgressView(value: min(1, Double(used) / Double(cap)))
                        .accessibilityLabel("Rolling 30-day data budget")
                        .accessibilityValue("\(bytes(used)) used of \(bytes(cap))")
                }
                if status == "over" || status == "approaching" {
                    Text(status == "over" ? "Over the informational budget" : "Approaching the informational budget")
                        .font(VPFont.captionEmph).foregroundStyle(.orange)
                }
            }
        } else { Text("30-day budget details not reported.").font(VPFont.caption).foregroundStyle(VPColor.textSecondary) }
    }

    @ViewBuilder private func streams(_ panel: YAWFServerPanel<YAWFServerOpenStreams>, canStop: Bool) -> some View {
        VPSettingsSection(title: "Open Streams", systemImage: "play.rectangle",
            footnote: canStop
                ? "Up to 100 unexpired, incomplete server stream sessions. This is not a count of people currently watching. Stopping access blocks further requests; video a player already buffered may keep playing briefly."
                : "Up to 100 unexpired, incomplete server stream sessions. This is not a count of people currently watching.") {
            if let streamNotice { SettingsNoticeBanner(notice: streamNotice) }
            switch panel {
            case .unavailable(let issue): unavailable(issue)
            case .available(let value):
                if value.streams.isEmpty { Text("No open stream sessions reported.").font(VPFont.body) }
                LazyVStack(alignment: .leading, spacing: VPSpace.normal) {
                    ForEach(value.streams) { stream in
                        VStack(alignment: .leading, spacing: VPSpace.tight) {
                            row(stream.title ?? "Untitled stream", "\(stream.displayName) · \(bytes(stream.bytesServed))")
                            Text("Last transfer: \(date(stream.lastAccessedAt)) · expires \(date(stream.expiresAt))")
                                .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                            if let status = stream.lastStatus { Text("Last response: HTTP \(status)").font(VPFont.caption) }
                            if canStop {
                                if stoppingStreamID == stream.id {
                                    ProgressView("Stopping access…")
                                } else {
                                    Button("Stop Access…", systemImage: "stop.circle") { streamToStop = stream }
                                        .frame(minHeight: VPSpace.minTapTarget)
                                        .buttonStyle(VPButtonStyle(kind: .secondary))
                                        .accessibilityLabel("Stop access to \(stream.title ?? "this stream") for \(stream.displayName)")
                                        .disabled(model.isLoading || stoppingStreamID != nil || model.signOutRequest != nil)
                                        .accessibilityIdentifier("yawf.streams.stop")
                                }
                            }
                        }
                        Divider().overlay(VPColor.specularDim)
                    }
                }
            }
        }
    }

    @ViewBuilder private func sessions(_ snapshot: YAWFServerOverview) -> some View {
        VPSettingsSection(title: "Your Sign-ins", systemImage: "key",
            footnote: "Shows up to 100 recent sign-ins for your account. Device names are estimated from the sign-in information.") {
            if let notice = model.signOutNotice {
                switch notice {
                case .success(let message): SettingsNoticeBanner(notice: .success(message))
                case .warning(let message): SettingsNoticeBanner(notice: .warning(message))
                }
            }
            if let request = model.signOutRequest {
                ProgressView("Signing out \(request.target.session.deviceLabel)…")
            }
            switch snapshot.signIns {
            case .unavailable(let issue): unavailable(issue)
            case .available(let value):
                let active = value.sessions.filter(\.active)
                let ended = value.sessions.filter { !$0.active }
                if active.isEmpty { Text("No active sign-ins reported.").font(VPFont.body) }
                LazyVStack(alignment: .leading, spacing: VPSpace.normal) {
                    ForEach(active.filter(\.current) + active.filter { !$0.current }) { session in
                        VStack(alignment: .leading, spacing: VPSpace.tight) {
                            signInRow(session)
                            if let target = snapshot.otherSignIns.first(where: { $0.id == session.id }) {
                                Button("Sign Out Device…", systemImage: "rectangle.portrait.and.arrow.forward") {
                                    signOutConfirmation = target
                                }
                                .frame(minHeight: VPSpace.minTapTarget)
                                .buttonStyle(VPButtonStyle(kind: .secondary))
                                .accessibilityLabel("Sign out \(session.deviceLabel), signed in \(date(session.createdAt))")
                                .accessibilityHint("Asks for confirmation before signing out this device.")
                                .disabled(model.isLoading || model.error != nil || model.signOutRequest != nil)
                            }
                        }
                        Divider().overlay(VPColor.specularDim)
                    }
                }
                if active.contains(where: { !$0.current }) && snapshot.otherSignIns.isEmpty {
                    Text("Sign-out controls aren't available for this report. Refresh before managing devices.")
                        .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                }
                if !ended.isEmpty {
                    DisclosureGroup("Ended sign-ins (\(ended.count))") {
                        LazyVStack(alignment: .leading, spacing: VPSpace.normal) {
                            ForEach(ended) { session in
                                signInRow(session)
                                Divider().overlay(VPColor.specularDim)
                            }
                        }
                    }
                }
            }
        }
    }

    private func signInRow(_ session: YAWFServerSignIns.Session) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            row(session.current ? "This connection" : session.revokedAt != nil ? "Signed out" : session.active ? "Active device" : "Expired",
                session.deviceLabel)
            Text("Signed in \(date(session.createdAt))")
                .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
            Text(session.revokedAt != nil
                ? "Signed out \(date(session.revokedAt))"
                : "Expires \(date(session.expiresAt))")
                .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func audit(_ panel: YAWFServerPanel<YAWFServerAudit>) -> some View {
        VPSettingsSection(title: "Recent Activity", systemImage: "clock.arrow.circlepath",
            footnote: "Latest 25 server audit events. Sensitive event details and account identifiers aren't shown.") {
            switch panel {
            case .unavailable(let issue): unavailable(issue)
            case .available(let value):
                if value.events.isEmpty { Text("No recent activity reported.").font(VPFont.body) }
                LazyVStack(alignment: .leading, spacing: VPSpace.normal) {
                    ForEach(value.events) { event in
                        VStack(alignment: .leading, spacing: VPSpace.tight) {
                            row(YAWFServerActivityPresentation.title(for: event.action),
                                event.actorDisplayName ?? event.actorUsername ?? "System")
                            Text(date(event.createdAt)).font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                        }
                        Divider().overlay(VPColor.specularDim)
                    }
                }
            }
        }
    }

    private func runQAIfRequested(using proxy: ScrollViewProxy) async {
        #if DEBUG && targetEnvironment(simulator)
        guard FunctionalSimulatorQA.isEnabled,
              ProcessInfo.processInfo.environment["VPSTUDIO_QA_SERVER_OVERVIEW"] == "1", !didRunQA else { return }
        guard await qaHasOwnedOrigin() else { return }
        didRunQA = true
        guard await qaWait({ !model.isLoading && (model.overview != nil || model.error != nil) }) else { return }
        guard await qaHold("overview") else { return }
        tab = .usage
        guard await qaHold("usage30") else { return }
        proxy.scrollTo("server-report-bottom", anchor: .bottom)
        guard await qaHold("usage30-bottom") else { return }
        proxy.scrollTo("server-report-top", anchor: .top)
        days = 7
        guard await qaWait({ !model.isLoading && model.overview?.days == 7 }) else { return }
        guard await qaHold("usage7") else { return }
        tab = .sessions
        guard await qaHold("sessions") else { return }
        tab = .streams
        guard await qaHold("streams") else { return }
        tab = .audit
        guard await qaHold("audit") else { return }
        requestRefresh()
        guard await qaWait({ !model.isLoading && model.error != nil }) else { return }
        guard await qaHold("refresh-failed") else { return }
        let previous = model.updatedAt
        requestRefresh()
        guard await qaWait({ !model.isLoading && model.error == nil && model.updatedAt != previous }) else { return }
        guard await qaHold("retried") else { return }
        requestRefresh()
        guard await qaWait({ !model.isLoading && model.overview?.identity.role == .member }) else { return }
        tab = .usage
        guard await qaHold("member-usage") else { return }
        tab = .audit
        _ = await qaHold("member-audit")
        #endif
    }

    #if DEBUG && targetEnvironment(simulator)
    private func qaHasOwnedOrigin() async -> Bool {
        guard let raw = try? await appState.settingsManager.getString(key: SettingsKeys.yawfStreamBaseURL),
              let url = URL(string: raw), url.scheme == "http", url.host == "127.0.0.1", url.port != nil,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path.isEmpty || url.path == "/" else { return false }
        return true
    }

    private func qaWait(_ predicate: () -> Bool) async -> Bool {
        for _ in 0..<600 {
            guard !Task.isCancelled else { return false }
            if predicate() { return true }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
        }
        return false
    }

    private func qaHold(_ state: String) async -> Bool {
        let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("VPStudio")
        let id = UUID().uuidString
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let value: [String: Any] = ["state": state, "stageID": id, "pid": ProcessInfo.processInfo.processIdentifier,
                "tab": tab.rawValue, "requestedDays": days, "reportedDays": model.overview?.days ?? 0,
                "role": model.overview?.identity.role.rawValue ?? "none", "loading": model.isLoading,
                "error": model.error ?? ""]
            try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]).write(
                to: root.appendingPathComponent("server-overview-qa.json"), options: .atomic)
            for _ in 0..<900 {
                guard !Task.isCancelled else { return false }
                if let data = try? Data(contentsOf: root.appendingPathComponent("server-overview-qa-ack.json")),
                   let ack = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   ack["stageID"] as? String == id, ack["pid"] as? Int32 == ProcessInfo.processInfo.processIdentifier { return true }
                try await Task.sleep(for: .milliseconds(100))
            }
        } catch { return false }
        return false
    }
    #endif
}
