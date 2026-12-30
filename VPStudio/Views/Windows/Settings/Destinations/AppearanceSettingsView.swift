import SwiftUI

struct AppearanceSettingsView: View {
    private let store: VPAppearanceStore
    @AppStorage(VPMenuBackgroundIntensityPolicy.appStorageKey)
    private var backgroundIntensity = VPMenuBackgroundIntensityPolicy.defaultValue
    @AppStorage(LibraryViewingStatsPreference.storageKey)
    private var showsHistoryStats = LibraryViewingStatsPreference.defaultValue
    @AppStorage(DiscoverFeaturedPreload.storageKey)
    private var smartPreloading = DiscoverFeaturedPreload.defaultValue
    @VPConfirmation private var isConfirmingRestore = false
    @State private var presetChange: VPAppearanceStore.PresetChange?
    @State private var saveLook: SaveLookRequest?
    @VPConfirmation private var pendingLookRemoval: VPSavedAppearanceLook?
    @State private var savedLookMessage: String?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private struct SaveLookRequest: Identifiable {
        let id = UUID()
        let preferences: VPAppearancePreferences
    }

    init(store: VPAppearanceStore = .shared) { self.store = store }

    var body: some View {
        ScrollViewReader { proxy in
            page(proxy)
        }
        .navigationTitle("")
        .sheet(item: $saveLook) { request in
            AppearanceSaveLookSheet(preferences: request.preferences) { name in
                try store.saveCurrentLook(named: name, expected: request.preferences)
                savedLookMessage = nil
                saveLook = nil
            } onCancel: {
                saveLook = nil
            }
        }
        .vpConfirmationReplay($pendingLookRemoval)
        .alert("Delete this saved look?", isPresented: $pendingLookRemoval.presentation, presenting: pendingLookRemoval) { look in
            Button("Delete Look", role: .destructive) { removeLook(look) }
            Button("Cancel", role: .cancel) {}
        } message: { look in
            Text("“\(look.name)” will be removed from Your Looks. The current appearance stays as it is.")
        }
        .onChange(of: store.preferences) { _, next in
            if presetChange?.applied != next { presetChange = nil }
        }
        .vpConfirmationReplay($isConfirmingRestore)
        .alert("Restore appearance defaults?", isPresented: $isConfirmingRestore.presentation) {
            Button("Restore Appearance Defaults", role: .destructive) {
                store.restoreDefaults()
                presetChange = nil
                backgroundIntensity = VPMenuBackgroundIntensityPolicy.defaultValue
                showsHistoryStats = LibraryViewingStatsPreference.defaultValue
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your saved looks, accounts, navigation, playback preferences, downloads and watch history are kept.")
        }
        #if DEBUG && targetEnvironment(simulator)
        .task { await runPresetGalleryQA() }
        #endif
    }

    private func page(_ proxy: ScrollViewProxy) -> some View {
        VPPageShell(
            title: "Appearance",
            subtitle: "Make VPStudio comfortable for your room and the way you browse.",
            bottomContentPadding: 180,
            suppressesBackgroundMaterial: true
        ) {
            if !store.canSave {
                Label("Saved appearance could not be read by this version. Your saved value is untouched. Restore appearance defaults to start again.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(VPColor.warning)
            }

            overview(proxy)
            savedLooks.id(AppearanceSettingsSection.yourLooks)
            presets.id(AppearanceSettingsSection.presets)
            style.id(AppearanceSettingsSection.style)
            // Moved here from the Settings list, which showed a second "Appearance" (journey J6).
            MenuBackgroundIntensityCard()
            layout.id(AppearanceSettingsSection.layout)
            library.id(AppearanceSettingsSection.library)
            restoreCard
        }
    }

    private func overview(_ proxy: ScrollViewProxy) -> some View {
        let canUndo = presetChange?.applied == store.preferences && store.canSave
        let undo: (() -> Void)? = canUndo ? { undoLook() } : nil
        return AppearanceLookOverview(name: activeLookName, preferences: store.preferences, onUndo: undo) { section in
            proxy.scrollTo(section, anchor: .top)
        }
    }

    private var savedLooks: some View {
        AppearanceSavedLooksPanel(looks: store.savedLooks, current: store.preferences,
            canEdit: store.canEditSavedLooks, canApply: store.canSave, message: savedLookMessage,
            onSave: { saveLook = SaveLookRequest(preferences: store.preferences) },
            onApply: applySavedLook, onDelete: { pendingLookRemoval = $0 })
    }

    private var restoreCard: some View {
        VPCard {
            VStack(alignment: .leading, spacing: VPSpace.normal) {
                Button("Restore Appearance Defaults", role: .destructive) { isConfirmingRestore = true }
                    .buttonStyle(VPButtonStyle(kind: .destructive))
                    .frame(minHeight: VPSpace.minTapTarget)
                    .accessibilityIdentifier("appearance.restore")
                Text("The current appearance resets. Your saved looks, accounts, navigation, playback preferences, downloads and watch history are kept.")
                    .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
            }
        }
    }

    private var presets: some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            VPSectionHeader(title: "Built-in Presets", systemImage: "paintpalette")
                .accessibilityAddTraits(.isHeader)
            Text("Presets apply immediately. Navigation, background intensity and playback settings are kept.")
                .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
            LazyVGrid(columns: [GridItem(dynamicTypeSize.isAccessibilitySize ? .flexible() : .adaptive(minimum: 312), spacing: 14)],
                      alignment: .leading, spacing: 14) {
                ForEach(VPInterfacePreset.allCases) { preset in
                    presetTile(preset)
                }
            }
        }
    }

