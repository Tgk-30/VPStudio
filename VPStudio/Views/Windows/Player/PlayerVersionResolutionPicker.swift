#if os(visionOS)
import SwiftUI

/// Refines the versions list, not the rate or resolution of the current video.
/// A source still has to be chosen and checked by the normal switching flow.
struct PlayerVersionResolutionPicker: View {
    let options: [VideoQuality]
    let selection: VideoQuality?
    let onChange: (VideoQuality?) -> Void

    init(options: [VideoQuality], selection: VideoQuality?, onChange: @escaping (VideoQuality?) -> Void) {
        self.options = options
        self.selection = selection
        self.onChange = onChange
    }

    init(ready search: TorrentSearchState) {
        // The summary includes admitted formats beyond the visible page.
        var filters = search.pickerFilters
        filters.instantOnly = true
        self.init(options: search.pickerSummary.resolutionOptions(for: filters), selection: filters.quality) { quality in
            var current = search.pickerFilters
            current.instantOnly = true
            guard current.quality != quality else { return }
            // The indexer or a change of engine may have removed this format.
            if let quality, !search.pickerSummary.resolutionOptions(for: current).contains(quality) { return }
            current.quality = quality
            search.setPickerFilters(current)
        }
    }

    var choices: [VideoQuality] {
        guard selection != nil || options.count > 1 else { return [] }
        var values = options.filter { $0 != .unknown }
        // Keep a vanished choice visible and removable without widening
        // the search or silently restoring a different resolution.
        if let selection, !values.contains(selection) {
            values.append(selection)
            values.sort(by: >)
        }
        return values
    }

    var body: some View {
        let values = choices
        if !values.isEmpty {
            FlowLayout(spacing: VPSpace.tight, wrapsWideItems: true) {
                button(nil, title: "All")
                ForEach(values, id: \.self) { quality in
                    button(quality, title: quality == .unknown ? "Unknown" : quality.rawValue)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Filter versions by resolution")
        }
    }

    private func button(_ quality: VideoQuality?, title: String) -> some View {
        let selected = selection == quality
        return Button {
            if !selected { onChange(quality) }
        } label: {
            Text(title).fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(VPButtonStyle(kind: selected ? .selected : .secondary))
        .accessibilityLabel(quality == nil ? "All resolutions" : "\(title) resolution")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint("Filters versions without changing playback.")
        .accessibilityIdentifier("player.versions.resolution.\(quality?.rawValue ?? "all")")
    }
}
#endif
