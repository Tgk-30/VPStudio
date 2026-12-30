import SwiftUI

struct PlayerKeyboardShortcuts: ViewModifier {
    let isEnabled: Bool
    let configuration: PlayerKeyboardConfiguration
    let onAction: (PlayerKeyboardAction) -> Bool
    @FocusState private var isPlayerFocused: Bool

    func body(content: Content) -> some View {
        content
            .focusable(configuration.isEnabled)
            .focusEffectDisabled()
            .focused($isPlayerFocused)
            .defaultFocus($isPlayerFocused, true)
            .onKeyPress(phases: [.down, .repeat]) { press in
                dispatch(press.key, characters: press.characters, modifiers: press.modifiers, isRepeat: press.phase == .repeat)
            }
            #if DEBUG && targetEnvironment(simulator)
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("VPStudioQAKey"))) { _ in
                guard FunctionalSimulatorQA.isEnabled,
                      ProcessInfo.processInfo.environment["VPSTUDIO_QA_WINDOW_KEYS"] == "1",
                      let command = try? String(contentsOf: URL.documentsDirectory.appending(path: "QA/window-key"),
                                                encoding: .utf8),
                      let key = Self.fixtureKey(command) else { return }
                // This exercises the mounted handler, not OS focus/key delivery.
                let result = dispatch(key, characters: String(key.character), modifiers: [], isRepeat: false)
                PlaybackTrace.emit("QA window shortcut=\(command) mode=\(configuration.mode.rawValue) focus=\(isPlayerFocused) handled=\(result == .handled)")
            }
            #endif
    }

    #if DEBUG && targetEnvironment(simulator)
    private static func fixtureKey(_ command: String) -> KeyEquivalent? {
        switch command {
        case "space": return .space
        case "help": return "?"
        case "left": return .leftArrow
        case "right": return .rightArrow
        case "up": return .upArrow
        case "down": return .downArrow
        case "home": return .home
        case "end": return .end
        default:
            guard command.count == 1, let character = command.first,
                  "0123456789kjlmf".contains(character) else { return nil }
            return KeyEquivalent(character)
        }
    }
    #endif

    func dispatch(_ equivalent: KeyEquivalent, characters: String, modifiers: EventModifiers,
                  isRepeat: Bool) -> KeyPress.Result {
        let key: String
        switch equivalent {
        case .leftArrow: key = "left"
        case .rightArrow: key = "right"
        case .upArrow: key = "up"
        case .downArrow: key = "down"
        case .home: key = "home"
        case .end: key = "end"
        default: key = characters
        }
        guard let action = PlayerKeyboardPolicy.action(key: key,
            hasCommandModifier: !modifiers.intersection([.command, .control, .option]).isEmpty,
            isRepeat: isRepeat, isEnabled: isEnabled,
            configuration: configuration) else { return .ignored }
        return onAction(action) ? .handled : .ignored
    }
}

struct PlayerKeyboardHelpView: View {
    var viewingControl: PlayerAppleTheaterPolicy.PrimaryControl? = nil
    let configuration: PlayerKeyboardConfiguration

    var body: some View {
        NavigationStack {
            ScrollView {
                PlayerKeyboardGuideContent(configuration: configuration, viewingControl: viewingControl)
                    .frame(maxWidth: 650)
                    .padding(VPSpace.normal)
                    .frame(maxWidth: .infinity)
            }
            .navigationTitle("Keyboard Shortcuts")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    VPDismissButton("Done").buttonStyle(VPBarButtonStyle(isText: true))
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .frame(idealWidth: 620, idealHeight: 670)
    }
}

struct PlayerKeyboardGuideContent: View {
    let configuration: PlayerKeyboardConfiguration
    var viewingControl: PlayerAppleTheaterPolicy.PrimaryControl? = nil
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            Label(configuration.isEnabled ? "Movie window · \(configuration.mode.title)" : "Movie window shortcuts are off",
                  systemImage: "keyboard")
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if configuration.isEnabled {
                group("Transport", symbol: "playpause") {
                    row("Play or pause", keys: "Space / K", spokenKeys: "Space or K")
                    if configuration.arrowSeekSeconds == configuration.forwardArrowSeekSeconds {
                        row("Back or forward \(configuration.arrowSeekSeconds) seconds", keys: "← / →",
                            spokenKeys: "Left or right arrow")
                    } else {
                        row("Back \(configuration.arrowSeekSeconds) seconds", keys: "←", spokenKeys: "Left arrow")
                        row("Forward \(configuration.forwardArrowSeekSeconds) seconds", keys: "→", spokenKeys: "Right arrow")
                    }
                    row("Back or forward \(configuration.letterSeekSeconds) seconds", keys: "J / L",
                        spokenKeys: "J or L")
                    row("Jump to 0–90% of the timeline", keys: "0–9", spokenKeys: "0 through 9")
                    row("Start or end of the timeline", keys: "Home / End", spokenKeys: "Home or End")
                }
                group("Sound & Viewing", symbol: "speaker.wave.2") {
                    row("Volume up or down", keys: "↑ / ↓", spokenKeys: "Up or down arrow")
                    row("Mute or unmute", keys: "M")
                    if let viewingControl {
                        if viewingControl.isEnabled { row(viewingControl.title, keys: "F") }
                    } else {
                        row("Expand or show viewing options", keys: "F")
                    }
                    row("Open this guide", keys: "?", spokenKeys: "Question mark")
                }
                Text("These shortcuts use a hardware keyboard in the movie window. Text fields, menus and Apple Theater keep their own controls. Number keys, Home and End follow the visible timeline, including an episode inside a combined file.")
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Choose a keyboard mode in Player Customization. This setting doesn’t change browser shortcuts, Apple Theater or system keyboard controls.")
                    .font(VPFont.body)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func group<Content: View>(_ title: String, symbol: String, @ViewBuilder content: () -> Content) -> some View {
        let rows = content()
        return VPCard(elevation: .rest, padding: VPSpace.normal) {
            VStack(alignment: .leading, spacing: VPSpace.normal) {
                VPSectionHeader(title: title, systemImage: symbol)
                    .accessibilityAddTraits(.isHeader)
                rows
            }
        }
    }

    private func row(_ action: String, keys: String, spokenKeys: String? = nil) -> some View {
        let title = Text(action).font(VPFont.body).fixedSize(horizontal: false, vertical: true)
        let badge = Text(keys)
            .font(.body.monospaced().weight(.semibold))
            .foregroundStyle(VPColor.textPrimary)
            .padding(.horizontal, VPSpace.tight)
            .padding(.vertical, VPSpace.snug)
            .background(VPColor.neutral.opacity(0.10), in: RoundedRectangle(cornerRadius: VPRadius.chip))
        return Group {
            if textSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: VPSpace.snug) { title; badge }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: VPSpace.normal) {
                        title.fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 0)
                        badge.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: VPSpace.snug) { title; badge }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(action)
        .accessibilityValue(spokenKeys ?? keys)
    }
}