    private var activeLookName: String {
        let current = store.preferences
        return store.savedLooks.first { $0.preferences == current }?.name
            ?? VPInterfacePreset.allCases.first { $0.preferences == current }?.title
            ?? "Custom appearance"
    }

    private func presetTile(_ preset: VPInterfacePreset) -> some View {
        let selected = store.preferences == preset.preferences
        return Button { applyLook(preset) } label: {
            VStack(alignment: .leading, spacing: 8) {
                AppearancePresetSample(preferences: preset.preferences)
                    .frame(height: dynamicTypeSize.isAccessibilitySize ? 60 : 70)
                    .accessibilityHidden(true)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(preset.title).font(VPFont.label).foregroundStyle(VPColor.textPrimary)
                    Spacer(minLength: 0)
                    if selected {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(VPColor.accent)
                            .accessibilityHidden(true)
                    }
                }
                Text(preset.summary).font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .leading)
            .glassSurface(selected ? .hero : .rest)
        }
        .buttonStyle(.plain).vpInteractive()
        .disabled(!store.canSave)
        .accessibilityLabel("\(preset.title). \(preset.summary)")
        .accessibilityHint(selected ? "Already applied" : "Applies this appearance preset")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("appearance.preset.\(preset.rawValue)")
    }

    private func applyLook(_ preset: VPInterfacePreset) {
        if let change = store.applyPreset(preset) { presetChange = change }
    }

    private func applySavedLook(_ look: VPSavedAppearanceLook) {
        do {
            if let change = try store.applySavedLook(look) { presetChange = change }
            savedLookMessage = nil
        } catch { savedLookMessage = error.localizedDescription }
    }

    private func removeLook(_ look: VPSavedAppearanceLook) {
        pendingLookRemoval = nil
        do {
            try store.removeSavedLook(look)
            savedLookMessage = nil
        } catch { savedLookMessage = error.localizedDescription }
    }

    private func undoLook() {
        guard let presetChange else { return }
        store.undoPreset(presetChange)
        self.presetChange = nil
    }

    #if DEBUG && targetEnvironment(simulator)
    private func runPresetGalleryQA() async {
        guard FunctionalSimulatorQA.isEnabled, Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietExploreQA.") == true,
              let action = ProcessInfo.processInfo.environment["VPSTUDIO_QA_APPEARANCE_GALLERY_ACTION"],
              ["undo", "persist"].contains(action) else { return }
        do {
            try await Task.sleep(for: .seconds(7))
            let before = store.preferences
            applyLook(.daylight)
            PlaybackTrace.emit("QA appearance gallery applied=\(store.preferences.theme.rawValue) hasUndo=\(presetChange != nil)")
            if action == "undo" {
                try await Task.sleep(for: .seconds(7))
                undoLook()
                PlaybackTrace.emit("QA appearance gallery undo restored=\(store.preferences == before) theme=\(store.preferences.theme.rawValue)")
            }
        } catch { return }
    }
    #endif

    private var style: some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            VPSectionHeader(title: "Style", systemImage: "circle.lefthalf.filled")
            VPCard { AppearancePaletteControls(store: store) }
            VPCard {
                VStack(spacing: 12) {
                    choice("Corners", keyPath: \.corners)
                    choice("Backdrop", keyPath: \.backdrop)
                    choice("Glass depth", keyPath: \.glass)
                    choice("Panel contrast", keyPath: \.contrast)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Background intensity")
                            Spacer()
                            Text(VPMenuBackgroundIntensityPolicy.percentageLabel(for: backgroundIntensity)).monospacedDigit()
                        }
                        Slider(value: Binding(get: { VPMenuBackgroundIntensityPolicy.clamped(backgroundIntensity) }, set: { backgroundIntensity = VPMenuBackgroundIntensityPolicy.clamped($0) }), in: VPMenuBackgroundIntensityPolicy.range)
                            .tint(VPColor.accent)
                            .accessibilityLabel("Background intensity")
                    }
                    Text("Glass depth uses native materials, not an artificial blur over your content. Solid also removes the main window's glass. System Reduce Transparency always takes priority.")
                        .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                }
            }
        }
    }

    private var layout: some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            VPSectionHeader(title: "Layout", systemImage: "rectangle.grid.2x2")
            VPCard {
                VStack(spacing: 12) {
                    choice("Density", keyPath: \.density)
                    choice("Text size", keyPath: \.textSize)
                    choice("Poster size", keyPath: \.posterSize)
                    Divider()
                    AppearancePosterRatings(store: store)
                    Divider()
                    choice("Hero size", keyPath: \.heroSize)
                    AppearanceSmartPreloading(enabled: $smartPreloading)
                    Divider()
                    choice("Motion", keyPath: \.motion)
                    Text("Density changes catalog spacing, not touch targets. Accessibility text sizes are never reduced. Motion cannot override the system's Reduce Motion setting.")
                        .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                    NavigationLink("Customize Navigation") { NavigationSettingsView().modifier(VPNavigationTitleModifier(replacesBackButton: true)) }
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                        .frame(minHeight: VPSpace.minTapTarget)
                }
            }
        }
    }

    private var library: some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            VPSectionHeader(title: "Library", systemImage: "books.vertical")
            VPCard { LibraryViewingStatsPreferenceToggle(enabled: $showsHistoryStats) }
        }
    }

    private func choice<C: VPAppearanceChoice>(_ title: String, keyPath: WritableKeyPath<VPAppearancePreferences, C>) -> some View {
        let row = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 16))
        return row {
            // Standalone visionOS menu pickers omit their label outside a Form.
            // The picker carries the name and value for VoiceOver, so this copy is hidden.
            Text(title).font(VPFont.body).foregroundStyle(VPColor.textPrimary)
                .accessibilityHidden(true)
            if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 16) }
            VPPicker(title, selection: Binding(
                get: { store.preferences[keyPath: keyPath] },
                set: { next in store.update { $0[keyPath: keyPath] = next } }
            )) {
                ForEach(Array(C.allCases), id: \.self) { item in Text(item.title).tag(item) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(minHeight: VPSpace.minTapTarget)
            .disabled(!store.canSave)
            .accessibilityLabel(title)
            // The chosen value was a separate element, so the picker read only its name.
            .accessibilityValue(store.preferences[keyPath: keyPath].title)
            .accessibilityIdentifier("appearance.\(title.lowercased().replacingOccurrences(of: " ", with: "-"))")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(minHeight: VPSpace.minTapTarget)
    }
}

