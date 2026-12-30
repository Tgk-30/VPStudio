import SwiftUI

struct NavigationLanguageControl: View {
    @Environment(AppState.self) private var state
    @Environment(\.vpLanguage) private var language
    @State private var presented = false

    private var viewer: YAWFProfileExperience? { state.browsingExperience.source.languageViewer }
    private var store: NavigationLanguageStore { state.navigationLanguage }

    var body: some View {
        let display = store.display(for: viewer)
        // A row like the destinations around it: the same icon and text columns, the card's
        // own surface (it used to be a button's lighter surface inside the card's).
        Button { presented = true } label: {
            VPRow(language.languageTitle, systemImage: "globe", iconTint: VPColor.textSecondary) {
                HStack(spacing: VPSpace.tight) {
                    Text(language.name).font(VPFont.body).foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.forward")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(VPColor.textTertiary)
                        .accessibilityHidden(true)
                }
            }
            .padding(VPSpace.tight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
        .accessibilityLabel(language.languageTitle)
        .accessibilityValue(language.name)
        .accessibilityIdentifier("settings.navigationLanguage")
        .sheet(isPresented: $presented) {
            NavigationStack {
                ScrollView {
                    LanguageOptions(display: display, busy: store.busy, failed: store.failed) { edit in
                        Task {
                            guard display.viewer == viewer, !state.isSwitchingYAWFViewingProfile,
                                  !state.isResettingAllData else { return }
                            if let edit {
                                await store.apply(edit, from: display, settings: state.settingsManager, client: state.yawfStreamClient)
                            } else {
                                await store.restore(for: viewer, settings: state.settingsManager, client: state.yawfStreamClient)
                            }
                        }
                    }
                    .padding(VPSpace.normal)
                }
                .navigationTitle(language.languageTitle)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(language.done) { presented = false }.buttonStyle(VPBarButtonStyle(isText: true))
                    }
                }
            }
            .environment(\.vpLanguage, language)
            .environment(\.layoutDirection, language.direction)
        }
    }
}

struct LanguageOptions: View {
    let display: NavigationLanguageStore.Display
    let busy: Bool
    let failed: Bool
    let apply: (NavigationLanguageStore.Edit?) -> Void
    @Environment(\.vpLanguage) private var language

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            Text(language.languageHint)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let viewer = display.viewer {
                Toggle(language.followProfile, isOn: Binding(get: { display.follows }, set: { apply(.follow($0)) }))
                    .disabled(!display.canFollow)
                    .frame(minHeight: VPSpace.minTapTarget)
                if display.follows {
                    Label(viewer.viewer.displayName, systemImage: "person.crop.circle")
                        .font(VPFont.bodyEmphasis)
                    Text(viewer.canChange ? language.sharedHint : language.readOnly)
                        .font(VPFont.caption).fixedSize(horizontal: false, vertical: true)
                }
            }
            if busy {
                ProgressView().accessibilityLabel(language.languageTitle)
            } else if failed {
                Label(language.unavailable, systemImage: "exclamationmark.circle")
                    .foregroundStyle(VPColor.warning)
                Button(language.retry) { apply(nil) }
                    .buttonStyle(VPButtonStyle(kind: .secondary))
            } else if display.canChoose {
                ForEach(NavigationLanguage.allCases, id: \.self) { choice in
                    let selected = choice == display.language
                    Button { apply(.choose(choice)) } label: {
                        HStack {
                            Text(choice == .system ? language.device : choice.name)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: VPSpace.snug)
                            if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
                        }
                        .frame(minHeight: VPSpace.minTapTarget)
                    }
                    .buttonStyle(VPButtonStyle(kind: selected ? .selected : .secondary))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("settings.navigationLanguage." + choice.rawValue)
                }
            } else if display.follows {
                Text(display.language == .system ? language.device : display.language.name)
                    .font(VPFont.title2)
            }
        }
    }
}
