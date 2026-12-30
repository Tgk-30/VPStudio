#if os(visionOS)
import SwiftUI

/// Playback-only preferences. Neither an episode change nor a new player
/// should inherit an override. Reopening Viewing is not a new playback.
struct PlayerTitleStereo {
    struct Title: Hashable {
        let media: String
        let episode: String?
    }

    struct Fallback: Equatable {
        let session: ObjectIdentifier
        let reason: NativeMVCFallback
    }

    private var announced = Set<Title>()
    private var swappedTitle: Title?

    mutating func firstNotice(_ reason: NativeMVCFallback?, for title: Title) -> String? {
        guard let reason, announced.insert(title).inserted else { return nil }
        return reason.explanation
    }

    mutating func setSwapped(_ swapped: Bool, for title: Title) {
        swappedTitle = swapped ? title : nil
    }

    func isSwapped(for title: Title) -> Bool { swappedTitle == title }

    func rightFirst(_ authored: Bool, for title: Title) -> Bool {
        authored != isSwapped(for: title)
    }

    // Invert the effective choice *after* applying all container and layout
    // rules. Do not alter the file facts, eye aspect or projection.
    func ordered(_ source: StereoFramePacking?, for title: Title) -> StereoFramePacking? {
        guard var packing = source else { return nil }
        packing.rightEyeFirst = rightFirst(packing.rightEyeFirst, for: title)
        return packing
    }
}

struct PlayerSwapEyesControl: View {
    @Binding var swapped: Bool

    var body: some View {
        Button { swapped.toggle() } label: {
            PlayerToolsMenuRow(icon: "arrow.left.arrow.right", title: "Swap Eyes", value: swapped ? "On" : "Off")
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(swapped ? .isSelected : [])
        .accessibilityHint("Reverses the left and right views for this title.")
        .accessibilityIdentifier("player.video.swapEyes")
    }
}

extension PlayerPictureFormat {
    /// The Video Format row's value, in the window's Viewing and in a room's
    /// Room Tools alike (J52): "Auto · 3D · Side by Side", "2D", "3D · Over Under · 180°".
    var summary: String {
        let layout: String
        switch eyes {
        case .twoD: layout = "2D"
        // A flat file (or base view) is an ordinary 2D picture; only a chosen
        // Not 3D says so.
        case .mono: layout = eyeChoice == .mono && !baseView ? "Not 3D" : "2D"
        case .sideBySide, .overUnder: layout = "3D · \(eyes.title)"
        }
        let shape = projection == .flat ? layout : "\(layout) · \(projection.rawValue)"
        return eyeChoice == nil && projectionChoice == nil ? "Auto · \(shape)" : shape
    }
}

/// Bind to engine.picturePresentation. This is empty for Apple playback.
/// A window choice previews the layout; entering a room is always explicit.
/// Room Tools shows this same view (J52), so the two cannot disagree.
struct PlayerFormatChoice: View {
    @Bindable var picture: PlayerPicturePresentation
    var swapEyes: Binding<Bool>? = nil
    @Environment(AppState.self) private var state
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        if let format = picture.format, let owner = picture.formatOwner.map(ObjectIdentifier.init) {
            VStack(alignment: .leading, spacing: 10) {
                // Not "Video format": this page already is Video Format (J53).
                Text("Projection").font(.headline)
                choices(PictureProjection.allCases, selected: format.projectionChoice,
                        autoTitle: "Auto · \(format.detected.rawValue)", title: \.rawValue) {
                    guard picture.formatOwner.map(ObjectIdentifier.init) == owner else { return }
                    picture.format?.projectionChoice = $0
                }
                if !format.baseView {
                    Text("Eye layout").font(.headline)
                    // Auto, 2D, Side by Side, Over Under, then Not 3D (J53).
                    choices(PlayerPictureFormat.Eyes.allCases, selected: format.eyeChoice,
                            autoTitle: "Auto · \(format.detectedEyes.detectedTitle)", title: \.title) {
                        guard picture.formatOwner.map(ObjectIdentifier.init) == owner else { return }
                        picture.format?.eyeChoice = $0
                    }
                    if format.eyes.isPacked, let swapEyes {
                        PlayerSwapEyesControl(swapped: swapEyes)
                    }
                }
                if format.projectionChoice == nil, let suggestion = format.suggestion {
                    Button("Try \(suggestion.rawValue) from file name") {
                        guard picture.formatOwner.map(ObjectIdentifier.init) == owner else { return }
                        picture.format?.projectionChoice = suggestion
                        if !state.isImmersiveSpaceOpen { picture.openSurroundings = UUID() }
                    }
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .disabled(state.isImmersiveTransitionInFlight)
                    .accessibilityIdentifier("player.projection.suggestion")
                } else if format.projection != .flat, !state.isImmersiveSpaceOpen {
                    Button("Watch in \(format.projection.rawValue)") {
                        guard picture.formatOwner.map(ObjectIdentifier.init) == owner else { return }
                        picture.openSurroundings = UUID()
                    }
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .disabled(state.isImmersiveTransitionInFlight)
                    .accessibilityIdentifier("player.projection.enter")
                }
            }
        }
    }

    private func choices<T: Hashable>(_ values: [T], selected: T?, autoTitle: String, title: @escaping (T) -> String,
                                      select: @escaping (T?) -> Void) -> some View {
        let width: CGFloat = textSize.isAccessibilitySize ? 192 : 128
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: width), spacing: VPSpace.tight)], spacing: VPSpace.tight) {
            ForEach([nil] + values.map(Optional.some), id: \.self) { option in
                let active = option == selected
                Button { select(option) } label: {
                    Text(option.map(title) ?? autoTitle)
                        .font(.callout.weight(.medium)).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget)
                }
                .buttonStyle(VPButtonStyle(kind: active ? .selected : .tertiary))
                .accessibilityAddTraits(active ? .isSelected : [])
                // The mark sits in the corner, as on the caption presets. Beside the label it took
                // the width that "Auto · Flat" needed, and the chosen choice wrapped to two lines
                // and grew taller than its row (candidate 88, `room-video-format-ax5.jpg`).
                .overlay(alignment: .topTrailing) {
                    Image(systemName: "checkmark")
                        .font(.caption2.weight(.heavy))
                        .foregroundStyle(.white)
                        .padding(.top, 7).padding(.trailing, 8)
                        .opacity(active ? 1 : 0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
    }
}
#endif
