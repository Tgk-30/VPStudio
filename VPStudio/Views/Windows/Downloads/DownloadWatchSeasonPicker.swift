import SwiftUI

struct DownloadWatchSeasonPicker: View {
    let title: String
    let current: DownloadWatchSeasonSlice.Option
    let options: [DownloadWatchSeasonSlice.Option]
    let select: (DownloadWatchSeason) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showsSeasons = false

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.micro))
            : AnyLayout(HStackLayout(spacing: VPSpace.snug))
        layout {
            Button { showsSeasons = true } label: {
                HStack(spacing: VPSpace.tight) {
                    Text(current.id.title)
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.down")
                        .font(.caption.bold())
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .accessibilityLabel("Choose season for \(title)")
            .accessibilityValue(current.id.title)
            .accessibilityIdentifier("downloads.watch.seasonPicker")
            .vpPopover(isPresented: $showsSeasons) {
                VStack(alignment: .leading, spacing: VPSpace.normal) {
                    VStack(alignment: .leading, spacing: VPSpace.micro) {
                        Text("Saved seasons")
                            .font(VPFont.title2)
                            .accessibilityAddTraits(.isHeader)
                        Text(title)
                            .font(VPFont.body)
                            .foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    ScrollView {
                        DownloadWatchSeasonChoices(options: options, selected: current.id) { season in
                            select(season)
                            showsSeasons = false
                        }
                    }
                }
                .padding(VPSpace.normal)
                .frame(idealWidth: 360, maxWidth: 480, maxHeight: 460)
            }
            Text(current.fileCountLabel)
                .font(VPFont.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct DownloadWatchSeasonChoices: View {
    let options: [DownloadWatchSeasonSlice.Option]
    let selected: DownloadWatchSeason
    let select: (DownloadWatchSeason) -> Void

    var body: some View {
        VStack(spacing: VPSpace.tight) {
            ForEach(options) { option in
                let isSelected = option.id == selected
                Button { select(option.id) } label: {
                    HStack(alignment: .center, spacing: VPSpace.normal) {
                        VStack(alignment: .leading, spacing: VPSpace.micro) {
                            Text(option.id.title).font(VPFont.bodyEmphasis)
                            Text(option.fileCountLabel).font(VPFont.caption)
                                .foregroundStyle(.secondary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: VPSpace.tight)
                        if isSelected {
                            Image(systemName: "checkmark")
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityLabel(option.id.title)
                .accessibilityValue(option.fileCountLabel)
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            }
        }
        .padding(.vertical, VPSpace.micro)
    }
}
