#if os(visionOS)
import SwiftUI

struct SourceServerForm: View {
    let browser: SourceBrowser
    let source: MediaSource?
    let saved: (MediaSource) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selection = MediaSource.Kind.webDAV
    @State private var suggestions = [String]()
    @State private var clientID = ""
    @State private var pin: PlexSignIn.Pin?
    private var kind: MediaSource.Kind { source?.kind ?? selection }

    static func protocolName(_ kind: MediaSource.Kind) -> String {
        kind == .upnp ? "UPnP / DLNA media server" : kind.rawValue
    }

    nonisolated static let ftpFooter = "Plain ftp:// sends your name, your password and your films unprotected. Anyone on the same network can read them. Use ftps:// (implicit TLS) if your server has it. The server needs passive mode and MLSD."

    nonisolated static func needsConsent(_ address: String) -> Bool {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        return (try? FTPSource(address: address, account: nil))?.leavesOwnNetworkUnprotected == true
    }

    @State private var name = ""
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var acceptsUnprotected = false
    @State private var message: String?
    @State private var work: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let source {
                        Text(source.name)
                        if !kind.isCloud, let address = source.address {
                            Text(address).foregroundStyle(.secondary)
                        }
                    } else {
                        Picker("Server", selection: Binding(get: { selection }, set: { kind in
                            if kind != selection { select(kind) }
                        })) {
                            ForEach([MediaSource.Kind.webDAV, .jellyfin, .emby, .plex, .ftp, .upnp, .nfs,
                                     .googleDrive, .dropbox, .oneDrive], id: \.self) { kind in
                                Text(Self.protocolName(kind)).tag(kind)
                            }
                        }
                        VPSettingsField("Name (optional)") { TextField("", text: $name).vpSettingsFieldSurface() }
                        if !kind.isCloud {
                            VPSettingsField("Server address") {
                                TextField("", text: $address)
                                    .keyboardType(.URL)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .vpSettingsFieldSurface()
                            }
                        }
                        if kind == .ftp, Self.needsConsent(address) {
                            Toggle("Connect Without Protection", isOn: $acceptsUnprotected)
                        }
                    }
                } footer: {
                    switch kind {
                    case .googleDrive, .oneDrive, .dropbox:
                        EmptyView()
                    case .nfs:
                        Text("Use nfs://host:20048/export on your LAN. Specify the mount service port if different.")
                    case .ftp:
                        Text(Self.ftpFooter)
                    default:
                        Text("Include https:// and any server base path. Unencrypted HTTP is only suitable for a trusted local network.")
                    }
                }
                if source == nil, !kind.isCloud {
                    SourceBonjourPicker { choice in
                        select(choice.kind, address: choice.address)
                    }
                }
                if kind.isCloud {
                    cloudRegistration
                } else if kind == .plex {
                    Section("Account") {
                        VPSettingsField("Client identifier for this installation") {
                            TextField("", text: $clientID)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .vpSettingsFieldSurface()
                        }
                        .onChange(of: clientID) { pin = nil }
                        if let pin {
                            Text("Enter this code at plex.tv/link, then select Connect.")
                            Text(pin.code).font(.title.monospaced())
                            Button("Request a different code") { self.pin = nil }
                        } else {
                            Text("Use a unique identifier for this installation. Sign-in contacts Plex and requires Internet access.")
                        }
                    }
                } else if kind == .nfs {
                    Text("Read-only access requires an export available to anonymous users over TCP on port 2049.")
                } else if kind == .upnp {
                    Section("Device description") {
                        Text("Enter the complete device description URL, including its port and XML path.")
                        if SourceDiscovery.available {
                            Button("Find Local Servers") { discover() }
                            ForEach(suggestions, id: \.self) { address in
                                Text(address).textSelection(.enabled)
                            }
                        } else {
                            Text("Automatic discovery requires the multicast entitlement. Manual addresses work without it.")
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Section("Account") {
                        VPSettingsField("Username") {
                            TextField("", text: $username)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .vpSettingsFieldSurface()
                        }
                        VPSettingsField("Password") { SecureField("", text: $password).vpSettingsFieldSurface() }
                        if source == nil, !kind.isLibrary { Text("Leave both fields blank for guest access.").foregroundStyle(.secondary) }
                    }
                }
            }
            .disabled(work != nil)
            .safeAreaInset(edge: .top, spacing: 0) {
                if work != nil {
                    ProgressView(kind.isCloud ? "Signing in…" : "Connecting…")
                        .controlSize(.small)
                        .padding(.vertical, 8)
                } else if let message {
                    Text(message)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 8)
                        .background(.regularMaterial)
                }
            }
            .navigationTitle(Self.protocolName(kind))
            .onChange(of: address) { pin = nil; acceptsUnprotected = false }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { VPDismissButton("Cancel") { dismiss in work?.cancel(); dismiss() }.buttonStyle(VPBarButtonStyle(isText: true)) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(actionTitle, action: connect).buttonStyle(VPBarButtonStyle(isText: true))
                        .disabled(!canConnect)
                }
            }
        }
        .onDisappear { work?.cancel(); password = "" }
    }

    private var cloudRegistration: some View {
        Section {
            VPSettingsField(kind == .dropbox ? "App key" : "Client ID") {
                TextField("", text: $clientID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .vpSettingsFieldSurface(minHeight: VPSpace.minTapTarget)
            }
        } header: {
            Text("App registration")
        } footer: {
            VStack(alignment: .leading, spacing: 10) {
                switch kind {
                case .googleDrive:
                    Text("A client ID is required. Create an iOS client in Google Cloud Console for this app. Choose videos and subtitles at sign-in. Only files you’ve authorized for this app appear here, not your whole Drive.")
                case .dropbox:
                    Text("An app key is required. Create a scoped app in the Dropbox App Console with Full Dropbox and read access to file metadata and content.")
                case .oneDrive:
                    Text("A client ID is required. Register this app in Microsoft Entra with the iOS redirect and delegated Files.Read permission.")
                default:
                    EmptyView()
                }
                Text("Use the app owner’s registered client identifier, or your own if you built a fork. Never use a borrowed registration or enter a client secret.")
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var actionTitle: String {
        if kind.isCloud { return "Sign In" }
        return kind == .plex && pin == nil ? "Get Code" : "Connect"
    }

    private var canConnect: Bool {
        guard work == nil else { return false }
        if kind.isCloud { return !clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard source != nil || !address.isEmpty else { return false }
        if kind == .plex { return !clientID.isEmpty }
        return !username.isEmpty || (password.isEmpty && source == nil && !kind.isLibrary)
    }

    private func select(_ kind: MediaSource.Kind, address: String = "") {
        work?.cancel()
        selection = kind
        name = ""
        self.address = address
        username = ""
        password = ""
        clientID = ""
        acceptsUnprotected = false
        suggestions = []
        pin = nil
        message = nil
    }

    private func discover() {
        work = Task { @MainActor in
            defer { work = nil }
            do {
                let results = try await SourceDiscovery.search()
                try Task.checkCancellation()
                suggestions = results
                message = suggestions.isEmpty ? "No servers found. Enter an address instead." : "Confirm a server address before entering it above."
            } catch {
                if !Task.isCancelled { message = SourceIssue.unavailable.errorDescription }
            }
        }
    }

    private func connectServer() async throws -> MediaSource? {
        let endpoint = source?.address ?? address.trimmingCharacters(in: .whitespacesAndNewlines)
        let account: SourceAccount?
        if kind == .plex {
            let origin = try SourceOrigin(endpoint)
            let flow = try PlexSignIn(clientID: clientID)
            guard let pin else {
                let code = try await flow.begin()
                try Task.checkCancellation()
                self.pin = code
                return nil
            }
            let session = try await flow.finish(pin, matching: origin)
            try Task.checkCancellation()
            account = SourceAccount(username: "", password: "", session: session)
        } else {
            account = username.isEmpty ? nil : SourceAccount(username: username, password: password)
        }
        return try await browser.connect(kind: kind, name: name, address: endpoint,
                                         account: account, replacing: source, acceptsUnprotected: acceptsUnprotected)
    }

    private func connect() {
        guard canConnect else { return }
        message = nil
        work = Task { @MainActor in
            defer { work = nil }
            do {
                let result: MediaSource
                if kind.isCloud {
                    result = try await browser.connectCloud(kind: kind, name: name,
                        clientID: clientID.trimmingCharacters(in: .whitespacesAndNewlines), replacing: source)
                } else {
                    guard let server = try await connectServer() else { return }
                    result = server
                }
                try Task.checkCancellation()
                dismiss()
                saved(result)
            } catch {
                if !Task.isCancelled { message = SourceIssue.from(error).errorDescription }
            }
        }
    }
}
#endif
