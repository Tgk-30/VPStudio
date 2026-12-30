#if os(visionOS)
import SwiftUI

/// The browser can enter the same room as the player. A retained renderer or
/// old play intent alone must never turn a visit to the room into a movie.
enum CinemaPresentation: Equatable {
    case preview, preparing, appPicture, systemPicture

    // An empty preview has its own buttons. Only an app picture has a
    // picture-wide tap target. Don't strand the viewer between sources.
    var needsRoomLauncher: Bool { self == .preparing || self == .systemPicture }

    init(hasSession: Bool, hasSource: Bool, expanded: Bool) {
        if expanded { self = .systemPicture }
        else if !hasSession { self = .preview }
        else { self = hasSource ? .appPicture : .preparing }
    }
}

extension AppState {
    var cinemaPresentation: CinemaPresentation {
        CinemaPresentation(hasSession: activePlayerSession != nil,
                           hasSource: activeAVPlayer != nil || activeVideoRenderer != nil,
                           expanded: isNativePlayerExpanded)
    }
}

struct CinemaPreviewControls: View {
    let settings: CinemaSettings
    @Environment(AppState.self) private var appState: AppState?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.cinemaSeatPreview) private var preview

    private var canEdit: Bool {
        guard let appState else { return false }
        return appState.isImmersiveSpaceOpen && appState.activeEnvironment == .cinemaEnvironment
            && !appState.isImmersiveTransitionInFlight && !appState.isResettingAllData
            && appState.cinemaPresentation == .preview
    }

    var body: some View {
        VStack(spacing: 0) {
            if let draft = settings.rehearsal {
                CinemaLightRehearsal(settings: settings, draft: draft, canEdit: { canEdit })
                    .id(draft.id)
            } else {
                seats
            }
        }
        .padding(16)
        .background(VPColor.contentPlane.opacity(EnvironmentPreviewLayoutPolicy.roomLegibilityPanelOpacity),
                    in: RoundedRectangle(cornerRadius: VPRadius.card, style: .continuous))
        .onDisappear { settings.previewLightsDimmed = false }
    }

    private var seats: some View {
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            EnvironmentBrowserActionLayout {
                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    Text("Choose a Seat")
                        .font(VPFont.sectionHeader)
                        .foregroundStyle(VPColor.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                    Text(preview.explanation)
                        .font(VPFont.caption)
                        .foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } action: {
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.tight))
                    : AnyLayout(HStackLayout(spacing: VPSpace.tight))
                layout {
                    Button {
                        guard canEdit, settings.rehearsal == nil else { return }
                        settings.previewLightsDimmed.toggle()
                    } label: {
                        Label(settings.previewLightsDimmed ? "Raise Lights" : "Dim Lights",
                              systemImage: settings.previewLightsDimmed ? "lightbulb.fill" : "lightbulb")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityHint("Previews the theater lighting without changing automatic dimming.")
                    .accessibilityIdentifier("environment-browser-cinema-lights")
                    Button {
                        guard canEdit else { return }
                        settings.beginRehearsal()
                    } label: {
                        Label("Tune Lights", systemImage: "slider.horizontal.3")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityHint("Try the lights for watching, pausing and finishing a movie before saving.")
                    .accessibilityIdentifier("environment-browser-cinema-rehearse")
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
            }
            let selected = AsterSeat(settings.activeSeatingPreset).preset
            LazyVGrid(columns: typeSize.isAccessibilitySize
                      ? [GridItem(.flexible())]
                      : [GridItem(.adaptive(minimum: 200), spacing: VPSpace.snug)],
                      spacing: VPSpace.snug) {
                ForEach(CinemaPreset.selectablePresets) { preset in
                    CinemaSeatCard(preset: preset, isSelected: selected == preset) { choice in
                        settings.applySeating(choice)
                    }
                }
            }
        }
    }
}

struct CinemaLightRehearsal: View {
    typealias Draft = CinemaSettings.Rehearsal
    let settings: CinemaSettings
    let draft: Draft
    let canEdit: () -> Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    func edit(_ change: Draft.Edit) {
        guard canEdit() else { return }
        settings.editRehearsal(draft.id, change)
    }

    var amount: Binding<Double> {
        Binding(get: {
            guard let current = settings.rehearsal, current.id == draft.id else { return draft.amount }
            return current.amount
        }, set: { edit(.amount($0)) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.roomy) {
            EnvironmentBrowserActionLayout {
                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    Text("House Lights").font(VPFont.sectionHeader).accessibilityAddTraits(.isHeader)
                    Text("Try each scene without starting a movie. Save to use these lights next time.")
                        .font(VPFont.caption)
                        .foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } action: {
                HStack(spacing: VPSpace.tight) {
                    Button("Cancel") { edit(.cancel) }
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                    Button("Save") { edit(.save) }
                        .buttonStyle(VPButtonStyle(kind: .primary))
                        .accessibilityLabel("Save house lights")
                }
            }
            CinemaLightControls(mode: draft.mode, amount: amount) { edit(.mode($0)) }
            Divider()
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                Text("Preview lighting").font(.callout.weight(.medium)).accessibilityAddTraits(.isHeader)
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: VPSpace.tight))
                    : AnyLayout(HStackLayout(spacing: VPSpace.tight))
                layout {
                    scene(.watching, "Watching", "film")
                    scene(.paused, "Paused", "pause.fill")
                    scene(.finished, "Finished", "sun.max")
                }
            }
        }
    }

    private func scene(_ scene: Draft.Scene, _ title: String, _ icon: String) -> some View {
        let selected = draft.scene == scene
        let shape = RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous)
        return Button { edit(.scene(scene)) } label: {
            Label(title, systemImage: selected ? "checkmark" : icon)
                .font(.callout.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget)
                .foregroundStyle(selected ? Color.orange : .primary)
                .background(.white.opacity(0.06), in: shape)
                .overlay { if selected { shape.strokeBorder(.orange.opacity(0.8), lineWidth: 1.5) } }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel("Preview lights: \(title)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("cinema.preview.\(scene.rawValue)")
    }
}
#endif
