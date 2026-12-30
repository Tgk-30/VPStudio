import SwiftUI

/// Player Tools → Phone Remote. Shows the YAWF pairing code, who is connected
/// and the last command received. Ending here also ends it on the server.
struct PlayerPhoneRemotePage: View {
    let host: PhoneRemoteHost
    /// The server's /remote page without the scheme, e.g. `media.example.com/remote`.
    let remoteAddress: String?
    let start: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                content
                Text("Commands from the phone act on this player only: play, pause, seeking, volume, next episode and close. The session lasts up to 12 hours and ends when you close the player.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .playerPanelPage()
        .navigationTitle("Phone Remote")
    }

    @ViewBuilder
    private var content: some View {
        switch host.phase {
        case .idle:
            intro
            Button("Show Pairing Code", systemImage: "iphone.gen3", action: start)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("player.phoneRemote.start")
        case .starting:
            ProgressView("Starting a remote session…")
                .accessibilityIdentifier("player.phoneRemote.starting")
        case .waiting(let code, let expiresAt):
            Text(LocalizedStringKey(remoteAddress.map { "On your phone, open **\($0)** and enter this one-time code." }
                 ?? "On your phone, open /remote on your YAWF server and enter this one-time code."))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("player.phoneRemote.instructions")
            Text(Self.spaced(code))
                .font(.system(size: 56, weight: .semibold, design: .monospaced))
                .accessibilityLabel("Pairing code \(code.map(String.init).joined(separator: " "))")
                .accessibilityIdentifier("player.phoneRemote.code")
                .textSelection(.enabled)
            HStack(spacing: 4) {
                Text("Code expires in")
                Text(timerInterval: Date.now...max(Date.now, expiresAt), countsDown: true)
                    .monospacedDigit()
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
            HStack {
                Button("New Code", systemImage: "arrow.clockwise", action: start)
                    .accessibilityIdentifier("player.phoneRemote.newCode")
                endButton("Cancel")
            }
        case .codeExpired:
            Text("The code expired before a phone connected.")
            Button("Show a New Code", systemImage: "arrow.clockwise", action: start)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("player.phoneRemote.restart")
        case .paired(let name):
            Label(name.map { "Connected to \($0)" } ?? "Phone connected", systemImage: "checkmark.circle.fill")
                .font(.headline)
                .accessibilityIdentifier("player.phoneRemote.paired")
            if let last = host.lastCommandDescription {
                Text("Last command: \(last)")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("player.phoneRemote.lastCommand")
            }
            endButton("Disconnect Phone")
        case .ended(let message):
            Text(message).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("player.phoneRemote.ended")
            Button("Start Again", systemImage: "arrow.clockwise", action: start)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("player.phoneRemote.restart")
        }
    }

    private var intro: some View {
        Text("Control this video from a phone signed in to the same YAWF account. VPStudio shows a six-digit code that is valid for 15 minutes.")
            .fixedSize(horizontal: false, vertical: true)
    }

    private func endButton(_ title: String) -> some View {
        Button(title, systemImage: "xmark.circle", role: .destructive) { host.stop() }
            .foregroundStyle(.red)  // The page's white would take the role's red.
            .accessibilityIdentifier("player.phoneRemote.end")
    }

    static func spaced(_ code: String) -> String {
        guard code.count == 6 else { return code }
        return "\(code.prefix(3)) \(code.suffix(3))"
    }
}

extension PlayerPhoneRemotePage {
    static func remoteAddress(serverURL: URL?) -> String? {
        guard let serverURL, let host = serverURL.host(), !host.isEmpty else { return nil }
        var address = host
        if let port = serverURL.port { address += ":\(port)" }
        let path = serverURL.path().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !path.isEmpty { address += "/\(path)" }
        return address + "/remote"
    }
}