enum AppearanceSettingsSection: String, CaseIterable {
    case yourLooks = "Your Looks"
    case presets = "Presets"
    case style = "Style"
    case layout = "Layout"
    case library = "Library"

    var symbol: String {
        switch self {
        case .yourLooks: "bookmark"
        case .presets: "paintpalette"
        case .style: "circle.lefthalf.filled"
        case .layout: "rectangle.grid.2x2"
        case .library: "books.vertical"
        }
    }
}

struct AppearanceLookOverview: View {
    let name: String
    let preferences: VPAppearancePreferences
    let onUndo: (() -> Void)?
    let onJump: (AppearanceSettingsSection) -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: VPSpace.normal) {
                    lookDetails.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    preview.frame(width: 164)
                }
                VStack(alignment: .leading, spacing: VPSpace.normal) {
                    lookDetails
                    preview.frame(maxWidth: 240)
                }
            }
            .padding(VPSpace.normal)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassSurface(.hero)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: textSize.isAccessibilitySize ? 160 : 120),
                spacing: VPSpace.tight)], alignment: .leading, spacing: VPSpace.tight) {
                ForEach(AppearanceSettingsSection.allCases, id: \.self) { section in
                    Button { onJump(section) } label: {
                        Label(section.rawValue, systemImage: section.symbol)
                            .font(VPFont.label)
                            .foregroundStyle(VPColor.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, VPSpace.snug)
                            .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .leading)
                            .glassSurface(.rest)
                    }
                    .buttonStyle(.plain).vpInteractive()
                    .accessibilityHint("Jumps to this section in Appearance.")
                }
            }
            .accessibilityIdentifier("appearance.sections")
        }
    }

    private var lookDetails: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Text("Active look").font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
            Text(name).font(.title3.weight(.semibold))
                .foregroundStyle(VPColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("appearance.current")
            Text("\(preferences.theme.title) palette · \(preferences.density.title) spacing")
                .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let onUndo {
                Button(action: onUndo) { Label("Undo Look", systemImage: "arrow.uturn.backward") }
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .accessibilityIdentifier("appearance.undo")
            }
        }
    }

    private var preview: some View {
        AppearancePresetSample(preferences: preferences)
            .frame(height: 82)
            .accessibilityHidden(true)
    }
}

