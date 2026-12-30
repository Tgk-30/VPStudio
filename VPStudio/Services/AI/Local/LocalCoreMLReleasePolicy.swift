import Foundation

/// Publication gate for the on-device Core ML surface.
///
/// The retired catalog pointed at inaccessible repositories and the current
/// adapter does not yet implement the causal-mask/KV-state contract required by
/// the nearest public Core ML language models. Keep historical settings and
/// downloaded files intact, but expose no download or provider-selection path
/// until a reviewed, pinned catalog and compatible runtime ship together.
enum LocalCoreMLReleasePolicy {
    static let isAvailable = false

    static let legacyModelIDs: Set<String> = [
        "apple/SmolLM2-360M-Instruct-CoreML",
        "apple/Phi-3-mini-128k-instruct-CoreML",
        "apple/OpenELM-3B-Instruct-CoreML",
    ]

    static let unavailableTitle = "On-Device AI Unavailable"
    static let unavailableMessage =
        "On-device AI is temporarily unavailable. Existing model files are retained. Choose another active provider to resume AI requests."

    static func permitsLocalProvider(hasUsableModel: Bool) -> Bool {
        isAvailable && hasUsableModel
    }
}
