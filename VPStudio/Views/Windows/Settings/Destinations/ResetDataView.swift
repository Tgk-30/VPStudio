import SwiftUI

enum ResetDataPolicy {
    struct DeletionItem: Equatable, Sendable {
        let icon: String
        let title: String
    }

    static let requiredConfirmationPhrase = "RESET"
    static let resetButtonTitle = "Reset Everything"
    static let progressAccessibilityLabel = "Reset in progress"

    static let deletionItems: [DeletionItem] = [
        DeletionItem(icon: "key.fill", title: "API Keys & Credentials"),
        DeletionItem(icon: "clock.fill", title: "Watch History & Library"),
        DeletionItem(icon: "arrow.down.circle.fill", title: "Downloads"),
        DeletionItem(icon: "mountain.2.fill", title: "Environment Assets"),
        DeletionItem(icon: "gearshape.fill", title: "All Settings"),
    ]

    static func normalizedConfirmationText(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func canExecuteReset(confirmationText: String, isResetting: Bool = false) -> Bool {
        guard !isResetting else { return false }
        return normalizedConfirmationText(confirmationText)
            .caseInsensitiveCompare(requiredConfirmationPhrase) == .orderedSame
    }
}

enum ResetDataStep: Int, CaseIterable {
    case warning = 0
    case secondConfirmation = 1
    case finalConfirmation = 2
}

struct ResetDataFlow: Equatable {
    private(set) var step: ResetDataStep
    var confirmationText: String
    private(set) var isResetting: Bool

    init(step: ResetDataStep = .warning, confirmationText: String = "", isResetting: Bool = false) {
        self.step = step
        self.confirmationText = confirmationText
        self.isResetting = isResetting
    }

    var canNavigate: Bool { !isResetting }
    var canExecuteReset: Bool {
        step == .finalConfirmation && ResetDataPolicy.canExecuteReset(
            confirmationText: confirmationText, isResetting: isResetting
        )
    }
    var statusLabel: String {
        isResetting ? ResetDataPolicy.progressAccessibilityLabel : "Step \(step.rawValue + 1) of \(ResetDataStep.allCases.count)"
    }

    mutating func advance() {
        guard canNavigate, let next = ResetDataStep(rawValue: step.rawValue + 1) else { return }
        step = next
    }

    mutating func goBack() {
        guard canNavigate, let previous = ResetDataStep(rawValue: step.rawValue - 1) else { return }
        confirmationText = ""
        step = previous
    }

    mutating func cancel() -> Bool {
        guard canNavigate else { return false }
        confirmationText = ""
        return true
    }

    mutating func beginReset() -> Bool {
        guard canExecuteReset else { return false }
        isResetting = true
        return true
    }

    mutating func resetFailed() {
        isResetting = false
    }
}

struct ResetDataView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var flow: ResetDataFlow
    @State private var resetError: String?
    @State private var didRunQAAutoReset = false

    init(initialStep: ResetDataStep = .warning, initialConfirmationText: String = "", initialIsResetting: Bool = false) {
        _flow = State(initialValue: ResetDataFlow(
            step: initialStep, confirmationText: initialConfirmationText, isResetting: initialIsResetting
        ))
    }

    private var canExecuteReset: Bool {
        flow.canExecuteReset
    }

