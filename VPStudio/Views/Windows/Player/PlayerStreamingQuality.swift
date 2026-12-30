#if os(visionOS)
import AVFoundation
import SwiftUI

@MainActor
protocol StreamingQualityTarget: AnyObject {
    var preferredMaximumResolution: CGSize { get set }
    var presentationSize: CGSize { get }
    func videoSizes() async throws -> [CGSize]
}

extension AVPlayerItem: StreamingQualityTarget {
    func videoSizes() async throws -> [CGSize] {
        guard status == .readyToPlay, let urlAsset = asset as? AVURLAsset else { return [] }
        return try await urlAsset.load(.variants).compactMap { $0.videoAttributes?.presentationSize }
    }
}

/// A replacement can be preparing while the current movie is still on screen.
/// Both get saved limits, but each owns its own optional, tighter ceiling.
@MainActor
final class PlayerStreamingQuality {
    private var items: [Item] = []
    private var limits: SourceFilterOptions?
    private var revision = 0
    private var appliedRevision = 0

    func item(for target: any StreamingQualityTarget) -> Item? {
        items.first { $0.target === target }
    }

    func bind(_ target: any StreamingQualityTarget, read: @escaping @MainActor () async throws -> SourceFilterOptions) async {
        items.removeAll { $0.target == nil }
        if item(for: target) == nil {
            let item = Item(target: target)
            items.append(item)
            if let limits { item.apply(limits) }
        }
        if limits == nil { await refresh(timeout: .milliseconds(200), read: read) }
    }

    func refresh(timeout: Duration = PlayerPlaybackSettingsRead.budget,
                 read: @escaping @MainActor () async throws -> SourceFilterOptions) async {
        revision &+= 1
        let request = revision
        // Cancelling the Picture task must not discard a pending save notification.
        guard let updated = try? await PlayerPlaybackSettingsRead.value(timeout: timeout, read: read),
              request > appliedRevision else { return }
        appliedRevision = request
        limits = updated
        for item in items { item.apply(updated) }
    }

    @MainActor @Observable
    final class Item {
        let id = UUID()
        @ObservationIgnored fileprivate weak var target: (any StreamingQualityTarget)?
        private var sizes: [CGSize] = []
        private(set) var maximum: CGSize?
        private(set) var selection: CGSize?
        private var hasLimits = false

        fileprivate init(target: any StreamingQualityTarget) {
            self.target = target
        }

        fileprivate func apply(_ limits: SourceFilterOptions) {
            hasLimits = true
            maximum = Self.resolution(for: limits.effectiveMaximumQuality)
            if let selection, !choices.contains(selection) { self.selection = nil }
            publish()
        }

        static func resolution(for maximum: VideoQuality?) -> CGSize? {
            switch maximum {
            case .uhd4k: CGSize(width: 3840, height: 2160)
            case .hd1080p: CGSize(width: 1920, height: 1080)
            case .hd720p: CGSize(width: 1280, height: 720)
            case .sd480p: CGSize(width: 854, height: 480)
            case .sd: CGSize(width: 640, height: 360)
            case .unknown, nil: nil
            }
        }

        // Only on opening Picture or after a sustained stall, never on startup.
        func loadChoices() async {
            guard sizes.isEmpty, let target, let variants = try? await target.videoSizes(),
                  !Task.isCancelled else { return }
            let rounded = variants.map { CGSize(width: $0.width.rounded(.up), height: $0.height.rounded(.up)) }
            sizes = Set(rounded.filter {
                $0.width >= 1 && $0.height >= 1 && Int(exactly: $0.width) != nil && Int(exactly: $0.height) != nil
            })
                .sorted { $0.width == $1.width ? $0.height > $1.height : $0.width > $1.width }
        }

