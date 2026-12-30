#if os(visionOS)
import SwiftUI

struct SourceBonjourPicker: View {
    let choose: (SourceBonjour.Choice) -> Void
    @State private var suggestions = [SourceBonjour.Announcement]()
    @State private var message: String?
    @State private var operation: Task<Void, Never>?

    var body: some View {
        Section {
            if operation != nil {
                ProgressView("Looking for servers…")
            } else {
                Button("Find Nearby Servers", systemImage: "network") { search() }
                ForEach(suggestions) { entry in
                    Button { search(entry) } label: {
                        LabeledContent(entry.name, value: entry.service.title)
                    }
                }
            }
        } footer: {
            if let message { Text(message) }
        }
        .onDisappear { operation?.cancel() }
    }

    private func search(_ entry: SourceBonjour.Announcement? = nil) {
        guard operation == nil else { return }
        message = nil
        operation = Task { @MainActor in
            defer { operation = nil }
            do {
                let finder = SourceBonjour()
                if let entry {
                    let choice = try await finder.choose(entry)
                    try Task.checkCancellation()
                    suggestions = []
                    choose(choice)
                    message = choice.kind == .nfs
                        ? "Check the mount service port and add the export path before connecting."
                        : "Check the server address before connecting."
                } else {
                    suggestions = try await finder.suggestions()
                    if suggestions.isEmpty { message = "No servers found. Try again or enter the address." }
                }
            } catch {
                guard !Task.isCancelled else { return }
                message = "Check Local Network access and try again, or enter the server address."
            }
        }
    }
}
#endif