struct AppearanceSavedLooksPanel: View {
    let looks: [VPSavedAppearanceLook]
    let current: VPAppearancePreferences
    let canEdit: Bool
    let canApply: Bool
    let message: String?
    let onSave: () -> Void
    let onApply: (VPSavedAppearanceLook) -> Void
    let onDelete: (VPSavedAppearanceLook) -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    heading.fixedSize()
                    Spacer(minLength: VPSpace.tight)
                    saveButton.fixedSize()
                }
                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    heading
                    saveButton
                }
            }
            Text(description)
                .font(VPFont.caption)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let message {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.warning)
            }
            if !looks.isEmpty {
                LazyVGrid(columns: [GridItem(textSize.isAccessibilitySize ? .flexible() : .adaptive(minimum: 228),
                                             spacing: VPSpace.normal)], spacing: VPSpace.normal) {
                    ForEach(looks) { look in
                        VStack(alignment: .leading, spacing: VPSpace.tight) {
                            Button { onApply(look) } label: {
                                VStack(alignment: .leading, spacing: VPSpace.tight) {
                                    AppearancePresetSample(preferences: look.preferences)
                                        .frame(height: 62)
                                        .accessibilityHidden(true)
                                    Text(look.name).font(VPFont.label)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if look.preferences == current {
                                        Label("Active", systemImage: "checkmark.circle.fill")
                                            .font(VPFont.caption)
                                            .foregroundStyle(VPColor.textSecondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .leading)
                            }
                            .buttonStyle(.plain).vpInteractive()
                            .disabled(!canApply)
                            .accessibilityAddTraits(look.preferences == current ? .isSelected : [])
                            .accessibilityHint("Applies this saved look.")
                            .accessibilityIdentifier("appearance.savedLook.apply")
                            Button(role: .destructive) { onDelete(look) } label: {
                                Label("Delete Look", systemImage: "trash")
                            }
                            .buttonStyle(VPButtonStyle(kind: .tertiary))
                            .disabled(!canEdit)
                            .accessibilityLabel("Delete \(look.name)")
                        }
                        .padding(VPSpace.normal)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .glassSurface(look.preferences == current ? .hero : .rest)
                    }
                }
            }
        }
        .padding(.top, VPSpace.tight)
        .accessibilityIdentifier("appearance.savedLooks")
    }

    private var heading: some View {
        VPSectionHeader(title: "Your Looks", systemImage: "bookmark")
            .accessibilityAddTraits(.isHeader)
    }

    private var saveButton: some View {
        Button(action: onSave) {
            Label("Save Current Look", systemImage: "plus")
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(VPButtonStyle(kind: .secondary))
        .disabled(!canEdit || !canApply || looks.count >= VPSavedAppearanceLook.maximumCount
                  || looks.contains { $0.preferences == current })
        .accessibilityIdentifier("appearance.savedLook.save")
    }

    private var description: String {
        if !canEdit { return "Your saved looks can’t be read by this version. They haven’t been changed." }
        if looks.count >= VPSavedAppearanceLook.maximumCount {
            return "You’ve saved \(VPSavedAppearanceLook.maximumCount) looks. Delete one before saving another."
        }
        if looks.contains(where: { $0.preferences == current }) { return "The current look is already saved." }
        return "Keep this combination of colors, layout and motion under your own name. Navigation and playback aren’t included."
    }
}