        // Auto already covers the highest allowed size. Offer only a ceiling
        // that would actually exclude at least one other advertised rendition.
        var choices: [CGSize] {
            guard hasLimits else { return [] }
            let allowed = sizes.filter { size in
                guard let maximum else { return true }
                return size.width <= maximum.width && size.height <= maximum.height
            }
            guard let highest = allowed.first else { return [] }
            let tallest = allowed.map(\.height).max() ?? highest.height
            return allowed.filter { $0.width < highest.width || $0.height < tallest }
        }

        func select(_ size: CGSize?) {
            guard !choices.isEmpty else { return }
            if let size, !choices.contains(size) { return }
            selection = size
            publish()
        }

        struct Reduction: Equatable {
            let itemID: UUID
            let limit: CGSize
            let previous: CGSize?
            let maximum: CGSize?

            var label: String { "\(Int(limit.height))p" }
        }

        /// Auto may have already stepped down. Never suggest a larger picture
        /// than the one being presented, even on a nominally 4K stream.
        var suggestedReduction: Reduction? {
            guard let size = target?.presentationSize, size.width.isFinite, size.height.isFinite,
                  let limit = choices.first(where: { candidate in
                      guard candidate.width <= size.width, candidate.height < size.height else { return false }
                      guard let selection else { return true }
                      return candidate.width <= selection.width && candidate.height < selection.height
                  }) else { return nil }
            return Reduction(itemID: id, limit: limit, previous: selection, maximum: maximum)
        }

        func canUndo(_ reduction: Reduction) -> Bool {
            guard target != nil, reduction.itemID == id, selection == reduction.limit,
                  maximum == reduction.maximum else { return false }
            return reduction.previous.map { choices.contains($0) } ?? true
        }

        func changeLimit(_ reduction: Reduction, undo: Bool) -> Bool {
            guard undo ? canUndo(reduction) : suggestedReduction == reduction else { return false }
            select(undo ? reduction.previous : reduction.limit)
            return true
        }

        private func publish() {
            let size = selection ?? maximum ?? .zero
            if let target, target.preferredMaximumResolution != size {
                target.preferredMaximumResolution = size
            }
        }
    }
}

struct PlayerStreamingQualityControl: View {
    let item: PlayerStreamingQuality.Item
    let isCurrent: () -> Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var optionWidth: CGFloat = 136

    var body: some View {
        let choices = item.choices
        if !choices.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                summary
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                PlayerToolsGrid(minimumWidth: max(136, optionWidth), singleColumn: typeSize.isAccessibilitySize) {
                    option(nil)
                    ForEach(choices, id: \.self) { option($0) }
                }
                .id(item.id)
            }
            .padding(.vertical, 6)
        }
    }

    var summary: some View {
        HStack(spacing: 12) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Streaming Quality").font(.headline)
                Text(title(item.selection)).font(.subheadline).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func option(_ size: CGSize?) -> some View {
        let selected = item.selection == size
        let shape = RoundedRectangle(cornerRadius: VPRadius.control)
        return Button {
            choose(size)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.body)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    if let size {
                        Text("Up to").font(.caption)
                        Text(verbatim: "\(Int(size.width)) × \(Int(size.height))")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                    } else {
                        Text("Auto").font(.subheadline.weight(.semibold))
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, maxHeight: .infinity, alignment: .leading)
            .foregroundStyle(Color.white)
            // The chosen quality is the plum selection (J48), not a white fill.
            .background {
                if selected { VPNavSelectionBackground(isSelected: true, shape: shape) }
                else { shape.fill(Color.white.opacity(0.09)) }
            }
            .contentShape(shape)
            .hoverEffect(.highlight)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title(size)))
        .accessibilityHint("Sets a preferred maximum for this stream only.")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    func choose(_ size: CGSize?) {
        if isCurrent() { item.select(size) }
    }

    private func title(_ size: CGSize?) -> String {
        guard let size else {
            guard let limit = item.maximum else { return "Auto" }
            return "Auto · Up to \(Int(limit.height))p"
        }
        return "Up to \(Int(size.width)) × \(Int(size.height))"
    }
}
#endif
