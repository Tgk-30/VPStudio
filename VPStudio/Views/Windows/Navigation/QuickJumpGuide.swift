import SwiftUI

/// Optional help, not another gate in front of Home. Start any task from its
/// own page; the browser rechecks the destination when the sheet dismisses.
enum QuickJumpLesson: CaseIterable {
    case connect, find, playback, library, captions, theater, personalize

    var title: String {
        switch self {
        case .connect: "Connect your catalog"
        case .find: "Go straight to an episode"
        case .playback: "Pick a version"
        case .library: "Pick up where you left off"
        case .captions: "Read the dialogue"
        case .theater: "Watch in Apple Theater"
        case .personalize: "Make it yours"
        }
    }

    var icon: String {
        switch self {
        case .connect: "rectangle.connected.to.line.below"
        case .find: "magnifyingglass"
        case .playback: "play.rectangle"
        case .library: "bookmark"
        case .captions: "captions.bubble"
        case .theater: "mountain.2"
        case .personalize: "paintpalette"
        }
    }

    var explanation: String {
        switch self {
        case .connect:
            "Sign in to a YAWF Stream server, or use Guided Setup for your own providers. Metadata finds titles. Streaming providers and search sources find playable versions."
        case .find:
            "Add the season and episode after a show’s name, like “Severance S2E4”. If several shows share a name, include the year in parentheses."
        case .playback:
            "Choose a direct or cached version to avoid waiting for a download. In Playback, choose Instant Streams First to put those choices ahead of slower ones."
        case .library:
            "Use Watchlist to save a title for later. History keeps your local viewing progress. Server profiles have their own lists, separate from this device."
        case .captions:
            "Choose a preferred language and text style in Subtitles. During a movie, open Subtitles to see available tracks or find a separate file."
        case .theater:
            "Use Apple's player for Apple Theater. With a compatible video, choose Expand, then use the mountain button to choose an Apple Environment. VPStudio Player can’t expand into Apple Theater."
        case .personalize:
            "Change the size of posters and text, choose a theme, or rearrange the tabs. Press and hold Settings to reopen Quick Jump without a keyboard."
        }
    }

    func links(_ preferences: VPNavigationPreferences) -> [QuickJump] {
        let options: [QuickJump] = switch self {
        case .connect: [.setting(.yawfStream), .setup]
        case .find: [.tab(.search)]
        case .playback, .theater: [.setting(.player)]
        case .library: [.list(.watchlist), .list(.history)]
        case .captions: [.setting(.subtitles)]
        case .personalize: [.setting(.appearance)]
        }
        let available = options.filter { option in
            switch option {
            case .tab(let tab): preferences.isVisible(tab)
            case .list: preferences.isVisible(.library)
            default: true
            }
        }
        return available.isEmpty ? [.setting(.appearance)] : available
    }
}

struct QuickJumpWelcome: View {
    let choose: (QuickJump) -> Void
    let done: () -> Void
    @State private var index = 0

    var body: some View {
        let steps = QuickJumpLesson.allCases
        let last = index == steps.count - 1
        VStack(spacing: VPSpace.normal) {
            ScrollView {
                QuickJumpLessonCard(lesson: steps[index], preferences: VPNavigationStore.shared.preferences, choose: choose)
                    .padding(VPSpace.roomy)
            }
            .id(index)
            .scrollBounceBehavior(.basedOnSize)
            HStack(spacing: VPSpace.normal) {
                Button("Previous", systemImage: "chevron.backward") {
                    if index > 0 { index -= 1 }
                }
                .labelStyle(.iconOnly)
                .keyboardShortcut(.leftArrow, modifiers: [])
                .disabled(index == 0)
                Text("\(index + 1) / \(steps.count)")
                    .font(.callout.monospacedDigit())
                    .accessibilityLabel("Step \(index + 1) of \(steps.count)")
                Spacer(minLength: 0)
                Button(last ? "Done" : "Next") {
                    if index < steps.count - 1 { index += 1 } else { done() }
                }
                .buttonStyle(VPButtonStyle(kind: .primary))
                .keyboardShortcut(.rightArrow, modifiers: [])
            }
            .padding(.horizontal, VPSpace.roomy)
            .padding(.bottom, VPSpace.normal)
        }
    }
}

struct QuickJumpLessonCard: View {
    let lesson: QuickJumpLesson
    let preferences: VPNavigationPreferences
    let choose: (QuickJump) -> Void

    var body: some View {
        let links = lesson.links(preferences)
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            Image(systemName: lesson.icon)
                .font(.system(size: 38, weight: .medium))
                .foregroundStyle(VPColor.accentLight)
                .frame(width: 90, height: 80)
                .background(VPColor.accent.opacity(0.15), in: RoundedRectangle(cornerRadius: VPRadius.card, style: .continuous))
                .accessibilityHidden(true)
            Text(lesson.title).font(.title.bold()).accessibilityAddTraits(.isHeader)
            Text(lesson.explanation).font(.body)
            if links == [.setting(.appearance)], lesson != .personalize {
                Text("This tab is hidden. You can show it again in Appearance.")
                    .font(.callout.weight(.medium))
            }
            VStack(alignment: .leading, spacing: VPSpace.micro) {
                ForEach(links, id: \.self) { link in
                    Button { choose(link) } label: {
                        HStack(spacing: VPSpace.normal) {
                            Label(link.title, systemImage: link.symbol)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "arrow.up.forward").accessibilityHidden(true)
                        }
                        .font(.body.weight(.medium))
                        .padding(VPSpace.normal)
                        .frame(minHeight: VPSpace.minTapTarget)
                        .background(.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    #if os(visionOS)
                    .hoverEffect(.highlight)
                    #endif
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