struct AppearanceSaveLookSheet: View {
    let preferences: VPAppearancePreferences
    let onSave: (String) throws -> Void
    let onCancel: () -> Void
    @State private var name = ""
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Save Current Look").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
                .padding([.top, .horizontal], VPSpace.roomy)
                .padding(.bottom, VPSpace.tight)
            ScrollView { nameForm }
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: VPSpace.tight) { actions }
                VStack(alignment: .trailing, spacing: VPSpace.tight) { actions }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(VPSpace.normal)
        }
        .frame(idealWidth: 520, idealHeight: 400)
        .onChange(of: name) { _, _ in errorMessage = nil }
    }

    private var nameForm: some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                Text("Look name").font(VPFont.label).accessibilityHidden(true)
                TextField("Look name", text: $name, prompt: Text("e.g. Evening Cinema"))
                    .textFieldStyle(.roundedBorder)
                    .frame(minHeight: VPSpace.minTapTarget)
                    .accessibilityIdentifier("appearance.savedLook.name")
                Text("Choose a name for these colors, layout and motion.")
                    .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                if let errorMessage {
                    Text(errorMessage).font(VPFont.caption).foregroundStyle(VPColor.warning)
                }
            }
            AppearancePresetSample(preferences: preferences)
                .frame(height: 64)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, VPSpace.roomy)
        .padding(.vertical, VPSpace.tight)
    }

    @ViewBuilder private var actions: some View {
        Button("Cancel", role: .cancel, action: onCancel)
            .buttonStyle(VPButtonStyle(kind: .secondary))
        Button("Save Look") {
            do { try onSave(name) }
            catch { errorMessage = error.localizedDescription }
        }
        .buttonStyle(VPButtonStyle(kind: .primary))
        .disabled(VPSavedAppearanceLook.nameForSaving(name) == nil)
        .accessibilityIdentifier("appearance.savedLook.confirm")
    }
}

struct AppearanceSmartPreloading: View {
    @Binding var enabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Toggle("Smart Preloading", isOn: $enabled)
                .frame(minHeight: VPSpace.minTapTarget)
                .accessibilityIdentifier("appearance.smartPreloading")
            Text("Prepare the next Home banner while banners rotate. Skips metered connections and Low Data Mode. Artwork only, never video.")
                .font(VPFont.caption)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct AppearancePosterRatings: View {
    let store: VPAppearanceStore
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let placement = store.preferences.posterRatings
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Text("Poster ratings").font(VPFont.rowTitle).accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                if !textSize.isAccessibilitySize {
                    HStack(spacing: VPSpace.tight) { choices(placement, stacked: false) }
                        .fixedSize(horizontal: true, vertical: false)
                }
                VStack(spacing: VPSpace.tight) { choices(placement, stacked: true) }
            }
            .disabled(!store.canSave)
            Text(placement.resolved(for: textSize) != placement
                 ? "At this text size, IMDb scores appear below the title to keep the poster clear."
                 : "Choose where IMDb scores appear while browsing. Your own ratings stay below the title.")
                .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("appearance.posterRatings")
    }

    func select(_ placement: VPPosterRatingPlacement) {
        store.update { $0.posterRatings = placement }
    }

    private func choices(_ current: VPPosterRatingPlacement, stacked: Bool) -> some View {
        ForEach(VPPosterRatingPlacement.allCases, id: \.self) { placement in
            let selected = current == placement
            Button { select(placement) } label: {
                HStack(spacing: VPSpace.tight) {
                    diagram(placement)
                    Text(placement.title).fixedSize(horizontal: false, vertical: true)
                    if stacked { Spacer(minLength: 0) }
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? VPColor.accent : VPColor.textSecondary)
                        .accessibilityHidden(true)
                }
                .padding(.vertical, VPSpace.micro)
            }
            .buttonStyle(VPButtonStyle(kind: selected ? .secondary : .tertiary))
            .accessibilityLabel("Poster ratings: \(placement.title)")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("appearance.posterRatings.\(placement.rawValue)")
        }
    }

    private func diagram(_ placement: VPPosterRatingPlacement) -> some View {
        let palette = VPColor.appearanceSample(for: store.preferences)
        return VStack(spacing: 3) {
            RoundedRectangle(cornerRadius: 5)
                .fill(LinearGradient(colors: [palette.accent, palette.canvas], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(palette.ink.opacity(0.25)) }
                .frame(width: 26, height: 34)
                .overlay(alignment: .bottomTrailing) {
                    if placement == .artwork {
                        Image(systemName: "star.fill").foregroundStyle(.yellow)
                            .padding(2).background(.black, in: Circle()).padding(2)
                    }
                }
            HStack(spacing: 2) {
                Capsule().frame(height: 3)
                if placement == .caption { Image(systemName: "star.fill") }
            }
            .frame(width: 24, height: 8)
        }
        .font(.system(size: 8))
        .accessibilityHidden(true)
    }
}

