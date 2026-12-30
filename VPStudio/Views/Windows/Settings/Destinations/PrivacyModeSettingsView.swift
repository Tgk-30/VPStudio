import SwiftUI

/// Settings → Privacy & Data. Matches YAWF Stream's privacy mode: the choice
/// applies at once to every new connection the app makes.
struct PrivacyModeSettingsView: View {
    @Environment(AppState.self) private var appState
    /// Nil until the saved choice is known, so that no row claims to be it.
    @State private var mode: NetworkMode?
    /// The choice pressed on this page, until its save has ended.
    @State private var pressed: NetworkMode?
    /// The last choice could not be saved.
    @State private var saveFailed = false

    private var saving: NetworkMode? { pressed ?? appState.savingNetworkMode }

    var body: some View {
        VPPageShell(title: "Privacy & Data",
                    subtitle: "Choose which outside connections VPStudio may make. Applies immediately.",
                    suppressesBackgroundMaterial: true) {
            VPSettingsSection(title: "Connections", systemImage: "hand.raised",
                              footnote: "Video already playing keeps playing until it closes. Downloads, the on-device Library and History always work.") {
                ForEach(NetworkMode.allCases) { option in
                    Button { select(option) } label: {
                        HStack(alignment: .top, spacing: VPSpace.normal) {
                            Image(systemName: option == mode ? "largecircle.fill.circle" : "circle")
                                .font(.title3)
                                .foregroundStyle(option == mode ? VPColor.accent : VPColor.textSecondary)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: VPSpace.micro) {
                                Text(option.title).font(VPFont.rowTitle).foregroundStyle(VPColor.textPrimary)
                                Text(option.summary).font(VPFont.body).foregroundStyle(VPColor.textSecondary)
                                Text(option.detail).font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .leading)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(option == mode ? [.isButton, .isSelected] : .isButton)
                    .accessibilityIdentifier("privacy.mode.\(option.rawValue)")
                }
            }
        }
        // Fixed below the page: a choice at its end must not get an answer that is scrolled out of sight.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            status
                .padding(.horizontal, VPSpace.roomy)
                .padding(.vertical, VPSpace.snug)
                .background(.regularMaterial)
        }
        .navigationTitle("")
        .onChange(of: appState.networkModeNotice, initial: true) { mode = appState.network.known }
        // The end of a save that began before this page was opened.
        .onChange(of: appState.savingNetworkMode) { choice, now in
            guard let choice, now == nil else { return }
            mode = appState.network.known
            saveFailed = mode != choice
        }
        .task { await appState.refreshNetworkMode(); mode = appState.network.known }
    }

    /// Always there and always the same height. The choices above must not move when one is saved: a second press
    /// in the same place would then choose another mode.
    private var status: some View {
        let notice = notice
        return ZStack(alignment: .top) {
            ForEach(Self.notices, id: \.message) { SettingsNoticeBanner(notice: $0) }
                .hidden()
                .accessibilityHidden(true)
            SettingsNoticeBanner(notice: notice)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(notice.message)
                .accessibilityIdentifier("privacy.status")
        }
    }

    private var notice: SettingsInlineNotice {
        if let saving { return .info(Self.savingLine(saving)) }
        if saveFailed { return .warning(Self.failedLine(stays: mode)) }
        if let line = appState.networkModeNotice { return .warning(line) }
        guard let mode else { return .info(Self.readingLine) }
        return .success(Self.chosenLine(mode))
    }

    static let readingLine = "Reading your privacy mode…"
    static func chosenLine(_ mode: NetworkMode) -> String { "\(mode.title) is on." }
    static func savingLine(_ mode: NetworkMode) -> String { "Saving \(mode.title)…" }
    static func failedLine(stays mode: NetworkMode?) -> String {
        guard let mode else { return "Couldn’t save the privacy mode. Try again." }
        return "Couldn’t save the privacy mode. \(mode.title) stays on. Try again."
    }

    /// Everything the status can show, each line with its own symbol: the symbols differ in width and in height.
    private static let notices: [SettingsInlineNotice] =
        [.info(readingLine), .warning(failedLine(stays: nil)), .warning(AppState.unreadNetworkModeLine(stays: nil))]
        + NetworkMode.allCases.flatMap { mode -> [SettingsInlineNotice] in
            [.success(chosenLine(mode)), .info(savingLine(mode)), .warning(failedLine(stays: mode)),
             .warning(AppState.unreadNetworkModeLine(stays: mode))]
        }

    private func select(_ option: NetworkMode) {
        guard saving == nil, !appState.isResettingAllData else { return }
        saveFailed = false
        guard option != mode else { return }
        pressed = option
        Task { @MainActor in
            do {
                try await appState.chooseNetworkMode(option)
                mode = option
                AccessibilityNotification.Announcement(Self.chosenLine(option)).post()
            } catch {
                saveFailed = true
                AccessibilityNotification.Announcement(Self.failedLine(stays: appState.network.known)).post()
            }
            pressed = nil
        }
    }
}
