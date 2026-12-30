import SwiftUI

struct YAWFServerWebsiteView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openURL) private var openURL
    @State private var model = YAWFServerWebsiteModel()
    @State private var reloadID = UUID()
    @State private var openTask: Task<Void, Never>?

    var body: some View {
        VPPageShell(title: "Server Website",
            subtitle: "Open or share the website for your saved YAWF Stream server.",
            suppressesBackgroundMaterial: true) {
            YAWFServerWebsiteContent(state: model.state, qrCode: model.qrCode,
                notice: model.notice, isCheckingOpen: model.isCheckingOpen,
                onOpen: requestOpen, onRetry: reload)
        }
        .task(id: reloadID) {
            guard !appState.isResettingAllData else { return }
            await model.load(readAddress: readSavedAddress)
        }
        .onReceive(NotificationCenter.default.publisher(for: .yawfCatalogConnectionDidChange)) { _ in reload() }
        .onChange(of: appState.isResettingAllData) { _, _ in reload() }
        .onDisappear { invalidate() }
    }

    private func readSavedAddress() async throws -> String? {
        try await appState.settingsManager.getString(key: SettingsKeys.yawfStreamBaseURL)
    }

    private func reload() {
        invalidate()
        reloadID = UUID()
    }

    private func invalidate() {
        openTask?.cancel()
        openTask = nil
        model.invalidate()
    }

    private func requestOpen(_ address: YAWFServerWebsiteAddress) {
        guard openTask == nil, !appState.isResettingAllData else { return }
        openTask = Task { @MainActor in
            defer { if !Task.isCancelled { openTask = nil } }
            guard let url = await model.checkedURL(expected: address, readAddress: readSavedAddress),
                  !Task.isCancelled, !appState.isResettingAllData else { return }
            openURL(url) { accepted in
                if !accepted { model.reportRejectedOpen(url) }
            }
        }
    }
}

struct YAWFServerWebsiteContent: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let state: YAWFServerWebsiteState
    let qrCode: CGImage?
    let notice: String?
    let isCheckingOpen: Bool
    let onOpen: (YAWFServerWebsiteAddress) -> Void
    let onRetry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            if let notice {
                SettingsNoticeBanner(notice: .info(notice))
            }
            switch state {
            case .loading:
                ProgressView("Reading the saved address…")
            case .missing:
                message("No saved server", "Go back to YAWF Stream settings, enter the server address, and save.")
            case .invalid:
                message("Check the saved address", "Save the server’s base URL without a username, password, query, or fragment.")
            case .httpsRequired:
                message("HTTPS required", "Save an HTTPS address to open or share the website here. This does not change your playback connection.")
            case .loopback:
                message("Use the server’s reachable address", "This saved address points back to this device. Save an address that can reach the server from the network.")
            case .readFailed:
                message("Couldn’t read the saved address", "Your connection settings were not changed.")
                Button("Try Again", systemImage: "arrow.clockwise", action: onRetry)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .accessibilityIdentifier("yawf.website.retry")
            case .ready(let address):
                website(address)
            }
        }
    }

    private func website(_ address: YAWFServerWebsiteAddress) -> some View {
        VPSettingsSection(title: "Saved address", systemImage: "globe",
            footnote: "The website signs in separately. VPStudio does not transfer your session or start a server here.") {
            if let qrCode, !dynamicTypeSize.isAccessibilitySize {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: VPSpace.roomy) {
                        addressActions(address).frame(minWidth: 270, maxWidth: .infinity, alignment: .leading)
                        scanPanel(qrCode).frame(width: 190)
                    }
                    stackedWebsite(address)
                }
            } else {
                stackedWebsite(address)
            }
        }
    }

    private func stackedWebsite(_ address: YAWFServerWebsiteAddress) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            addressActions(address)
            if let qrCode { scanPanel(qrCode) }
        }
    }

    private func addressActions(_ address: YAWFServerWebsiteAddress) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            Text(address.url.absoluteString)
                .font(.callout.monospaced())
                .foregroundStyle(VPColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("yawf.website.address")

            Button {
                onOpen(address)
            } label: {
                Label(isCheckingOpen ? "Checking Address…" : "Open Server Website", systemImage: "arrow.up.right.square")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(VPButtonStyle(kind: .primary))
            .disabled(isCheckingOpen)
            .accessibilityIdentifier("yawf.website.open")

            if let shareText = address.shareText {
                // Share plain text; don't initiate a web preview or pass an
                // app login, invitation, or resolved player URL to the sheet.
                ShareLink(item: shareText) {
                    Label("Share Address", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .disabled(isCheckingOpen)
                .accessibilityIdentifier("yawf.website.share")
            } else {
                Text("Share and QR are available for server roots only, not private paths.")
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func scanPanel(_ code: CGImage) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            Image(decorative: code, scale: 1)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .frame(width: 176, height: 176)
                .accessibilityHidden(true)
            Text("Scan on another device")
                .font(VPFont.captionEmph)
                .foregroundStyle(VPColor.textPrimary)
            Text("That device needs to be able to reach your server.")
                .font(VPFont.caption)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func message(_ title: String, _ body: String) -> some View {
        VPSettingsSection(title: title, systemImage: "info.circle") {
            Text(body)
                .font(VPFont.body)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