/// Theme and accent are independent: preview and update exactly the one
/// setting on the tile, unlike a preset which applies a complete look.
struct AppearancePaletteControls: View {
    let store: VPAppearanceStore
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let preferences = store.preferences
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            VStack(alignment: .leading, spacing: VPSpace.snug) {
                Text("Theme").font(VPFont.rowTitle).accessibilityAddTraits(.isHeader)
                let columns = [GridItem(textSize.isAccessibilitySize ? .flexible() : .adaptive(minimum: 196),
                                        spacing: VPSpace.tight)]
                LazyVGrid(columns: columns, alignment: .leading, spacing: VPSpace.tight) {
                    ForEach(VPInterfaceTheme.allCases, id: \.self) { theme in
                        themeTile(theme, preferences: preferences)
                    }
                }
                if preferences.theme == .daybreak {
                    Text("Daybreak brightens browsing and settings. Movie playback and artwork overlays stay dark for contrast.")
                        .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            // A container: its theme buttons stay separate elements.
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("appearance.theme")

            Divider()
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                Text("Accent").font(VPFont.rowTitle).accessibilityAddTraits(.isHeader)
                FlowLayout(spacing: VPSpace.tight) {
                    ForEach(VPInterfaceAccent.allCases, id: \.self) { accent in
                        accentTile(accent, preferences: preferences)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("appearance.accent")
        }
        .foregroundStyle(VPColor.textPrimary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(!store.canSave)
    }

    private func themeTile(_ theme: VPInterfaceTheme, preferences: VPAppearancePreferences) -> some View {
        var sample = preferences
        sample.theme = theme
        let palette = VPColor.appearanceSample(for: sample)
        let selected = theme == preferences.theme
        return Button {
            store.update { $0.theme = theme }
        } label: {
            HStack(spacing: VPSpace.tight) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(LinearGradient(colors: [palette.canvas, palette.panel], startPoint: .top, endPoint: .bottom))
                    .overlay(alignment: .bottomLeading) {
                        Capsule().fill(palette.accent).frame(width: 23, height: 5).padding(6)
                    }
                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(palette.ink.opacity(0.25)) }
                    .frame(width: 46, height: 36)
                    .accessibilityHidden(true)
                Text(theme.title).font(VPFont.label)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                selectionMark(selected)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(VPButtonStyle(kind: selected ? .secondary : .tertiary))
        // One named button per theme, its state spoken (acceptance, candidate
        // 48: neither a driver nor VoiceOver could choose a theme).
        .accessibilityLabel(Text(theme.title))
        .accessibilityValue(Text(selected ? "Selected" : ""))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("appearance.theme.\(theme.rawValue)")
    }

    private func accentTile(_ accent: VPInterfaceAccent, preferences: VPAppearancePreferences) -> some View {
        var sample = preferences
        sample.accent = accent
        let palette = VPColor.appearanceSample(for: sample)
        let selected = accent == preferences.accent
        return Button {
            store.update { $0.accent = accent }
        } label: {
            HStack(spacing: VPSpace.tight) {
                Circle().fill(palette.accent)
                    .overlay { Circle().strokeBorder(VPColor.neutral.opacity(0.25)) }
                    .frame(width: 17, height: 17)
                    .accessibilityHidden(true)
                Text(accent == .theme ? "From Theme" : accent.title)
                selectionMark(selected)
            }
        }
        .buttonStyle(VPButtonStyle(kind: selected ? .secondary : .tertiary))
        .accessibilityLabel(Text(accent == .theme ? "From Theme" : accent.title))
        .accessibilityValue(Text(selected ? "Selected" : ""))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("appearance.accent.\(accent.rawValue)")
    }

    private func selectionMark(_ selected: Bool) -> some View {
        Image(systemName: "checkmark.circle.fill")
            .foregroundStyle(VPColor.accent)
            .opacity(selected ? 1 : 0)
            .accessibilityHidden(true)
    }
}

/// A decorative sample of the actual palette and relative density; it
/// never installs the preset or draws fake play/catalog controls.
private struct AppearancePresetSample: View {
    let preferences: VPAppearancePreferences

    var body: some View {
        let palette = VPColor.appearanceSample(for: preferences)
        let shape = RoundedRectangle(cornerRadius: preferences.corners.radius(10))
        let compact = preferences.density == .compact
        HStack(spacing: compact ? 5 : 8) {
            VStack(spacing: 5) {
                Circle().fill(palette.accent).frame(width: 8, height: 8)
                ForEach(0..<2) { _ in
                    Capsule().fill(palette.ink.opacity(0.28)).frame(width: 8, height: 3)
                }
            }
            .frame(width: compact ? 21 : 26, height: 44)
            .background(palette.panel.opacity(preferences.glass == .solid ? 1 : 0.62), in: shape)
            VStack(alignment: .leading, spacing: compact ? 4 : 6) {
                RoundedRectangle(cornerRadius: preferences.corners.radius(6))
                    .fill(LinearGradient(colors: [palette.accent, palette.panel], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(height: preferences.heroSize == .compact ? 13 : 19)
                HStack(spacing: compact ? 4 : 6) {
                    ForEach(0..<(preferences.posterSize == .compact ? 4 : 3), id: \.self) { index in
                        RoundedRectangle(cornerRadius: preferences.corners.radius(4))
                            .fill(index == 0 ? palette.accent.opacity(0.55) : palette.ink.opacity(0.16))
                    }
                }
                .frame(height: preferences.posterSize == .large ? 12 : 9)
            }
            .frame(maxWidth: 156)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.canvas, in: shape)
        .overlay(shape.strokeBorder(palette.ink.opacity(preferences.contrast.strokeOpacity * 0.55), lineWidth: 1))
    }
}

/// The menu background's strength, on the Appearance page (journey J6).
struct MenuBackgroundIntensityCard: View {
    @AppStorage(VPMenuBackgroundIntensityPolicy.appStorageKey)
    private var raw = VPMenuBackgroundIntensityPolicy.defaultValue

    private var intensity: Binding<Double> {
        Binding(get: { SettingsAppearancePolicy.normalizedMenuBackgroundIntensity(raw) },
                set: { raw = SettingsAppearancePolicy.normalizedMenuBackgroundIntensity($0) })
    }

    var body: some View {
        VPCard {
            VStack(alignment: .leading, spacing: VPSpace.snug) {
                HStack {
                    Label("Menu Background Intensity", systemImage: "circle.lefthalf.filled")
                        .font(VPFont.body)
                        .foregroundStyle(VPColor.textPrimary)
                    Spacer()
                    Text(SettingsAppearancePolicy.menuBackgroundIntensityLabel(for: intensity.wrappedValue))
                        .font(VPFont.caption)
                        .monospacedDigit()
                        .foregroundStyle(VPColor.textSecondary)
                }
                Slider(value: intensity, in: VPMenuBackgroundIntensityPolicy.range)
                    .tint(VPColor.accent)
                    .accessibilityLabel("Menu background intensity")
                    .accessibilityValue(SettingsAppearancePolicy.menuBackgroundIntensityLabel(for: intensity.wrappedValue))
                    .accessibilityHint("Adjusts the strength of the cinematic menu background.")
            }
        }
    }
}
