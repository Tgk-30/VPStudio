import SwiftUI

extension HDRPreference {
    // Describe the release label used for ranking, not the display output.
    var fileTagPreference: String {
        switch self {
        case .auto: "Auto"
        case .dolbyVision: "Dolby Vision"
        case .hdr10: "HDR10 / HDR10+"
        }
    }
}

enum PlaybackSettingsPage: String, CaseIterable, Hashable {
    case watching, streams, picture, more

    var title: String {
        switch self {
        case .watching: "Watching"
        case .streams: "Streams"
        case .picture: "Picture & Sound"
        case .more: "Apps & Privacy"
        }
    }

    var symbol: String {
        switch self {
        case .watching: "play.rectangle"
        case .streams: "line.3.horizontal.decrease"
        case .picture: "hifispeaker"
        case .more: "app.badge"
        }
    }

    var hint: String {
        switch self {
        case .watching: "Default player, speed, subtitles and next episode"
        case .streams: "Instant streams, quality and data limits"
        case .picture: "HDR, audio formats, default volume and hardware decoding"
        case .more: "External player, guest mode, navigation and diagnostics"
        }
    }
}

/// A specific search result is a destination, not a pending change to a preference.
/// Retain it in the navigation path even if the search field is cleared on push.
enum PlaybackSettingsRoute: Hashable {
    case page(PlaybackSettingsPage)
    case controls

    var title: String {
        switch self {
        case .controls: "Player Controls"
        case .page(.watching): "Playback"
        case .page(.streams): "Streams & Quality"
        case .page(.picture): "Picture & Sound"
        case .page(.more): "Player Apps & Privacy"
        }
    }

    var hint: String {
        switch self {
        case .controls: "Dock layout, size, timing, seeking and shortcuts"
        case .page(let page): page.hint
        }
    }

    var symbol: String {
        switch self {
        case .controls: "slider.horizontal.3"
        case .page(let page): page.symbol
        }
    }

    // Match words within one destination. In particular, "audio language"
    // belongs to Subtitles, not to the Atmos / hardware page.
    private static let terms: [(PlaybackSettingsRoute, String)] = [
        (.page(.watching), "default player engine mode watching avplayer vpstudio player ksplayer direct apple theater theatre cinema expand expanded view environments auto play autoplay next episode speed rate start show subtitles off remember choices per title"),
        (.controls, "customize player controls dock position layout title size timeline timing seek seeking skip gestures double tap shortcuts keyboard auto hide compact"),
        (.page(.streams), "streams quality preferred instant first cached ready only show direct play sources source find filters filter preset custom data saver bandwidth limits maximum minimum file size gb 720p 1080p 4k seeders cam hide confirmed downloads"),
        (.page(.picture), "picture sound preferred hdr dolby vision atmos spatial audio vpstudio player ksplayer hardware decoding deinterlacing match display to film trial default volume use last prefer surround sources files tagged dv hdr10 truehd and dts hd formats"),
        (.page(.more), "external player app apps open new streams with infuse vlc skybox moonplayer custom url scheme template guest mode privacy diagnostics runtime navigation layout sidebar order visibility start screen"),
    ]
    private static let index = terms.map { ($0.0, $0.1.split(separator: " ")) }

    static func match(_ query: String) -> Self? {
        guard !query.isEmpty else { return nil }
        let words = query.lowercased().split { !$0.isLetter && !$0.isNumber }
            .filter { $0 != "settings" && $0 != "playback" && $0 != "player" }
        guard !words.isEmpty else { return nil }
        // "Downloads" is a tab, not a request to hide downloads from sources.
        if words.count == 1, let word = words.first,
           ("downloads".hasPrefix(word) || "environments".hasPrefix(word) || "subtitles".hasPrefix(word)) { return nil }
        if let exact = index.first(where: { _, keys in words.allSatisfy(keys.contains) }) { return exact.0 }
        return index.first { _, keys in
            words.allSatisfy { word in keys.contains { word.count < 3 ? $0 == word : $0.hasPrefix(word) } }
        }?.0
    }

    @MainActor @ViewBuilder
    var destination: some View {
        switch self {
        case .controls: PlayerCustomizationView()
        case .page(let page): PlayerSettingsView(initialPage: page)
        }
    }
}

struct PlaybackSettingsPicker: View {
    @Binding var selection: PlaybackSettingsPage

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.tight) {
                ForEach(PlaybackSettingsPage.allCases, id: \.self) { page in
                    button(page).fixedSize(horizontal: true, vertical: false)
                }
            }
            Grid(horizontalSpacing: VPSpace.tight, verticalSpacing: VPSpace.tight) {
                GridRow { button(.watching); button(.streams) }
                GridRow { button(.picture); button(.more) }
            }
            VStack(spacing: VPSpace.tight) {
                ForEach(PlaybackSettingsPage.allCases, id: \.self) { page in button(page) }
            }
        }
    }

    private func button(_ page: PlaybackSettingsPage) -> some View {
        let selected = selection == page
        return Button { selection = page } label: {
            HStack(spacing: VPSpace.tight) {
                Image(systemName: page.symbol).accessibilityHidden(true)
                Text(page.title).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget)
        }
        .buttonStyle(VPButtonStyle(kind: selected ? .selected : .secondary))
        .accessibilityHint(page.hint)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("settings.playback.page." + page.rawValue)
    }
}
