import SwiftUI

extension FranchiseTimeline.Length {
    var title: String {
        switch self {
        case .full: "Full order"
        case .highlights: "Highlights"
        case .essentials: "Essentials"
        }
    }

    var explanation: String {
        switch self {
        case .full: "Every title in this timeline."
        case .highlights: "Essential and recommended titles. Numbers follow the full order."
        case .essentials: "Only essential titles. Numbers follow the full order."
        }
    }
}

struct FranchiseLengthControl: View {
    let plan: FranchiseTimeline.Plan
    let choose: (FranchiseTimeline.Length) -> Void

    var body: some View {
        if plan.lengths.count > 1 {
            VStack(alignment: .leading, spacing: 10) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { choices }.fixedSize(horizontal: true, vertical: false)
                    VStack(spacing: 8) { choices }
                }
                if plan.length != .full {
                    Text(plan.length.explanation)
                        .font(.callout).foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var choices: some View {
        ForEach(plan.lengths, id: \.self) { length in
            let selected = length == plan.length
            Button { choose(length) } label: {
                HStack(spacing: 10) {
                    if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
                    Text(length.title).fontWeight(.semibold)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Text("\(plan.count(length))").monospacedDigit()
                        .foregroundStyle(selected ? VPColor.accentLight : VPColor.textSecondary)
                }
                .font(.callout)
                .padding(.horizontal, 17).padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget)
                .background((selected ? VPColor.accentLight : VPColor.neutral).opacity(selected ? 0.16 : 0.065),
                            in: .rect(cornerRadius: VPRadius.control))
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous).strokeBorder(VPColor.accentLight.opacity(0.6))
                    }
                }
                .contentShape(.rect(cornerRadius: VPRadius.control))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(length.title), \(plan.count(length)) titles")
            .accessibilityHint(length.explanation)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("guide.length.\(length)")
        }
    }
}

/// Keep order switching and Find within reach even hundreds of steps down.
struct FranchiseOrderBar: View {
    let guide: FranchiseGuide
    @Bindable var browser: ServiceBrowser
    @State private var finding = false

    private var worlds: [FranchiseTimeline.Continuity] {
        guard let timeline = browser.timeline else { return [] }
        let ids = Set(timeline.order.items.compactMap(\.continuityId))
        return timeline.continuities.filter { ids.contains($0.id) }
    }

    private var orderSummary: String {
        let name = guide.orders.first { $0.id == browser.orderID }?.name ?? guide.name
        return browser.plan.length == .full ? name : "\(name) · \(browser.plan.length.title)"
    }

    private var orderMenu: some View {
        Menu {
            VPPicker("Watch order", selection: $browser.orderID) {
                ForEach(guide.orders) { Text($0.name).tag($0.id) }
            }
            if let revision = browser.timeline?.revision, browser.plan.lengths.count > 1 {
                Divider()
                VPPicker("Include", selection: Binding(
                    get: { browser.plan.length },
                    set: { browser.chooseLength($0, revision: revision) }
                )) {
                    ForEach(browser.plan.lengths, id: \.self) { length in
                        Text("\(length.title) · \(browser.plan.count(length))").tag(length)
                    }
                }
            }
        } label: {
            Label(orderSummary, systemImage: "list.number")
        }
        .accessibilityIdentifier("guide.order")
    }

    @ViewBuilder private var continuity: some View {
        let available = worlds
        if available.count > 1 || browser.continuity != nil {
            VPPicker("Continuity", selection: $browser.continuity) {
                Text("All timelines").tag(nil as String?)
                ForEach(available, id: \.id) { Text($0.name).tag(Optional($0.id)) }
            }
        }
    }

    private var find: some View {
        Button { finding = true } label: { Label("Find a title", systemImage: "magnifyingglass") }
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .accessibilityIdentifier("guide.find")
            .disabled(browser.timeline?.order.items.isEmpty != false)
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                orderMenu.fixedSize()
                continuity.pickerStyle(.menu).fixedSize()
                Spacer(minLength: 8)
                find.fixedSize()
            }
            HStack {
                orderMenu.labelStyle(.iconOnly)
                Text(orderSummary).font(.headline).lineLimit(2)
                Spacer()
                if worlds.count > 1 || browser.continuity != nil {
                    Menu { continuity.pickerStyle(.inline) } label: {
                        Label("Continuity", systemImage: "line.3.horizontal.decrease")
                    }.labelStyle(.iconOnly)
                }
                find.labelStyle(.iconOnly)
            }
        }
        .sheet(isPresented: $finding) {
            if let timeline = browser.timeline {
                FranchiseFinder(timeline: timeline, plan: browser.plan) { row in
                    browser.locate(row, revision: timeline.revision)
                }
                .id(timeline.revision)
            }
        }
        .onChange(of: browser.timeline?.revision) { finding = false }
    }
}

struct FranchiseFinder: View {
    let timeline: FranchiseTimeline
    let plan: FranchiseTimeline.Plan
    let select: (FranchiseTimeline.Entry) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        let matches = timeline.find(query)
        let visible = Set(plan.rows.map(\.position))
        NavigationStack {
            List(matches) { item in
                GuideStep(item: item, opening: false, failed: false,
                          jump: visible.contains(item.position) ? .withinPlan : .fullOrder) {
                    select(item)
                    dismiss()
                }
                .listRowSeparator(.hidden)
            }
            .overlay {
                if matches.isEmpty { ContentUnavailableView.search(text: query) }
            }
            .searchable(text: $query, prompt: "Title, season, year or #step")
            .navigationTitle("Jump to a title")
            .toolbar { ToolbarItem(placement: .cancellationAction) { VPDismissButton("Cancel").buttonStyle(VPBarButtonStyle(isText: true)) } }
        }
    }
}
