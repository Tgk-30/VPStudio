import SwiftUI

struct DownloadsStorageInspector: View {
    let request: DownloadStorageRequest
    let preview: DownloadsStorageSnapshot?
    let allowsReading: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var workspace = DownloadStorageWorkspace()
    @State private var refreshID: UInt64 = 0

    private struct ReadKey: Equatable {
        let request: DownloadStorageRequest
        let refreshID: UInt64
    }

    var body: some View {
        let phase: DownloadStorageWorkspace.Phase = if let preview {
            .ready(preview)
        } else if !allowsReading {
            .unavailable
        } else {
            workspace.request == request ? workspace.phase : .checking
        }
        DownloadsStorageCard(phase: phase, refresh: allowsReading && preview == nil ? { refreshID &+= 1 } : nil)
            .task(id: ReadKey(request: request, refreshID: refreshID)) {
                guard allowsReading, preview == nil else { return }
                await workspace.refresh(request)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active, allowsReading, preview == nil { refreshID &+= 1 }
            }
            .onDisappear { workspace.invalidate() }
    }
}

struct DownloadsStorageCard: View {
    let phase: DownloadStorageWorkspace.Phase
    var refresh: (() -> Void)?

    var body: some View {
        VPCard(elevation: .raised, padding: DownloadsLayoutPolicy.summaryCardPadding) {
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                HStack(spacing: VPSpace.tight) {
                    Label("Download Storage", systemImage: "internaldrive")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: VPSpace.micro)
                    if let refresh {
                        Button(action: refresh) {
                            Image(systemName: "arrow.clockwise")
                                .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
                        }
                        .buttonStyle(.plain)
                        .disabled(phase == .checking)
                        .accessibilityLabel("Refresh download storage")
                        .accessibilityIdentifier("downloads.storage.refresh")
                    }
                }
                switch phase {
                case .checking:
                    ProgressView("Checking storage…")
                        .font(.subheadline)
                case .unavailable:
                    Text("Download storage couldn’t be checked. Try refreshing.")
                        .font(.subheadline).foregroundStyle(VPColor.textSecondary)
                case let .ready(snapshot):
                    readings(snapshot)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("downloads.storage")
    }

    private func readings(_ snapshot: DownloadsStorageSnapshot) -> some View {
        let fraction = DownloadsStoragePresentationPolicy.visualFraction(
            downloadedBytes: snapshot.readyBytes, totalBytes: snapshot.totalBytes
        )
        let percentage = DownloadsStoragePresentationPolicy.percentageLabel(
            downloadedBytes: snapshot.readyBytes, totalBytes: snapshot.totalBytes
        )
        return VStack(alignment: .leading, spacing: VPSpace.tight) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: VPSpace.roomy) {
                    readyMetric(snapshot).fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    spaceMetric(snapshot).fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: VPSpace.normal) {
                    readyMetric(snapshot)
                    spaceMetric(snapshot)
                }
            }
            if let percentage {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(VPColor.contentPlane)
                        Capsule().fill(VPColor.textSecondary)
                            .frame(width: min(geometry.size.width, fraction * geometry.size.width))
                    }
                }
                .frame(height: 5)
                .accessibilityHidden(true)
                Text("\(percentage) of the download volume")
                    .font(.caption).foregroundStyle(VPColor.textSecondary)
            }
        }
    }

    private func readyMetric(_ snapshot: DownloadsStorageSnapshot) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Text(snapshot.readyBytes == 0 ? "0 bytes" : snapshot.readyBytes.formatted(.byteCount(style: .file)))
                .font(.title3.weight(.semibold))
            Text(snapshot.readyFileCount == 1 ? "1 ready video" : "\(snapshot.readyFileCount) ready videos")
                .font(.subheadline).foregroundStyle(VPColor.textSecondary)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func spaceMetric(_ snapshot: DownloadsStorageSnapshot) -> some View {
        if let available = snapshot.availableBytes {
            VStack(alignment: .leading, spacing: VPSpace.micro) {
                if available == 0 {
                    Label("No free space", systemImage: "exclamationmark.circle")
                        .font(.title3.weight(.semibold)).foregroundStyle(VPColor.warning)
                } else {
                    Text(available, format: .byteCount(style: .file)).font(.title3.weight(.semibold))
                    Text("Free on this volume").font(.subheadline).foregroundStyle(VPColor.textSecondary)
                }
            }
            .accessibilityElement(children: .combine)
        } else {
            Text("Free space unavailable").font(.subheadline).foregroundStyle(VPColor.textSecondary)
        }
    }
}
