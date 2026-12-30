import SwiftUI

struct ManualEpisodeEntry: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var chosen: EpisodePlaybackCoordinate
    @State private var isTypingNumbers = false
    @State private var season: String
    @State private var episode: String
    let isChoosing: Bool
    let onFindSources: (EpisodePlaybackCoordinate) -> Void

    init(initial: EpisodePlaybackCoordinate, isChoosing: Bool = false,
         onFindSources: @escaping (EpisodePlaybackCoordinate) -> Void) {
        _chosen = State(initialValue: initial)
        _season = State(initialValue: String(initial.season))
        _episode = State(initialValue: String(initial.episode))
        self.isChoosing = isChoosing
        self.onFindSources = onFindSources
    }

    private var coordinate: EpisodePlaybackCoordinate? {
        isTypingNumbers ? ManualEpisodeFallbackPolicy.coordinate(season: season, episode: episode) : chosen
    }

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            VStack(alignment: .leading, spacing: VPSpace.micro) {
                Label("Find an Episode by Number", systemImage: "number")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text("The episode guide isn’t available. Choose a season and episode to search your local indexers without starting playback.")
                    .font(.subheadline)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let fields = textSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.tight))
                : AnyLayout(HStackLayout(spacing: VPSpace.normal))
            fields {
                if isTypingNumbers {
                    numberField("Season", value: $season, identifier: "detail.manualEpisode.season")
                    numberField("Episode", value: $episode, identifier: "detail.manualEpisode.episode")
                } else {
                    numberStepper(.season, value: chosen.season)
                    numberStepper(.episode, value: chosen.episode)
                }
            }
            .disabled(isChoosing)
            Text("Use Season 0 for specials. Episode numbers start at 1.")
                .font(.caption)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if coordinate == nil {
                Text("Enter a season from 0 to 999 and an episode from 1 to 10,000.")
                    .font(.caption)
                    .foregroundStyle(VPColor.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            FlowLayout(spacing: VPSpace.tight) {
                Button(action: submit) {
                    if isChoosing {
                        ProgressView("Checking saved progress…")
                    } else {
                        Label("Find Sources", systemImage: "magnifyingglass")
                    }
                }
                .buttonStyle(VPButtonStyle(kind: .primary))
                .disabled(coordinate == nil || isChoosing)
                .accessibilityIdentifier("detail.manualEpisode.findSources")
                Button(isTypingNumbers ? "Use Steppers" : "Type Numbers", systemImage: isTypingNumbers ? "plusminus" : "keyboard") {
                    toggleEntryMode()
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .disabled(isChoosing)
            }
        }
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(.rest)
    }

    private func numberStepper(_ field: ManualEpisodeFallbackPolicy.Field, value: Int) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Text(field.rawValue)
                .font(.subheadline.weight(.semibold))
                .accessibilityHidden(true)
            HStack(spacing: VPSpace.tight) {
                stepButton(field, forward: false)
                Text(value, format: .number.grouping(.never))
                    .font(.title3.weight(.semibold).monospacedDigit())
                    .accessibilityLabel("\(field.rawValue) \(value)")
                    .frame(maxWidth: .infinity)
                stepButton(field, forward: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func stepButton(_ field: ManualEpisodeFallbackPolicy.Field, forward: Bool) -> some View {
        let next = ManualEpisodeFallbackPolicy.step(chosen, field: field, forward: forward)
        return Button {
            if let next { chosen = next }
        } label: {
            Image(systemName: forward ? "plus" : "minus")
                .font(.body.weight(.semibold))
                .frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
                .background(VPColor.neutral.opacity(0.09), in: VPPillShape())
                .contentShape(VPPillShape())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .disabled(next == nil)
        .accessibilityLabel("\(forward ? "Next" : "Previous") \(field.rawValue.lowercased())")
    }

    private func toggleEntryMode() {
        if isTypingNumbers {
            if let coordinate { chosen = coordinate }
        } else {
            season = String(chosen.season)
            episode = String(chosen.episode)
        }
        isTypingNumbers.toggle()
    }

    private func numberField(_ title: String, value: Binding<String>, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .accessibilityHidden(true)
            TextField(title, text: value)
                #if os(visionOS) || os(iOS)
                .keyboardType(.numberPad)
                #endif
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
                .frame(minHeight: VPSpace.minTapTarget)
                .accessibilityLabel(title)
                .accessibilityIdentifier(identifier)
                .onSubmit(submit)
        }
    }

    private func submit() {
        guard !isChoosing, let coordinate else { return }
        onFindSources(coordinate)
    }
}