    var body: some View {
        VPPageShell(title: "Reset All Data") {
            VPCard(elevation: .hero) {
                VStack(spacing: VPSpace.roomy) {
                    stepContent
                        .frame(maxWidth: .infinity)
                        .animation(.easeInOut(duration: 0.3), value: flow.step)

                    if let resetError {
                        errorBanner(resetError)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
            }
        }
        .safeAreaInset(edge: .top) { navigationHeader }
        .interactiveDismissDisabled(flow.isResetting)
        .navigationBarBackButtonHidden(flow.isResetting)
        .onAppear {
            guard QARuntimeOptions.autoExecuteReset else { return }
            guard !didRunQAAutoReset else { return }
            didRunQAAutoReset = true

            Task {
                try? await Task.sleep(for: .milliseconds(250))
                await MainActor.run {
                    flow.advance()
                }
                try? await Task.sleep(for: .milliseconds(250))
                await MainActor.run {
                    flow.advance()
                    flow.confirmationText = ResetDataPolicy.requiredConfirmationPhrase
                }
                try? await Task.sleep(for: .milliseconds(250))
                await MainActor.run {
                    executeReset()
                }
            }
        }
    }

    private var navigationHeader: some View {
        HStack(spacing: VPSpace.normal) {
            Text(flow.statusLabel)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("reset.status")
            Spacer(minLength: VPSpace.normal)
            Button("Cancel", role: .cancel) {
                guard flow.cancel() else { return }
                resetError = nil
                dismiss()
            }
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .keyboardShortcut(.cancelAction)
            .disabled(!flow.canNavigate)
            .accessibilityIdentifier("reset.cancel")
            .accessibilityHint(flow.isResetting
                ? "Reset has started and cannot be cancelled."
                : resetError == nil
                    ? "Leaves reset without changing your data."
                    : "Closes this screen. Changes already completed cannot be undone.")
        }
        .padding(.horizontal, VPSpace.roomy)
        .padding(.vertical, VPSpace.snug)
        .background(.ultraThinMaterial)
    }

    // MARK: - Step Router

    @ViewBuilder
    private var stepContent: some View {
        switch flow.step {
        case .warning:
            warningStep
                .transition(.asymmetric(
                    insertion: .move(edge: .trailing).combined(with: .opacity),
                    removal: .move(edge: .leading).combined(with: .opacity)
                ))
        case .secondConfirmation:
            secondConfirmationStep
                .transition(.asymmetric(
                    insertion: .move(edge: .trailing).combined(with: .opacity),
                    removal: .move(edge: .leading).combined(with: .opacity)
                ))
        case .finalConfirmation:
            finalConfirmationStep
                .transition(.asymmetric(
                    insertion: .move(edge: .trailing).combined(with: .opacity),
                    removal: .move(edge: .leading).combined(with: .opacity)
                ))
        }
    }

    // MARK: - Step 1: Warning

    private var warningStep: some View {
        VStack(spacing: VPSpace.roomy) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 48))
                .foregroundStyle(.red)
                .shadow(color: .red.opacity(0.3), radius: 12, y: 4)

            Text("This will permanently delete all your data including API keys, watch history, library, downloads, environments, and settings. This action cannot be undone.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(2)

            HStack(spacing: VPSpace.normal) {
                Button {
                    withAnimation { flow.advance() }
                } label: {
                    Text("Continue")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(VPButtonStyle(kind: .destructive))
                .disabled(!flow.canNavigate)
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Step 2: Second Confirmation

    private var secondConfirmationStep: some View {
        VStack(spacing: VPSpace.roomy) {
            VStack(spacing: VPSpace.snug) {
                Text("Are You Sure?")
                    .font(.title2.weight(.bold))

                Text("All configured services, saved credentials, watch progress, and downloaded content will be permanently erased.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(2)
            }

            VStack(alignment: .leading, spacing: VPSpace.snug) {
                ForEach(ResetDataPolicy.deletionItems, id: \.title) { item in
                    deletionBullet(icon: item.icon, text: item.title)
                }
            }
            .padding(VPSpace.normal)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: VPRadius.chip))
            .overlay {
                RoundedRectangle(cornerRadius: VPRadius.chip)
                    .strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.28), .white.opacity(0.06)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            }

            HStack(spacing: VPSpace.normal) {
                Button {
                    withAnimation { flow.goBack() }
                } label: {
                    Text("Go Back")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .disabled(!flow.canNavigate)

                Button {
                    withAnimation { flow.advance() }
                } label: {
                    Text("I Understand, Continue")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(VPButtonStyle(kind: .destructive))
                .disabled(!flow.canNavigate)
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Step 3: Final Confirmation

    private var finalConfirmationStep: some View {
        VStack(spacing: VPSpace.roomy) {
            Image(systemName: "trash.fill")
                .font(.system(size: 40))
                .foregroundStyle(.red)
                .shadow(color: .red.opacity(0.3), radius: 12, y: 4)

            VStack(spacing: VPSpace.snug) {
                Text("Final Confirmation")
                    .font(.title2.weight(.bold))

                Text("Type **\(ResetDataPolicy.requiredConfirmationPhrase)** to confirm")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            TextField("Type \(ResetDataPolicy.requiredConfirmationPhrase)", text: $flow.confirmationText)
                .disabled(!flow.canNavigate)
                .textFieldStyle(.plain)
                .font(.body.weight(.medium).monospaced())
                .multilineTextAlignment(.center)
                .padding(.horizontal, VPSpace.normal)
                .padding(.vertical, VPSpace.snug)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: VPRadius.chip))
                .overlay {
                    RoundedRectangle(cornerRadius: VPRadius.chip)
                        .strokeBorder(
                            LinearGradient(
                                colors: canExecuteReset
                                    ? [.red.opacity(0.6), .red.opacity(0.3)]
                                    : [.white.opacity(0.28), .white.opacity(0.06)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1
                        )
                }
                .padding(.horizontal, VPSpace.hero)
                #if os(macOS)
                .textFieldStyle(.roundedBorder)
                #endif

            HStack(spacing: VPSpace.normal) {
                Button {
                    withAnimation {
                        flow.goBack()
                    }
                } label: {
                    Text("Go Back")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .disabled(!flow.canNavigate)

                Button {
                    executeReset()
                } label: {
                    Group {
                        if flow.isResetting {
                            ProgressView()
                                .controlSize(.small)
                                .accessibilityLabel(ResetDataPolicy.progressAccessibilityLabel)
                        } else {
                            Text(ResetDataPolicy.resetButtonTitle)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(VPButtonStyle(kind: .destructive))
                .disabled(!canExecuteReset)
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Components

    private func deletionBullet(icon: String, text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13))
                .foregroundStyle(.red.opacity(0.8))
                .frame(width: 20, alignment: .center)
                // Decorative: VoiceOver read symbol names such as "Gear Shape, Filled".
                .accessibilityHidden(true)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.primary)
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.red)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(VPSpace.snug)
        .background(.red.opacity(0.12), in: RoundedRectangle(cornerRadius: VPRadius.chip))
    }

    // MARK: - Actions

    private func executeReset() {
        guard flow.beginReset() else { return }
        resetError = nil
        Task {
            do {
                try await appState.resetAllData()
                dismiss()
            } catch {
                resetError = error.localizedDescription
                flow.resetFailed()
            }
        }
    }
}
