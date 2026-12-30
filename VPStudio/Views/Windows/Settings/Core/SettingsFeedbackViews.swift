import SwiftUI

struct SettingsInlineNotice {
    enum Tone: Equatable {
        case success
        case info
        case warning

        var tint: Color {
            switch self {
            case .success:
                return VPColor.usesDaybreak ? VPColor.success : .green
            case .info:
                return VPColor.usesDaybreak ? VPColor.info : .blue
            case .warning:
                return VPColor.usesDaybreak ? VPColor.warning : .orange
            }
        }
    }

    let message: String
    let symbolName: String
    let tone: Tone

    static func success(_ message: String, symbolName: String = "checkmark.circle.fill") -> Self {
        Self(message: message, symbolName: symbolName, tone: .success)
    }

    static func info(_ message: String, symbolName: String = "info.circle.fill") -> Self {
        Self(message: message, symbolName: symbolName, tone: .info)
    }

    static func warning(_ message: String, symbolName: String = "exclamationmark.triangle.fill") -> Self {
        Self(message: message, symbolName: symbolName, tone: .warning)
    }
}

struct SettingsNoticeBanner: View {
    let notice: SettingsInlineNotice

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: notice.symbolName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(notice.tone.tint)
                .padding(.top, 1)

            Text(notice.message)
                .font(.caption)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.28), .white.opacity(0.06)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        }
    }
}

struct SettingsErrorBanner: View {
    let error: AppError

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.orange)
                .padding(.top, 1)

            AppErrorInlineView(error: error)

            Spacer(minLength: 0)
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.28), .white.opacity(0.06)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        }
    }
}

/// A switch that lets requests out. While its saved value can't be read, nothing goes out, so it shows as off.
struct AutomaticRequestToggle: View {
    let title: LocalizedStringKey
    @Binding var isOn: Bool
    let isUnread: Bool
    let readAgain: @MainActor () async -> Void

    var body: some View {
        Toggle(title, isOn: isUnread ? .constant(false) : $isOn)
            .disabled(isUnread)
        if isUnread {
            Text("This setting can't be read right now. Nothing is requested automatically.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .task {
                    var pause = 2
                    while (try? await Task.sleep(for: .seconds(pause))) != nil {
                        await readAgain()
                        pause = min(pause * 2, 30)
                    }
                }
        }
    }
}
