import SwiftUI

/// The one kind of row in Subtitle Tools, and in Tools > Playback Settings.
///
/// A symbol centred in a column of fixed width, the name, a line below it, and a
/// chevron when the row opens a page. Rows of three kinds stood here, and their names began at three different edges.
///
/// It draws its own chevron, so that a link and a button look the same: hide the list's
/// (`navigationLinkIndicatorVisibility(.hidden)`) where it is used in a link.
struct PlayerSubtitleToolRow: View {
    let title: LocalizedStringKey
    let symbol: String
    var detail: String?
    var opensPage = false
    /// The symbol stands on a sample of the caption's own colours.
    var sample: SubtitleTextAppearance?
    @ScaledMetric(relativeTo: .body) private var textSize = 17.0

    init(_ title: LocalizedStringKey, symbol: String, detail: String? = nil, opensPage: Bool = false,
         sample: SubtitleTextAppearance? = nil) {
        self.title = title
        self.symbol = symbol
        self.detail = detail
        self.opensPage = opensPage
        self.sample = sample
    }

    /// 34 points at the standard size. It grows with the text to 60, so that the words keep their room.
    static func column(textSize: CGFloat) -> CGFloat { min(60, max(34, textSize * 1.45)) }

    var body: some View {
        let column = Self.column(textSize: textSize)
        HStack(spacing: VPSpace.tight) {
            Image(systemName: symbol)
                .font(.system(size: min(textSize, column / 1.6), weight: sample == nil ? .regular : .semibold))
                .foregroundStyle(sample?.textColor ?? VPColor.textPrimary)
                .frame(width: column, height: column)
                .background(sample?.backgroundColor ?? .clear, in: RoundedRectangle(cornerRadius: VPRadius.caption, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.medium))
                if let detail {
                    // The system's secondary grey stands at 3.1 to 1 on this near black page; this one is above 4.5.
                    Text(detail).font(.caption).foregroundStyle(VPColor.textSecondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if opensPage {
                Image(systemName: "chevron.forward").font(.caption.weight(.semibold)).foregroundStyle(VPColor.textSecondary)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: VPSpace.minTapTarget, alignment: .leading)
        .contentShape(Rectangle())
    }
}
